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
const _regionText = 'class SelectableRegion {\n  final active = true;\n}\n';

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

  Future<SessionOrchestrationRun> startSearch(_DiscoverThenRead model) async {
    await remote.start(RemoteToolBackend.search);
    final execution = await createRun(model);
    await execution.start();
    return execution;
  }

  for (final alias in ['search', 'glob']) {
    test(
      'stock $alias leads read_file to workspace ~/notes, not home',
      () async {
        final execution = await startSearch(
          _DiscoverThenRead(
            alias,
            alias == 'search'
                ? {'pattern': 'workspace', 'path': './~/notes'}
                : {'pattern': '**'},
          ),
        );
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
        expect(invocations.first.canonicalArguments, {
          'path': alias == 'search' ? './~/notes' : '',
          'pattern': alias == 'search' ? 'workspace' : '**',
          'includeIgnored': false,
        });
        expect(invocations.last.proposal.arguments, {'path': './~/notes'});
        expect(
          events.whereType<ToolPolicyEvaluated>().map(
            (event) => (event.decision, event.effects.targets.single.scope),
          ),
          List.filled(2, (ToolPolicyDecision.allow, FileSystemScope.workspace)),
        );
        expect(provider.descriptions, [fixture.environmentId]);
        expect(provider.workspaceQueries, [
          (fixture.environmentId, alias, alias == 'search' ? '~/notes' : ''),
        ]);
        expect(provider.externalQueries, isEmpty);
        expect(provider.workspace, ['~/notes']);
        expect(provider.fileEnvironmentIds, [fixture.environmentId]);
        expect(provider.external, isEmpty);
        expect(provider.processEnvironmentIds, isEmpty);
        expect(
          execution.lastToolOutcome!.modelContent,
          'File: "./~/notes"\nRevision: "fixture-revision"\n\nworkspace',
        );
      },
    );
  }

  Future<void> checkExternal({
    String? directory,
    required String file,
    required String pattern,
    required String text,
    String? reject,
  }) async {
    final proposals = [
      if (directory != null)
        ('glob', {'path': directory, 'pattern': '*region.dart', 'limit': 5}),
      ('search', {'path': file, 'pattern': pattern, 'limit': 5, 'context': 1}),
      ('read_file', {'path': file}),
    ];
    final execution = await startSearch(
      _DiscoverThenRead(
        proposals.first.$1,
        proposals.first.$2,
        searchFor: directory == null ? null : pattern,
      ),
    );
    final run = execution.run;
    final interruptions = <RunInterruptionId>{};
    final invocations = <ToolInvocationId>{};
    final approved = <ToolInvocationId>[];
    final queries = <Map<String, Object?>>[];
    final reads = <(EnvironmentId, String)>[];

    void checkOperations() {
      expect(provider.descriptions, [fixture.environmentId]);
      expect(provider.externalQueries, queries);
      expect(provider.external, reads);
      expect(provider.workspaceQueries, isEmpty);
      expect(provider.workspace, isEmpty);
      expect(provider.directoryEnvironmentIds, isEmpty);
      expect(provider.processEnvironmentIds, isEmpty);
      expect(
        run.journal.records
            .map((record) => record.event)
            .whereType<ToolExecutionStarted>()
            .map((event) => event.invocationId),
        approved,
      );
    }

    for (final (alias, arguments) in proposals) {
      expect(run.state, RunState.waiting, reason: run.failure?.toString());
      final approval =
          run.interruptions.values.single as ToolApprovalInterruption;
      expect(interruptions.add(approval.id), isTrue);
      expect(invocations.add(approval.toolInvocationId), isTrue);
      expect(approval.invocation.proposal.alias, alias);
      expect(approval.invocation.proposal.arguments, arguments);
      final read = alias == 'read_file';
      final canonical = {...arguments, if (!read) 'includeIgnored': false};
      expect(approval.canonicalArguments, canonical);
      final target = read
          ? EffectTarget.externalFile(
              fixture.environmentId,
              EnvironmentFileAddress.parse(file),
            )
          : ToolSearchQuery.normalize(
              alias == 'glob'
                  ? ToolSearchOperation.discovery
                  : ToolSearchOperation.content,
              provider.profile,
              arguments,
            ).target(fixture.environmentId);
      expect(approval.effects.effects, {ToolEffect.fileRead});
      expect(approval.effects.uncertainty, EffectUncertainty.none);
      expect(approval.effects.targets.single.scope, FileSystemScope.external);
      expect(approval.effects.targets.single.uri, target.uri);
      if (alias == 'search') {
        expect(approval.effects.summary, contains('context'));
      }
      checkOperations();

      await execution.resolveApproval(
        ToolApprovalResolution(
          interruptionId: approval.id,
          toolInvocationId: approval.toolInvocationId,
          approved: alias != reject,
        ),
      );
      final outcome = execution.lastToolOutcome!;
      if (alias == reject) {
        expect(outcome.disposition, ToolOutcomeDisposition.userRejected);
        expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
        break;
      }
      approved.add(approval.toolInvocationId);
      expect(outcome.disposition, ToolOutcomeDisposition.success);
      expect(outcome.hostData['path'], arguments['path']);
      if (read) {
        reads.add((fixture.environmentId, file));
        expect(outcome.modelContent, startsWith('File: ${jsonEncode(file)}\n'));
        expect(outcome.hostData['text'], text);
      } else {
        queries.add({
          'environmentId': fixture.environmentId,
          'profile': 'first',
          'operation': alias,
          ...canonical,
        });
        expect(outcome.hostData['matches'], [containsPair('path', file)]);
        expect(
          outcome.modelContent,
          contains('Scope: ${jsonEncode(arguments['path'])}\n'),
        );
        if (alias == 'search') {
          final neighbor = const LineSplitter().convert(text)[1];
          expect(outcome.hostData['context'], 1);
          expect(outcome.hostData['contextIncomplete'], false);
          expect(outcome.hostData['contextLines'], [
            {'matchIndex': 0, 'lineNumber': 2, 'snippet': neighbor},
          ]);
          expect(
            outcome.modelContent,
            contains(RegExp('\n1: .*${RegExp.escape(pattern)}')),
          );
          expect(
            outcome.modelContent,
            contains('\n2- ${jsonEncode(neighbor)}\n'),
          );
          expect(outcome.modelContent, isNot(contains('\nFile: ')));
        }
      }
    }
    expect(run.state, RunState.completed, reason: run.failure?.toString());
    checkOperations();
    final events = run.journal.records.map((record) => record.event);
    expect(
      events.whereType<ToolPolicyEvaluated>().map(
        (event) => (event.invocationId, event.decision),
      ),
      [for (final id in invocations) (id, ToolPolicyDecision.ask)],
    );
    if (reject == null) {
      final answer = events.whereType<ModelOutputObserved>().last.item;
      expect((answer as ModelTextOutput).content, text);
    }
  }

  for (final (directory, reject) in [
    ('~/sdk/lib', null),
    ('/opt/flutter/lib', null),
    for (final alias in ['glob', 'search', 'read_file']) ('~/sdk/lib', alias),
  ]) {
    test(
      'stock glob, search and read_file at $directory: '
      '${reject == null ? 'three independent approvals' : 'reject $reject'}',
      () => checkExternal(
        directory: directory,
        file: '$directory/selectable_region.dart',
        pattern: 'class SelectableRegion',
        text: _regionText,
        reject: reject,
      ),
    );
  }

  test(
    'stock search with context and read_file require separate approvals for home ~/notes',
    () => checkExternal(file: _homePath, pattern: 'home', text: _homeText),
  );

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
    implements
        EnvironmentExternalFileReadProvider,
        EnvironmentSearchProvider,
        EnvironmentScopedFileDiscoveryProvider,
        EnvironmentExternalContentSearchProvider {
  _Files()
    : super(
        ProviderId('dev.adele.environment.host-test'),
        sourceText: 'workspace',
      );

  final workspace = <String>[];
  final external = <(EnvironmentId, String)>[];
  final descriptions = <EnvironmentId>[];
  final workspaceQueries = <(EnvironmentId, String, String)>[];
  final externalQueries = <Map<String, Object?>>[];
  final profile = EnvironmentSearchProfile(
    profileId: 'first',
    engine: 'fixture',
    version: '1',
  );

  @override
  Future<EnvironmentSearchProfile> describeSearch(
    EnvironmentId environmentId,
  ) async {
    descriptions.add(environmentId);
    return profile;
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  ) {
    workspaceQueries.add((environmentId, 'glob', ''));
    return Stream.value(
      EnvironmentFileDiscoveryResult(
        paths: ['~/notes'],
        coverage: EnvironmentFileDiscoveryCoverage.complete,
        limit: request.limit,
      ),
    );
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  ) {
    workspaceQueries.add((environmentId, 'search', request.relativePath));
    return Stream.value(
      _match('~/notes', sourceText, request.limit, request.context),
    );
  }

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    EnvironmentId environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  ) {
    externalQueries.add({
      'environmentId': environmentId,
      'profile': request.expectedProfileId,
      'operation': 'glob',
      'path': request.scope.render(),
      'pattern': request.pattern,
      'includeIgnored': request.includeIgnored,
      'limit': request.limit,
    });
    return Stream.value(
      EnvironmentScopedFileDiscoveryResult(
        scope: request.scope,
        files: EnvironmentFileDiscoveryResult(
          paths: ['${request.scope.path}/selectable_region.dart'],
          coverage: EnvironmentFileDiscoveryCoverage.complete,
          limit: request.limit,
        ),
      ),
    );
  }

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    EnvironmentId environmentId,
    EnvironmentExternalContentSearchRequest request,
  ) {
    externalQueries.add({
      'environmentId': environmentId,
      'profile': request.expectedProfileId,
      'operation': 'search',
      'path': request.scope.render(),
      'pattern': request.pattern,
      'includeIgnored': request.includeIgnored,
      'limit': request.limit,
      'context': request.context,
    });
    final text = request.scope.render() == _homePath ? _homeText : _regionText;
    return Stream.value(
      EnvironmentExternalContentSearchResult(
        scope: request.scope,
        content: _match(
          request.scope.path,
          text,
          request.limit,
          request.context,
        ),
      ),
    );
  }

  EnvironmentContentSearchResult _match(
    String path,
    String text,
    int limit,
    int context,
  ) {
    final lines = const LineSplitter().convert(text);
    return EnvironmentContentSearchResult(
      matches: [
        EnvironmentContentMatch(
          path: path,
          lineNumber: 1,
          snippet: lines.first,
        ),
      ],
      coverage: EnvironmentContentSearchCoverage.complete,
      limit: limit,
      context: context,
      contextIncomplete: false,
      contextLines: [
        for (final (index, line) in lines.skip(1).take(context).indexed)
          EnvironmentContentContextLine(
            matchIndex: 0,
            lineNumber: index + 2,
            snippet: line,
          ),
      ],
    );
  }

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
    final notes = request.address.render() == _homePath;
    final text = notes ? _homeText : _regionText;
    return EnvironmentExternalTextFile(
      address: request.address,
      text: text,
      sizeBytes: utf8.encode(text).length,
      revision: notes ? 'home-revision' : 'sdk-revision',
    );
  }
}

final class _DiscoverThenRead implements ModelPort {
  _DiscoverThenRead(this.alias, this.arguments, {this.searchFor});
  final String alias;
  final Map<String, Object?> arguments;
  final String? searchFor;

  ModelToolProposalOutput _call(String alias, Map<String, Object?> arguments) =>
      ModelToolProposalOutput(
        ProviderToolProposal(
          providerCallId: alias,
          alias: alias,
          arguments: arguments,
        ),
      );

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    final result = request.input
        .whereType<SemanticToolOutcomeInput>()
        .lastOrNull;
    final ModelOutputItem item;
    if (result == null) {
      item = _call(alias, arguments);
    } else if (result.outcome.disposition != ToolOutcomeDisposition.success) {
      item = ModelTextOutput(result.outcome.modelContent);
    } else if (result.providerCallId == 'read_file') {
      final content = result.outcome.modelContent;
      item = ModelTextOutput(content.substring(content.indexOf('\n\n') + 2));
    } else {
      // Only the visible Files record or exact-file Scope supplies the next path.
      final lines = result.outcome.modelContent.split('\n');
      final glob = result.providerCallId == 'glob';
      final encoded = glob
          ? lines[lines.indexOf('Files:') + 1]
          : lines
                .singleWhere((line) => line.startsWith('Scope: '))
                .substring('Scope: '.length);
      final path = jsonDecode(encoded) as String;
      item = glob && searchFor != null
          ? _call('search', {
              'path': path,
              'pattern': searchFor,
              'limit': 5,
              'context': 1,
            })
          : _call('read_file', {'path': path});
    }
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: item,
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
