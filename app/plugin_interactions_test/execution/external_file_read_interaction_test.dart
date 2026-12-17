@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/tool_authorization_policy_composer.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart'
    show InferenceContextComposer;
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/model_tool_host_fixture.dart';
import '../../test/support/remote_tool_fixture.dart';

const _homePath = '~/notes';
const _homeText = '\ufeffhome \u96ea\r\nsecond\r';

void main() {
  const policy = RemoteToolBackend.conservativePolicy;
  final remote = RemoteToolFixture([
    RemoteToolBackend.search,
    RemoteToolBackend.filesystem,
    policy,
  ], repository: Directory.current.parent);
  setUpAll(remote.prepare);

  late _Files provider;
  late ModelToolHostFixture fixture;
  setUp(() async {
    provider = _Files();
    fixture = await createModelToolHostFixture(selectedProvider: provider);
    addTearDown(fixture.lifecycle.close);
    await remote.startHost();
    remote.extensions = fixture.extensions;
    await remote.start(RemoteToolBackend.filesystem);
    await remote.start(policy, settings: {'${policy.pluginId}.enabled': true});
  });

  Future<SessionOrchestrationRun> createRun(ModelPort model) async {
    final runId = RunId('known-file');
    final execution = await createSessionOrchestrationRun(
      lifecycle: fixture.lifecycle,
      sessionId: fixture.sessionId,
      runId: runId,
      maxModelInvocations: 5,
      contextComposer: InferenceContextComposer(fixture.extensions),
      model: model,
      toolCatalog: await buildModelToolCatalogForSession(
        sessionId: fixture.sessionId,
        environmentRuntime: fixture.runtime,
        extensions: fixture.extensions,
      ),
      policy: ToolAuthorizationPolicyComposer(
        extensions: fixture.extensions,
        lifecycle: fixture.lifecycle,
        session: fixture.runtime.store.session(fixture.sessionId)!,
        runId: runId,
      ),
    );
    addTearDown(execution.close);
    return execution;
  }

  for (final alias in ['search', 'glob']) {
    test(
      'stock $alias leads read_file to workspace ~/notes, not home',
      () async {
        await remote.start(RemoteToolBackend.search);
        final execution = await createRun(_DiscoverThenRead(alias));
        await execution.start();
        final run = execution.run;
        expect(run.state, RunState.completed, reason: run.failure?.toString());
        final events = run.journal.records.map((record) => record.event);
        final invocations = events.whereType<ToolInvocationPrepared>().map(
          (event) => event.invocation,
        );
        expect(invocations.map((call) => call.tool.modelDefinition.alias), [
          alias,
          'read_file',
        ]);
        expect(invocations.last.proposal.arguments, {'path': './~/notes'});
        expect(
          events.whereType<ToolPolicyEvaluated>().map(
            (event) => (event.decision, event.effects.targets.single.scope),
          ),
          List.filled(2, (ToolPolicyDecision.allow, FileSystemScope.workspace)),
        );
        expect(provider.workspace, ['~/notes']);
        expect(provider.fileEnvironmentIds, [fixture.environmentId]);
        expect(provider.external, isEmpty);
        expect(
          execution.lastToolOutcome!.modelContent,
          'File: "./~/notes"\nRevision: "fixture-revision"\n\nworkspace',
        );
      },
    );
  }

  test(
    'stock read_file and Conservative gate each known file and continuation',
    () async {
      final model = _ReadModel();
      final execution = await createRun(model);
      final run = execution.run;

      ToolApprovalInterruption pending(String path) {
        expect(run.state, RunState.waiting);
        final approval =
            run.interruptions.values.single as ToolApprovalInterruption;
        expect(approval.canonicalArguments['path'], path);
        expect(approval.effects.summary, 'Read Environment file $path.');
        expect(approval.effects.targets.single.scope, FileSystemScope.external);
        expect(
          approval.effects.targets.single.uri,
          EffectTarget.externalFile(
            fixture.environmentId,
            EnvironmentFileAddress.parse(path),
          ).uri,
        );
        return approval;
      }

      Future<void> resolve(
        ToolApprovalInterruption approval,
        bool approved,
      ) async {
        await execution.resolveApproval(
          ToolApprovalResolution(
            interruptionId: approval.id,
            toolInvocationId: approval.toolInvocationId,
            approved: approved,
          ),
        );
      }

      await execution.start();
      final root = pending('/workspace/notes');
      expect(provider.workspace, ['~/notes']);
      expect(
        model.results.single.modelContent,
        'File: "./~/notes"\nRevision: "fixture-revision"\n\nworkspace',
      );
      expect(provider.external, isEmpty);
      await resolve(root, false);
      final home = pending(_homePath);
      expect(
        model.results.last.disposition,
        ToolOutcomeDisposition.userRejected,
      );
      expect(provider.external, isEmpty);
      await resolve(home, true);

      final continuation = pending(_homePath);
      expect(continuation.id, isNot(home.id));
      expect(continuation.canonicalArguments, {
        'path': _homePath,
        'startLine': 2,
        'lineCount': 1,
      });
      expect(provider.external, [(fixture.environmentId, _homePath)]);
      expect(
        model.results.last.modelContent,
        endsWith('\n\n\ufeffhome \u96ea\r\n'),
      );
      await resolve(continuation, true);
      expect(run.state, RunState.completed);
      expect(
        model.results.last.modelContent,
        'File: "~/notes"\nRevision: "home-revision"\nLines: 2-2 of 2\n\nsecond\r',
      );
      expect(execution.lastToolOutcome!.hostData['path'], _homePath);
      expect(
        provider.external,
        List.filled(2, (fixture.environmentId, _homePath)),
      );
      expect(provider.workspace, ['~/notes']);
      expect(provider.directoryEnvironmentIds, isEmpty);
      expect(provider.processEnvironmentIds, isEmpty);

      final events = run.journal.records.map((record) => record.event);
      expect(
        events.whereType<ToolInvocationPrepared>().map(
          (event) => event.invocation.canonicalArguments['path'],
        ),
        ['./~/notes', '/workspace/notes', _homePath, _homePath],
      );
      expect(
        events.whereType<ToolPolicyEvaluated>().map(
          (event) => (event.decision, event.effects.targets.single.scope),
        ),
        [
          (ToolPolicyDecision.allow, FileSystemScope.workspace),
          for (var i = 0; i < 3; i++)
            (ToolPolicyDecision.ask, FileSystemScope.external),
        ],
      );
      expect(events.whereType<ToolExecutionStarted>(), hasLength(3));
    },
  );
}

final class _Files extends ModelToolHostProvider
    implements EnvironmentExternalFileReadProvider, EnvironmentSearchProvider {
  _Files()
    : super(
        ProviderId('dev.adele.environment.host-test'),
        sourceText: 'workspace',
      );

  final workspace = <String>[];
  final external = <(EnvironmentId, String)>[];

  @override
  Future<EnvironmentSearchProfile> describeSearch(
    EnvironmentId environmentId,
  ) async => EnvironmentSearchProfile(
    profileId: 'first',
    engine: 'fixture',
    version: '1',
  );

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  ) => Stream.value(
    EnvironmentFileDiscoveryResult(
      paths: ['~/notes'],
      coverage: EnvironmentFileDiscoveryCoverage.complete,
      limit: request.limit,
    ),
  );

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  ) => Stream.value(
    EnvironmentContentSearchResult(
      matches: [
        EnvironmentContentMatch(
          path: '~/notes',
          lineNumber: 1,
          snippet: sourceText,
        ),
      ],
      coverage: EnvironmentContentSearchCoverage.complete,
      limit: request.limit,
    ),
  );

  @override
  Future<EnvironmentTextFile> readFile(
    EnvironmentId environmentId,
    String relativePath,
  ) {
    workspace.add(relativePath);
    return super.readFile(environmentId, relativePath);
  }

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    external.add((environmentId, request.address.render()));
    return EnvironmentExternalTextFile(
      address: request.address,
      text: _homeText,
      sizeBytes: utf8.encode(_homeText).length,
      revision: 'home-revision',
    );
  }
}

final class _DiscoverThenRead implements ModelPort {
  _DiscoverThenRead(this.alias);
  final String alias;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    final outcomes = request.input.whereType<SemanticToolOutcomeInput>();
    final ProviderToolProposal? proposal;
    if (outcomes.isEmpty) {
      proposal = ProviderToolProposal(
        providerCallId: 'discover',
        alias: alias,
        arguments: alias == 'search'
            ? {'pattern': 'workspace', 'path': '~/notes'}
            : {'pattern': '**'},
      );
    } else if (outcomes.length == 1) {
      final lines = outcomes.single.outcome.modelContent.split('\n');
      final encoded = alias == 'search'
          ? lines
                .singleWhere((line) => line.startsWith('Scope: '))
                .substring('Scope: '.length)
          : lines.singleWhere((line) => line.startsWith('"'));
      proposal = ProviderToolProposal(
        providerCallId: 'read',
        alias: 'read_file',
        arguments: {'path': jsonDecode(encoded) as String},
      );
    } else {
      proposal = null;
    }
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: proposal == null
          ? ModelTextOutput('Done')
          : ModelToolProposalOutput(proposal),
    );
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

final class _ReadModel implements ModelPort {
  final results = <ToolOutcome>[];
  int calls = 0;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    if (calls > 0) {
      results.add(
        request.input.whereType<SemanticToolOutcomeInput>().last.outcome,
      );
    }
    final Map<String, Object?>? arguments = switch (calls++) {
      0 => {'path': './~//notes'},
      1 => {'path': '/workspace/./notes'},
      2 => {'path': '~/./notes', 'lineCount': 1},
      3 =>
        jsonDecode(
              results.last.modelContent
                  .split('Next read: ')
                  .last
                  .split('\n')
                  .first,
            )
            as Map<String, Object?>,
      _ => null,
    };
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: arguments == null
          ? ModelTextOutput('Done')
          : ModelToolProposalOutput(
              ProviderToolProposal(
                providerCallId: 'read-$calls',
                alias: 'read_file',
                arguments: arguments,
              ),
            ),
    );
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}
