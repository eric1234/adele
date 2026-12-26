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

  void checkFileRead(
    EffectDescription effects,
    FileSystemScope scope,
    String scheme,
    List<String> segments,
  ) {
    expect(effects.effects, {ToolEffect.fileRead});
    expect(effects.uncertainty, EffectUncertainty.none);
    final target = effects.targets.single;
    expect(target.scope, scope);
    expect(target.uri.pathSegments, segments);
    expect(target.uri, Uri(scheme: scheme, pathSegments: ['', ...segments]));
  }

  void checkAdmission(
    Iterable<ExecutionEvent> events,
    Iterable<ToolInvocationId> ids, {
    required ToolPolicyDecision decision,
    required Iterable<ToolInvocationId> started,
  }) {
    expect(
      [
        for (final event in events)
          if (event is ToolInvocationPrepared)
            ('prepared', event.invocation.id)
          else if (event is ToolPolicyEvaluated)
            (event.decision.name, event.invocationId)
          else if (event is RunInterrupted)
            (
              'approval',
              (event.interruption as ToolApprovalInterruption).toolInvocationId,
            )
          else if (event is ToolExecutionStarted)
            ('started', event.invocationId),
      ],
      [
        for (final id in ids) ...[
          ('prepared', id),
          (decision.name, id),
          if (decision == ToolPolicyDecision.ask) ('approval', id),
          if (started.contains(id)) ('started', id),
        ],
      ],
    );
  }

  for (final alias in ['search', 'glob']) {
    test(
      'stock $alias leads read_file to workspace ~/notes, not home',
      () async {
        final search = alias == 'search';
        final arguments = search
            ? {'pattern': 'workspace', 'path': './~/notes'}
            : {'pattern': '**'};
        final execution = await startSearch(
          _DiscoverThenRead(alias, arguments),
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
        expect(invocations.first.proposal.arguments, arguments);
        expect(invocations.first.canonicalArguments, {
          ...arguments,
          if (!search) 'path': '',
          'includeIgnored': false,
        });
        expect(invocations.last.proposal.arguments, {'path': './~/notes'});
        expect(invocations.last.canonicalArguments, {'path': './~/notes'});
        final ids = invocations.map((call) => call.id).toSet();
        expect(ids, hasLength(2));
        checkAdmission(
          events,
          ids,
          decision: ToolPolicyDecision.allow,
          started: ids,
        );
        final decisions = events.whereType<ToolPolicyEvaluated>();
        final id = fixture.environmentId.value;
        checkFileRead(
          decisions.first.effects,
          FileSystemScope.workspace,
          'adele-search',
          [
            'environment:$id',
            search ? 'content' : 'discovery',
            'workspace',
            if (search) ...['~', 'notes'] else '',
          ],
        );
        checkFileRead(
          decisions.last.effects,
          FileSystemScope.workspace,
          'adele-environment',
          [id, '~', 'notes'],
        );
        expect(
          execution.lastToolOutcome!.modelContent,
          'File: "./~/notes"\nRevision: "fixture-revision"\n\nworkspace',
        );

        expect(provider.descriptions, [fixture.environmentId]);
        expect(provider.workspaceQueries, [
          (fixture.environmentId, alias, search ? '~/notes' : ''),
        ]);
        expect(provider.externalQueries, isEmpty);
        expect(provider.workspace, ['~/notes']);
        expect(provider.fileEnvironmentIds, [fixture.environmentId]);
        expect(provider.external, isEmpty);
        expect(provider.directoryEnvironmentIds, isEmpty);
        expect(provider.processEnvironmentIds, isEmpty);
      },
    );
  }

  Future<void> checkExternal({
    ({String path, List<String> segments})? directory,
    String? proposedDirectory,
    required String pattern,
    required String text,
    String? reject,
    bool fileDisappears = false,
  }) async {
    final file = directory == null
        ? _homePath
        : '${directory.path}/selectable_region.dart';
    final proposals = [
      if (directory != null)
        (
          'glob',
          {
            'path': proposedDirectory ?? directory.path,
            'pattern': '*region.dart',
            'limit': 5,
          },
        ),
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
    var expectedAnswer = text;

    void checkProvider() {
      final dispatched = proposals.take(approved.length);
      expect(provider.descriptions, [fixture.environmentId]);
      expect(provider.externalQueries, [
        for (final (alias, arguments) in dispatched)
          if (alias != 'read_file')
            {
              'environmentId': fixture.environmentId,
              'profile': 'first',
              'operation': alias,
              ...arguments,
              if (alias == 'glob') 'path': directory!.path,
              'includeIgnored': false,
            },
      ]);
      expect(provider.external, [
        if (dispatched.any((call) => call.$1 == 'read_file'))
          (fixture.environmentId, file),
      ]);
      expect(provider.workspaceQueries, isEmpty);
      expect(provider.workspace, isEmpty);
      expect(provider.directoryEnvironmentIds, isEmpty);
      expect(provider.processEnvironmentIds, isEmpty);
    }

    for (final (alias, arguments) in proposals) {
      expect(run.state, RunState.waiting, reason: run.failure?.toString());
      final approval =
          run.interruptions.values.single as ToolApprovalInterruption;
      expect(interruptions.add(approval.id), isTrue);
      expect(invocations.add(approval.toolInvocationId), isTrue);
      final events = run.journal.records.map((record) => record.event);
      checkAdmission(
        events,
        invocations,
        decision: ToolPolicyDecision.ask,
        started: approved,
      );
      final prepared = events
          .whereType<ToolInvocationPrepared>()
          .last
          .invocation;
      final decision = events.whereType<ToolPolicyEvaluated>().last;
      final glob = alias == 'glob';
      final read = alias == 'read_file';
      final path = glob ? directory!.path : file;
      final canonical = {
        ...arguments,
        'path': path,
        if (!read) 'includeIgnored': false,
      };
      for (final call in [prepared, approval.invocation]) {
        expect(call.tool.modelDefinition.alias, alias);
        expect(call.proposal.alias, alias);
        expect(call.proposal.arguments, arguments);
        expect(call.canonicalArguments, canonical);
      }
      for (final effects in [decision.effects, approval.effects]) {
        checkFileRead(
          effects,
          FileSystemScope.external,
          read ? 'adele-external-file' : 'adele-search',
          [
            'environment:${fixture.environmentId.value}',
            if (!read) glob ? 'discovery' : 'content',
            if (directory == null) ...[
              'home',
              'notes',
            ] else ...[
              ...directory.segments,
              if (!glob) 'selectable_region.dart',
            ],
          ],
        );
        expect(
          effects.summary,
          read ? endsWith(' $path.') : contains('"$path"'),
        );
        if (alias == 'search') {
          expect(effects.summary, contains('context: 1 per side'));
        }
      }
      checkProvider();

      await execution.resolveApproval(
        ToolApprovalResolution(
          interruptionId: approval.id,
          toolInvocationId: approval.toolInvocationId,
          approved: alias != reject,
        ),
      );
      final resolved = run.journal.records.map((record) => record.event);
      if (alias == reject) {
        final rejected = resolved.whereType<ToolInvocationCompleted>().single;
        expect(rejected.invocationId, approval.toolInvocationId);
        expect(
          rejected.outcome.disposition,
          ToolOutcomeDisposition.userRejected,
        );
        expect(
          rejected.outcome.effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        expectedAnswer = rejected.outcome.modelContent;
        break;
      }
      approved.add(approval.toolInvocationId);
      final completed = resolved.whereType<ToolExecutionCompleted>().last;
      expect(completed.invocationId, approval.toolInvocationId);
      final outcome = completed.outcome;
      for (final entry in canonical.entries) {
        expect(outcome.hostData, containsPair(entry.key, entry.value));
      }
      if (fileDisappears) {
        expect(
          jsonEncode(outcome.hostData),
          isNot(contains('final active = true')),
        );
        expect(outcome.modelContent, isNot(contains('final active = true')));
        if (alias == 'search') {
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, ToolFailureKind.domain);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(
            outcome.hostData['environmentId'],
            fixture.environmentId.value,
          );
          expect(outcome.hostData['code'], 'not_found');
          for (final key in [
            'matches',
            'contextLines',
            'contextIncomplete',
            'coverage',
            'retainedCount',
            'truncated',
          ]) {
            expect(outcome.hostData, isNot(contains(key)));
          }
          expect(
            outcome.modelContent,
            'Environment search failed (not_found): File disappeared.',
          );
          expectedAnswer = outcome.modelContent;
          break;
        }
      }
      expect(outcome.disposition, ToolOutcomeDisposition.success);
      if (read) {
        expect(outcome.modelContent, startsWith('File: ${jsonEncode(file)}\n'));
        expect(outcome.hostData['text'], text);
      } else {
        expect(outcome.hostData['matches'], [containsPair('path', file)]);
        expect(outcome.modelContent, contains('Scope: ${jsonEncode(path)}\n'));
        if (glob && fileDisappears) provider.fileMissing = true;
        if (alias == 'search') {
          final neighbor = const LineSplitter().convert(text)[1];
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
    checkProvider();
    final events = run.journal.records.map((record) => record.event);
    checkAdmission(
      events,
      invocations,
      decision: ToolPolicyDecision.ask,
      started: approved,
    );
    expect(
      events.whereType<ToolExecutionCompleted>().map(
        (event) => event.invocationId,
      ),
      approved,
    );
    final outputs = events.whereType<ModelOutputObserved>().map(
      (event) => event.item,
    );
    expect(
      outputs.whereType<ModelToolProposalOutput>().map(
        (item) => item.proposal.alias,
      ),
      proposals.take(invocations.length).map((call) => call.$1),
    );
    expect((outputs.last as ModelTextOutput).content, expectedAnswer);
  }

  const home = (path: '~/sdk/lib', segments: ['home', 'sdk', 'lib']);
  const root = (
    path: '/opt/flutter/lib',
    segments: ['filesystemRoot', 'opt', 'flutter', 'lib'],
  );
  for (final (directory, proposedDirectory, reject) in [
    (home, '~/sdk//./lib/', null),
    (root, null, null),
    for (final alias in ['glob', 'search', 'read_file']) (home, null, alias),
  ]) {
    test(
      'stock glob, search and read_file at ${directory.path}: '
      '${reject == null ? 'three independent approvals' : 'reject $reject'}',
      () => checkExternal(
        directory: directory,
        proposedDirectory: proposedDirectory,
        pattern: 'class SelectableRegion',
        text: _regionText,
        reject: reject,
      ),
    );
  }

  test(
    'stock home glob succeeds but the separately approved file search fails without fallback',
    () => checkExternal(
      directory: home,
      pattern: 'class SelectableRegion',
      text: _regionText,
      fileDisappears: true,
    ),
  );

  test(
    'stock search with context and read_file require separate approvals for home ~/notes',
    () => checkExternal(pattern: 'home', text: _homeText),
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
  bool fileMissing = false;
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
    if (fileMissing) {
      return Stream.error(
        const EnvironmentFailure(
          code: 'not_found',
          message: 'File disappeared.',
          details: {},
        ),
      );
    }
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
