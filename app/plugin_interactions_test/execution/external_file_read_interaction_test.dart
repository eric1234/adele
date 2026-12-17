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
    RemoteToolBackend.filesystem,
    policy,
  ], repository: Directory.current.parent);
  setUpAll(remote.prepare);

  test(
    'stock read_file and Conservative gate each known file and continuation',
    () async {
      final provider = _Files();
      final fixture = await createModelToolHostFixture(
        selectedProvider: provider,
      );
      addTearDown(fixture.lifecycle.close);
      await remote.startHost();
      remote.extensions = fixture.extensions;
      await remote.start(RemoteToolBackend.filesystem);
      await remote.start(
        policy,
        settings: {'${policy.pluginId}.enabled': true},
      );
      final model = _ReadModel();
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
    implements EnvironmentExternalFileReadProvider {
  _Files()
    : super(
        ProviderId('dev.adele.environment.host-test'),
        sourceText: 'workspace',
      );

  final workspace = <String>[];
  final external = <(EnvironmentId, String)>[];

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
