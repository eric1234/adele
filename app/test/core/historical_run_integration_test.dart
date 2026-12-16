@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_orchestration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

const _pluginId = 'test.historical';
const _bound = Duration(seconds: 15);
final _strategyId = OrchestrationStrategyId('test.historical.strategy');
final _projectProvider = ProviderId('test.historical.project');
final _environmentProvider = ProviderId('test.historical.environment');
const _reads = [
  'seed-completed',
  'seed-failed',
  'rich',
  'empty',
  'unknown',
  'foreign-session',
  'foreign-task',
  'foreign-project',
  'missing-activity',
  'reader',
  'oversize-bytes',
  'oversize-nodes',
  'oversize-depth',
  'interrupted-running',
  'interrupted-waiting',
  'paged-terminal',
  'paged-interrupted',
  'interrupted-foreign',
  'interrupted-oversize-bytes',
  'interrupted-oversize-nodes',
  'interrupted-oversize-depth',
  'empty',
];

void main() {
  late Directory artifacts;
  late Directory installation;
  late File hostArtifact;
  late String aotRuntime;

  setUpAll(() async {
    artifacts = await Directory.systemTemp.createTemp('adele-history-aot-');
    final dart =
        '${Platform.environment['FLUTTER_ROOT']!}/bin/cache/dart-sdk/bin/dart';
    aotRuntime = File(dart).parent.uri.resolve('dartaotruntime').toFilePath();
    hostArtifact = File('${artifacts.path}/host.aot');
    installation = await Directory('${artifacts.path}/installed').create();
    final plugin = await Directory('${installation.path}/history').create();
    final probeArtifact = File('${plugin.path}/backend.aot');
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: hostArtifact,
      ),
      (
        entrypoint: 'app/test/core/fixtures/historical_run_probe.dart',
        artifact: probeArtifact,
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: dart,
        workingDirectory: Directory.current.parent,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: 'historical-run-integration',
      );
    }
    await File('${plugin.path}/adele_plugin.installation.json').writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': _pluginId,
          'version': '1',
          'displayName': 'Historical Run probe',
        },
        'components': {
          'backend': {'artifact': 'backend.aot'},
        },
      }),
    );
  });
  tearDownAll(() => artifacts.delete(recursive: true));

  Future<void> startInstalled(AdeleRuntime runtime) async {
    await runtime.plugins
        .start(
          installationRoot: installation.path,
          dartaotruntimeExecutable: aotRuntime,
          hostArtifactPath: hostArtifact.path,
          startupArguments: {
            _pluginId: [jsonEncode(_reads)],
          },
        )
        .timeout(_bound);
    expect(runtime.plugins.state, ApplicationPluginState.ready);
    expect(runtime.plugins.failure, isNull);
    expect(runtime.plugins.catalog!.issues, isEmpty);
    expect(runtime.plugins.catalog!.installations, hasLength(1));
    final backend = runtime.plugins.backends.single;
    expect(backend.installation.metadata.id.value, _pluginId);
    expect(
      backend.state,
      InstalledBackendState.active,
      reason: '${backend.failure}',
    );
    expect(
      backend.connection!.extensionExposures.single.serviceId,
      remoteOrchestrationServiceId,
    );
    expect(
      runtime.extensions.discover(orchestrationStrategyContributions),
      hasLength(1),
    );
  }

  test('AOT probe depends only on public plugin APIs', () async {
    final source = await File(
      'test/core/fixtures/historical_run_probe.dart',
    ).readAsString();
    expect(
      RegExp(
        r"import '([^']+)';",
      ).allMatches(source).map((match) => match[1]).toSet(),
      {
        'dart:async',
        'dart:convert',
        'dart:isolate',
        'package:adele_contract/adele_contract.dart',
        'package:adele_orchestration/adele_orchestration.dart',
        'package:adele_orchestration/remote_orchestration.dart',
        'package:adele_orchestration/remote_orchestration_backend.dart',
        'package:adele_plugin_backend_support/adele_plugin_backend_support.dart',
        'package:crypto/crypto.dart',
      },
    );
  });

  test(
    'installed AOT strategy consumes durable reopened terminal and interrupted history via '
    'generated host transport with scope, sanitization and recoverable bounds',
    () async {
      final source = await Directory.systemTemp.createTemp(
        'adele-history-project-',
      );
      addTearDown(() => source.delete(recursive: true));
      final original = AdeleRuntime(
        ids: MonotonicProductIdSource(seed: 'history'),
      );
      addTearDown(original.close);
      final originalProvider = _ProviderChannel();
      _registerProviders(original, originalProvider, environment: true);
      await startInstalled(original);
      final project = await original.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: original.lifecycle.resolveProjectProvider(_projectProvider),
      );
      Future<Session> createSession(ProjectId projectId) async {
        final task = await original.lifecycle.createTask(
          projectId: projectId,
          title: 'Historical evidence',
          providerId: _environmentProvider,
        );
        return original.lifecycle.createSession(
          taskId: task.task.id,
          strategyId: _strategyId,
        );
      }

      final session = await createSession(project.id);
      final model = _Model();
      final previous = <SessionOrchestrationRun>[];
      for (final failed in [false, true]) {
        model.fail = failed;
        final run = await _createRun(
          original,
          session.id,
          failed ? 'seed-failed' : 'seed-completed',
          model,
        );
        await run.start().timeout(_bound);
        expect(run.run.state, failed ? RunState.failed : RunState.completed);
        expect(
          original.store.runRecord(run.run.id)!.state,
          failed ? RunTerminalState.failed : RunTerminalState.completed,
        );
        previous.add(run);
        await run.close();
      }
      expect(model.requests, hasLength(2));
      final rich = _richActivity(session.id);
      _retain(original, rich);
      _retain(original, _richActivity(session.id, paged: true));
      original.lifecycle.checkpointRunActivity(
        session,
        _interrupted(
          session.id,
          RunState.waiting,
          id: 'paged-interrupted',
          paged: true,
        ),
      );
      _retain(original, _empty('empty', session.id));
      final sibling = original.lifecycle.createSession(
        taskId: session.taskId,
        strategyId: _strategyId,
      );
      _retain(original, _empty('foreign-session', sibling.id));
      final interrupted = [
        _interrupted(session.id, RunState.running),
        _interrupted(session.id, RunState.waiting),
      ];
      for (final activity in interrupted) {
        original.lifecycle.checkpointRunActivity(session, activity);
      }
      original.lifecycle.checkpointRunActivity(
        sibling,
        _interrupted(sibling.id, RunState.waiting, id: 'interrupted-foreign'),
      );
      final liveReader = _nativeHistoryHost(original, session);
      for (final activity in interrupted) {
        expect(original.lifecycle.recoveredRun(activity.runId), isNull);
        await expectLater(
          liveReader.readHistoricalRun(activity.runId),
          throwsA(
            isA<HistoricalRunEvidenceFailure>().having(
              (error) => error.code,
              'code',
              'unavailable',
            ),
          ),
        );
      }
      final foreignTask = await createSession(project.id);
      _retain(original, _empty('foreign-task', foreignTask.id));
      final otherSource = await Directory(
        '${source.path}/other-project',
      ).create();
      final otherProject = await original.lifecycle.openProject(
        sourceLocation: otherSource.uri,
        provider: original.lifecycle.resolveProjectProvider(_projectProvider),
      );
      final foreignProject = await createSession(otherProject.id);
      _retain(original, _empty('foreign-project', foreignProject.id));
      for (final dimension in ['bytes', 'nodes', 'depth']) {
        _retain(original, _oversize(session.id, dimension));
        original.lifecycle.checkpointRunActivity(
          session,
          _oversize(session.id, dimension, interrupted: true),
        );
      }
      final inspection = sqlite3.open('${source.path}/.adele/data.db');
      addTearDown(inspection.close);
      final rows = inspection
          .select(
            'SELECT id, session_id, terminal_state FROM adele_product_runs ORDER BY id',
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      expect(rows, hasLength(10));
      expect(
        inspection
            .select('SELECT count(*) AS n FROM adele_execution_run_activity')
            .single['n'],
        rows.length + 7,
      );
      await original.close();

      // Reopening publishes new objects from SQLite with no strategy or Environment.
      final fresh = AdeleRuntime(ids: MonotonicProductIdSource(seed: 'fresh'));
      addTearDown(fresh.close);
      final provider = _ProviderChannel();
      _registerProviders(fresh, provider);
      expect(fresh.store.runRecord(RunId('seed-completed')), isNull);
      for (final directory in [source, otherSource]) {
        await fresh.lifecycle.openProject(
          sourceLocation: directory.uri,
          provider: fresh.lifecycle.resolveProjectProvider(_projectProvider),
        );
      }
      expect(fresh.plugins.host, isNull);
      expect(fresh.store.session(session.id), isNot(same(session)));
      expect(fresh.lifecycle.runActivity(RunId('rich')), isNot(same(rich)));
      expect(
        fresh.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      final environment = fresh.store
          .requireSessionAuthority(session.id)
          .environmentId;
      expect(
        fresh.lifecycle.environmentRuntime.currentMaterialization(environment),
        isNull,
      );
      expect(
        inspection
            .select(
              'SELECT id, session_id, terminal_state FROM adele_product_runs ORDER BY id',
            )
            .map((row) => Map<String, Object?>.from(row)),
        rows,
      );
      expect(provider.environmentCalls, 0);
      // An absent source snapshot is not a successful empty history. Deliberately
      // publish only the product record in memory, without corrupting durable SQL.
      fresh.store.publishTerminalRun(
        RunRecord(
          id: RunId('missing-activity'),
          sessionId: session.id,
          state: RunTerminalState.completed,
        ),
      );
      await startInstalled(fresh);
      final nativeReader = _nativeHistoryHost(
        fresh,
        fresh.store.session(session.id)!,
      );
      final consumed = _Model();
      final reader = await _createRun(fresh, session.id, 'reader', consumed);
      final connection = fresh.plugins.backends.single.connection!;
      expect(await _control(connection, 'lateRead'), {'denied': true});
      await reader.start().timeout(_bound);
      expect(reader.run.state, RunState.completed);
      expect(reader.run.failure, isNull);
      expect(reader.run.interruptions, isEmpty);
      expect(consumed.requests, hasLength(1));
      final content =
          (consumed.requests.single.context.input.single
                  as SemanticMessageInput)
              .content;
      final results = (jsonDecode(content) as List)
          .map((value) => Map<String, Object?>.from(value as Map))
          .toList();
      expect(results.map((result) => result['id']), _reads);
      expect(content, isNot(contains('SECRET')));
      expect(content, isNot(contains('hostData')));
      expect(content, isNot(contains('providerDetails')));
      expect(content, isNot(contains('nativeMetadata')));
      HistoricalRunEvidence evidence(String id) {
        final result = results.firstWhere((value) => value['id'] == id);
        expect(result['sanitized'], isTrue);
        final value = HistoricalRunEvidence.fromJson(
          Map<String, Object?>.from(result['evidence'] as Map),
        );
        expect(value.activity.runId, RunId(id));
        expect(value.activity.sessionId, session.id);
        expect(result['state'], value.activity.state.name);
        return value;
      }

      for (final run in previous) {
        final value = evidence(run.run.id.value);
        expect(value.status, HistoricalRunStatus.terminal);
        expect(value.record!.state.name, run.run.state.name);
        expect(value.activity.sequence, run.activity.snapshot.sequence);
        expect(
          value.activity.models.single.outputs.single.sequence,
          run.activity.snapshot.models.single.outputs.single.sequence,
        );
        expect(
          (value.activity.models.single.outputs.single.item as ModelTextOutput)
              .content,
          'Actual previous output',
        );
      }
      expect(
        evidence('seed-completed').record!.state,
        RunTerminalState.completed,
      );
      final failed = evidence('seed-failed');
      expect(failed.record!.state, RunTerminalState.failed);
      expect(
        failed.activity.models.single.failure!.message,
        contains('Seed failure'),
      );
      expect(
        failed.activity.models.single.failure!.providerCode,
        'seed_failure',
      );
      expect(failed.activity.failure, isNotNull);
      _expectRich(evidence('rich').activity);
      final empty = evidence('empty');
      expect(empty.record!.state, RunTerminalState.completed);
      expect(empty.activity.models, isEmpty);
      expect(empty.activity.tools, isEmpty);
      expect(empty.activity.rejectedProposals, isEmpty);
      for (final id in ['paged-terminal', 'paged-interrupted']) {
        final native = await nativeReader.readHistoricalRun(RunId(id));
        final bytes = utf8.encode(jsonEncode(native.toJson()));
        expect(bytes.length, greaterThan(512 * 1024));
        final terminal = id == 'paged-terminal';
        expect(
          native.status,
          terminal
              ? HistoricalRunStatus.terminal
              : HistoricalRunStatus.interrupted,
        );
        expect(native.record?.id, terminal ? RunId(id) : null);
        expect(
          native.activity.state,
          terminal ? RunState.failed : RunState.waiting,
        );
        final outputs = native.activity.models.first.outputs;
        expect((outputs.first.item as ModelTextOutput).content, _largeText);
        final proposal =
            (outputs.last.item as ModelToolProposalOutput).proposal;
        expect((proposal.arguments['values'] as List).length, 105000);
        expect(results.singleWhere((r) => r['id'] == id), {
          'id': id,
          'state': native.activity.state.name,
          'digest': sha256.convert(bytes).toString(),
          'sanitized': true,
        });
      }
      for (final id in [
        'unknown',
        'foreign-session',
        'foreign-task',
        'foreign-project',
        'missing-activity',
        'interrupted-foreign',
      ]) {
        expect(results.singleWhere((value) => value['id'] == id), {
          'id': id,
          'failure': 'unavailable',
        });
      }
      expect(results.singleWhere((value) => value['id'] == 'reader'), {
        'id': 'reader',
        'failure': 'current_run',
      });
      for (final dimension in ['bytes', 'nodes', 'depth']) {
        for (final prefix in ['', 'interrupted-']) {
          final id = '${prefix}oversize-$dimension';
          expect(results.singleWhere((value) => value['id'] == id), {
            'id': id,
            'failure': 'result_too_large',
          });
          await expectLater(
            nativeReader.readHistoricalRun(RunId(id)),
            throwsA(
              isA<HistoricalRunEvidenceFailure>().having(
                (error) => error.code,
                'code',
                'result_too_large',
              ),
            ),
          );
        }
      }
      for (final original in interrupted) {
        final recovered = fresh.lifecycle.recoveredRun(original.runId)!;
        expect(recovered.status, RecoveredRunStatus.interrupted);
        expect(recovered.session, same(fresh.store.session(session.id)));
        expect(recovered.terminalRecord, isNull);
        expect(fresh.store.runRecord(original.runId), isNull);
        expect(fresh.lifecycle.runActivity(original.runId), isNull);
        final value = evidence(original.runId.value);
        final native = await nativeReader.readHistoricalRun(original.runId);
        expect(value.toJson(), native.toJson());
        expect(value.status, HistoricalRunStatus.interrupted);
        expect(value.record, isNull);
        expect(value.activity.state, original.state);
        expect(value.activity.sequence, original.sequence);
        expect(value.activity.models.first.outputs.map((o) => o.sequence), [
          3,
          6,
          7,
          8,
          9,
          10,
          11,
        ]);
        expect(
          value.activity.tools.first.outcome!.effectCertainty,
          EffectCertainty.knownOccurred,
        );
        expect(
          value.activity.tools[2].outcome!.disposition,
          ToolOutcomeDisposition.userRejected,
        );
        final unfinished = value.activity.tools.last;
        expect(unfinished.providerCallId, 'call-5');
        expect(unfinished.proposalSequence, 11);
        expect(unfinished.outcome, isNull);
        expect(unfinished.canonicalArguments, {'normalized': 5});
        if (original.state == RunState.waiting) {
          expect(
            unfinished.changes.last.kind,
            ToolActivityKind.approvalRequested,
          );
          expect(
            unfinished.changes.where(
              (c) => c.kind == ToolActivityKind.approvalResolved,
            ),
            isEmpty,
          );
        } else {
          expect(
            unfinished.changes.any(
              (c) => c.kind == ToolActivityKind.executionStarted,
            ),
            isTrue,
          );
          expect(value.activity.models.last.terminalSequence, isNull);
          expect(value.activity.models.last.settlement, isNull);
        }
        expect(
          () => value.toJson()['state'] = 'completed',
          throwsUnsupportedError,
        );
      }
      // Exact equality proves a healthy read after every failure, not a partial
      // oversize success or a poisoned operation masked by an empty result.
      expect(results.last, results[3]);
      expect(
        fresh.store.runRecord(reader.run.id)!.state,
        RunTerminalState.completed,
      );
      expect(
        inspection
            .select(
              'SELECT id, session_id, terminal_state FROM adele_product_runs WHERE id != ? ORDER BY id',
              [reader.run.id.value],
            )
            .map((row) => Map<String, Object?>.from(row)),
        rows,
        reason:
            'History reads must not settle an interrupted Run or alter older terminal records.',
      );
      expect(provider.environmentCalls, 0);
      expect(
        fresh.lifecycle.environmentRuntime.currentMaterialization(environment),
        isNull,
      );
      final snapshot = await _control(connection, 'snapshot') as Map;
      expect(snapshot['executionCount'], 0);
      expect(snapshot['phases'], [
        {'phase': 'materialize', 'runId': 'reader', 'denied': true},
        {'phase': 'close', 'runId': 'reader', 'denied': true},
      ]);
      final calls = (snapshot['requests'] as List)
          .cast<Map<Object?, Object?>>()
          .iterator;
      for (final id in _reads) {
        String? readId;
        var offset = 0;
        int? totalBytes;
        do {
          expect(calls.moveNext(), isTrue, reason: '$id at $offset');
          final call = calls.current;
          expect(call['request'], {
            'runId': id,
            'readId': readId,
            'offset': offset,
          });
          final page = call['page'] as Map?;
          if (page == null) {
            expect(offset, 0);
            expect(
              results.firstWhere((r) => r['id'] == id)['failure'],
              isNotNull,
            );
            break;
          }
          readId ??= page['readId'] as String;
          totalBytes ??= page['totalBytes'] as int;
          final length = page['length'] as int;
          expect(page['readId'], readId);
          expect(page['offset'], offset);
          expect(page['totalBytes'], totalBytes);
          expect(length, inInclusiveRange(1, 192 * 1024));
          offset += length;
          expect(offset, lessThanOrEqualTo(totalBytes));
        } while (offset < totalBytes);
        if (id.startsWith('paged-')) expect(offset, greaterThan(512 * 1024));
      }
      expect(calls.moveNext(), isFalse);
      expect(await _control(connection, 'lateRead'), {'denied': true});
      expect(connection.isClosed, isFalse);
      await reader.close();
    },
  );
}

Future<Object?> _control(PluginBackendConnection connection, String method) =>
    connection
        .channelFor(connection.defaultConfigurationContext, 'probe')
        .request(method, const {})
        .timeout(_bound);

KernelOrchestrationHost _nativeHistoryHost(
  AdeleRuntime runtime,
  Session session,
) => KernelOrchestrationHost(
  maxModelInvocations: 8,
  run: AgentRun(id: RunId('native-reader'), sessionId: session.id),
  lifecycle: runtime.lifecycle,
  session: session,
  strategy: runtime.lifecycle.resolveSessionStrategy(session.id),
  contextComposer: runtime.contextComposer,
  sourceContextFactory: () => throw StateError('History needs no context.'),
  model: _Model(),
  toolCatalog: ToolCatalog(),
  policy: const _NoTools(),
);

Future<SessionOrchestrationRun> _createRun(
  AdeleRuntime runtime,
  SessionId sessionId,
  String id,
  _Model model,
) async {
  final run = await createSessionOrchestrationRun(
    maxModelInvocations: 8,
    lifecycle: runtime.lifecycle,
    sessionId: sessionId,
    runId: RunId(id),
    contextComposer: runtime.contextComposer,
    model: model,
    toolCatalog: ToolCatalog(),
    policy: const _NoTools(),
  );
  addTearDown(run.close);
  return run;
}

void _retain(AdeleRuntime runtime, RunActivitySnapshot activity) =>
    runtime.lifecycle.retainTerminalRun(
      RunRecord(
        id: activity.runId,
        sessionId: activity.sessionId,
        state: RunTerminalState.values.byName(activity.state.name),
      ),
      activity,
    );

RunActivitySnapshot _empty(String id, SessionId sessionId) =>
    RunActivitySnapshot(
      runId: RunId(id),
      sessionId: sessionId,
      state: RunState.completed,
      sequence: 0,
      lifecycle: const [
        RunLifecycleActivity(sequence: 0, state: RunState.completed),
      ],
    );

RunActivitySnapshot _oversize(
  SessionId sessionId,
  String dimension, {
  bool interrupted = false,
}) {
  Object? nested;
  for (var i = 0; i < HistoricalRunEvidenceLimits.maxDepth; i++) {
    nested = {'nested': nested};
  }
  return RunActivitySnapshot(
    runId: RunId('${interrupted ? 'interrupted-' : ''}oversize-$dimension'),
    sessionId: sessionId,
    state: interrupted ? RunState.running : RunState.completed,
    sequence: interrupted ? 4 : 5,
    lifecycle: [
      const RunLifecycleActivity(sequence: 0, state: RunState.running),
      if (!interrupted)
        const RunLifecycleActivity(sequence: 5, state: RunState.completed),
    ],
    models: [
      ModelInvocationActivity(
        id: ModelInvocationId('large-model'),
        startSequence: 1,
        terminalSequence: 4,
        settlement: ModelSettlement.completed,
        metadata: ModelTerminalMetadata(),
        outputs: [
          ModelOutputActivity(
            sequence: 2,
            item: dimension == 'bytes'
                ? ModelTextOutput(
                    '\u00e9' * (HistoricalRunEvidenceLimits.maxBytes ~/ 2 + 1),
                  )
                : ModelToolProposalOutput(
                    ProviderToolProposal(
                      providerCallId: 'large-call',
                      alias: 'not-executed',
                      arguments: {
                        'value': dimension == 'nodes'
                            ? List<Object?>.filled(
                                HistoricalRunEvidenceLimits.maxNodes,
                                null,
                              )
                            : nested,
                      },
                    ),
                  ),
          ),
        ],
      ),
    ],
  );
}

RunActivitySnapshot _interrupted(
  SessionId sessionId,
  RunState state, {
  String? id,
  bool paged = false,
}) {
  final rich = _richActivity(sessionId, paged: paged);
  final running = state == RunState.running;
  final effects = rich.tools.first.effects!;
  return RunActivitySnapshot(
    runId: RunId(id ?? 'interrupted-${state.name}'),
    sessionId: sessionId,
    state: state,
    sequence: running ? 85 : 79,
    lifecycle: [
      ...rich.lifecycle.take(rich.lifecycle.length - 1),
      const RunLifecycleActivity(sequence: 79, state: RunState.waiting),
      if (running)
        const RunLifecycleActivity(sequence: 81, state: RunState.running),
    ],
    models: [
      ...rich.models,
      if (running)
        ModelInvocationActivity(
          id: ModelInvocationId('unfinished-model'),
          startSequence: 84,
          outputs: [
            ModelOutputActivity(
              sequence: 85,
              item: ModelTextOutput('Unfinished model output'),
            ),
          ],
        ),
    ],
    tools: [
      ...rich.tools,
      ToolInvocationActivity(
        id: ToolInvocationId('unfinished-tool'),
        preparedSequence: 76,
        modelInvocationId: rich.models.first.id,
        proposalSequence: 11,
        toolId: ToolId('test.tool.5'),
        alias: 'tool-5',
        providerCallId: 'call-5',
        canonicalArguments: {'normalized': 5},
        effects: effects,
        changes: [
          const ToolActivityChange(
            sequence: 76,
            kind: ToolActivityKind.prepared,
          ),
          ToolActivityChange(
            sequence: 77,
            kind: ToolActivityKind.policyEvaluated,
            effects: effects,
            policyDecision: ToolActivityPolicyDecision.ask,
          ),
          ToolActivityChange(
            sequence: 78,
            kind: ToolActivityKind.approvalRequested,
            effects: effects,
            interruptionId: RunInterruptionId('unfinished-approval'),
          ),
          if (running) ...[
            ToolActivityChange(
              sequence: 80,
              kind: ToolActivityKind.approvalResolved,
              interruptionId: RunInterruptionId('unfinished-approval'),
              approved: true,
            ),
            const ToolActivityChange(
              sequence: 82,
              kind: ToolActivityKind.executionStarted,
            ),
            ToolActivityChange(
              sequence: 83,
              kind: ToolActivityKind.progress,
              progress: ToolProgress(content: 'Effects may have begun'),
            ),
          ],
        ],
      ),
    ],
    rejectedProposals: rich.rejectedProposals,
  );
}

final _largeText = 'retained\n\u{1f642}\\"' * 50000;

RunActivitySnapshot _richActivity(SessionId sessionId, {bool paged = false}) {
  final native = ModelNativeEnvelope(
    kind: 'test.native',
    compatibility: {'private': 'SECRET compatibility'},
    data: {'opaque': 'SECRET native'},
  );
  final failure = ActivityFailure(
    kind: 'transport',
    message: 'Connection lost',
    providerCode: 'lost',
    providerDetails: {'private': 'SECRET provider details'},
  );
  final model = ModelInvocationId('rich-model');
  final proposals = [
    for (var i = 0; i < 6; i++)
      ProviderToolProposal(
        providerCallId: 'call-$i',
        alias: 'tool-$i',
        arguments: {
          'raw': i,
          if (paged && i == 5)
            'values': List<int>.generate(105000, (index) => index),
        },
      ),
  ];
  final effects = EffectDescription(
    effects: [ToolEffect.fileMutation],
    targets: [
      EffectTarget(
        uri: Uri.parse('file:///source/result'),
        scope: FileSystemScope.external,
      ),
    ],
    summary: 'Write result',
    uncertainty: EffectUncertainty.uncertain,
  );
  final tools = <ToolInvocationActivity>[];
  for (var i = 0; i < 4; i++) {
    final start = 20 + i * 10;
    final outcome = ToolOutcomeActivity(
      disposition: [
        ToolOutcomeDisposition.success,
        ToolOutcomeDisposition.policyDenied,
        ToolOutcomeDisposition.userRejected,
        ToolOutcomeDisposition.failure,
      ][i],
      failureKind: i == 3 ? ToolFailureKind.infrastructure : null,
      effectCertainty: i == 0
          ? EffectCertainty.knownOccurred
          : i == 3
          ? EffectCertainty.uncertain
          : EffectCertainty.knownNotOccurred,
      modelContent: 'Outcome $i',
      hostData: {'private': 'SECRET host data'},
    );
    final interruption = RunInterruptionId('approval-$i');
    tools.add(
      ToolInvocationActivity(
        id: ToolInvocationId('tool-$i'),
        preparedSequence: start,
        modelInvocationId: model,
        proposalSequence: 6 + i,
        toolId: ToolId('test.tool.$i'),
        alias: proposals[i].alias,
        providerCallId: proposals[i].providerCallId,
        canonicalArguments: {'normalized': i},
        effects: effects,
        outcome: outcome,
        changes: [
          ToolActivityChange(sequence: start, kind: ToolActivityKind.prepared),
          ToolActivityChange(
            sequence: start + 1,
            kind: ToolActivityKind.policyEvaluated,
            effects: effects,
            policyDecision: i == 1
                ? ToolActivityPolicyDecision.deny
                : i == 3
                ? ToolActivityPolicyDecision.allow
                : ToolActivityPolicyDecision.ask,
          ),
          if (i == 0 || i == 2) ...[
            ToolActivityChange(
              sequence: start + 2,
              kind: ToolActivityKind.approvalRequested,
              effects: effects,
              interruptionId: interruption,
            ),
            ToolActivityChange(
              sequence: start + 4,
              kind: ToolActivityKind.approvalResolved,
              interruptionId: interruption,
              approved: i == 0,
            ),
          ],
          if (i == 0 || i == 3) ...[
            ToolActivityChange(
              sequence: start + 6,
              kind: ToolActivityKind.executionStarted,
            ),
            ToolActivityChange(
              sequence: start + 7,
              kind: ToolActivityKind.progress,
              progress: ToolProgress(content: 'Progress $i'),
            ),
          ],
          ToolActivityChange(
            sequence: start + 8,
            kind: ToolActivityKind.completed,
            outcome: outcome,
          ),
        ],
      ),
    );
  }
  return RunActivitySnapshot(
    runId: RunId(paged ? 'paged-terminal' : 'rich'),
    sessionId: sessionId,
    state: RunState.failed,
    sequence: 90,
    failure: failure,
    lifecycle: const [
      RunLifecycleActivity(sequence: 0, state: RunState.running),
      RunLifecycleActivity(sequence: 23, state: RunState.waiting),
      RunLifecycleActivity(sequence: 25, state: RunState.running),
      RunLifecycleActivity(sequence: 43, state: RunState.waiting),
      RunLifecycleActivity(sequence: 45, state: RunState.running),
      RunLifecycleActivity(sequence: 90, state: RunState.failed),
    ],
    models: [
      ModelInvocationActivity(
        id: model,
        startSequence: 2,
        terminalSequence: 12,
        settlement: ModelSettlement.completed,
        metadata: ModelTerminalMetadata(
          effectiveModel: 'SECRET model',
          // One omitted field alone exceeds the entire logical byte ceiling.
          providerNativeState: paged
              ? ModelNativeEnvelope(
                  kind: 'large-native',
                  compatibility: const {},
                  data: {
                    'opaque':
                        'SECRET ${'x' * HistoricalRunEvidenceLimits.maxBytes}',
                  },
                )
              : native,
          usage: ModelUsage(
            inputTokens: 9,
            providerDetails: {'private': 'SECRET usage'},
          ),
        ),
        outputs: [
          ModelOutputActivity(
            sequence: 3,
            item: ModelTextOutput(
              paged ? _largeText : 'Retained text',
              providerItemId: 'text-item',
              providerNativeMetadata: native,
            ),
          ),
          ModelOutputActivity(
            sequence: 4,
            item: ModelNativeOutput(
              providerItemId: 'native-item',
              providerNativeMetadata: native,
              presentation: ModelNativePresentation(
                kind: 'test.summary',
                compactText: 'SECRET native-only presentation',
                data: const {'private': 'SECRET presentation data'},
              ),
            ),
          ),
          for (var i = 0; i < proposals.length; i++)
            ModelOutputActivity(
              sequence: 6 + i,
              item: ModelToolProposalOutput(
                proposals[i],
                providerItemId: 'proposal-$i',
                providerNativeMetadata: native,
              ),
            ),
        ],
      ),
      ModelInvocationActivity(
        id: ModelInvocationId('rich-failed-model'),
        startSequence: 70,
        terminalSequence: 75,
        failure: failure,
      ),
    ],
    tools: tools,
    rejectedProposals: [
      RejectedToolProposalActivity(
        sequence: 60,
        modelInvocationId: model,
        proposalSequence: 10,
        proposal: proposals[4],
        kind: ToolProposalFailureKind.unknownAlias,
        message: 'Unavailable alias',
      ),
    ],
  );
}

void _expectRich(RunActivitySnapshot activity) {
  expect(activity.state, RunState.failed);
  expect(activity.sequence, 90);
  expect(activity.lifecycle.map((item) => (item.sequence, item.state)), [
    (0, RunState.running),
    (23, RunState.waiting),
    (25, RunState.running),
    (43, RunState.waiting),
    (45, RunState.running),
    (90, RunState.failed),
  ]);
  expect(activity.failure!.kind, 'transport');
  expect(activity.failure!.message, 'Connection lost');
  expect(activity.failure!.providerCode, 'lost');
  expect(activity.models.last.failure!.providerCode, 'lost');
  final model = activity.models.first;
  expect(model.id, ModelInvocationId('rich-model'));
  expect((model.startSequence, model.terminalSequence), (2, 12));
  expect(model.settlement, ModelSettlement.completed);
  expect(model.outputs.map((item) => item.sequence), [3, 6, 7, 8, 9, 10, 11]);
  expect(
    (model.outputs.first.item as ModelTextOutput).content,
    'Retained text',
  );
  expect(
    (model.outputs.first.item as ModelTextOutput).providerItemId,
    'text-item',
  );
  expect(model.metadata, isNull);
  expect(activity.tools, hasLength(4));
  for (var i = 0; i < activity.tools.length; i++) {
    final tool = activity.tools[i];
    final proposal = model.outputs[i + 1].item as ModelToolProposalOutput;
    expect(tool.modelInvocationId, model.id);
    expect(tool.proposalSequence, model.outputs[i + 1].sequence);
    expect(tool.id, ToolInvocationId('tool-$i'));
    expect(tool.toolId, ToolId('test.tool.$i'));
    expect(tool.alias, proposal.proposal.alias);
    expect(tool.providerCallId, proposal.proposal.providerCallId);
    expect(proposal.providerItemId, 'proposal-$i');
    expect(proposal.proposal.arguments, {'raw': i});
    expect(tool.canonicalArguments, {'normalized': i});
    expect(tool.effects!.summary, 'Write result');
    expect(tool.effects!.effects, [ToolEffect.fileMutation]);
    expect(tool.effects!.targets.single.scope, FileSystemScope.external);
    expect(
      tool.effects!.targets.single.uri,
      Uri.parse('file:///source/result'),
    );
    expect(tool.effects!.uncertainty, EffectUncertainty.uncertain);
    expect(tool.outcome!.modelContent, 'Outcome $i');
    expect(tool.outcome!.hostData, isEmpty);
    expect(tool.changes.first.sequence, tool.preparedSequence);
    final executed = i == 0 || i == 3;
    expect(
      tool.changes.where(
        (item) => item.kind == ToolActivityKind.executionStarted,
      ),
      executed ? hasLength(1) : isEmpty,
    );
    expect(
      tool.changes
          .where((item) => item.kind == ToolActivityKind.progress)
          .map((item) => item.progress!.content),
      executed ? ['Progress $i'] : isEmpty,
    );
    if (i == 0 || i == 2) {
      final approval = tool.changes.singleWhere(
        (item) => item.kind == ToolActivityKind.approvalResolved,
      );
      expect(approval.interruptionId, RunInterruptionId('approval-$i'));
      expect(approval.approved, i == 0);
    }
  }
  expect(activity.tools.map((tool) => tool.outcome!.disposition), [
    ToolOutcomeDisposition.success,
    ToolOutcomeDisposition.policyDenied,
    ToolOutcomeDisposition.userRejected,
    ToolOutcomeDisposition.failure,
  ]);
  expect(activity.tools.map((tool) => tool.outcome!.effectCertainty), [
    EffectCertainty.knownOccurred,
    EffectCertainty.knownNotOccurred,
    EffectCertainty.knownNotOccurred,
    EffectCertainty.uncertain,
  ]);
  expect(
    activity.tools.last.outcome!.failureKind,
    ToolFailureKind.infrastructure,
  );
  expect(
    activity.tools[1].changes[1].policyDecision,
    ToolActivityPolicyDecision.deny,
  );
  final rejected = activity.rejectedProposals.single;
  expect(rejected.modelInvocationId, model.id);
  expect((rejected.sequence, rejected.proposalSequence), (60, 10));
  expect(rejected.kind, ToolProposalFailureKind.unknownAlias);
  expect(rejected.message, 'Unavailable alias');
  expect(rejected.proposal.providerCallId, 'call-4');
  expect(rejected.proposal.arguments, {'raw': 4});
  expect(
    activity.tools.where((tool) => tool.providerCallId == 'call-4'),
    isEmpty,
  );
  final proposedOnly = model.outputs.last.item as ModelToolProposalOutput;
  expect(proposedOnly.proposal.providerCallId, 'call-5');
  expect(proposedOnly.proposal.arguments, {'raw': 5});
  expect(
    activity.tools.where((tool) => tool.providerCallId == 'call-5'),
    isEmpty,
  );
  expect(
    activity.rejectedProposals.where(
      (item) => item.proposal.providerCallId == 'call-5',
    ),
    isEmpty,
  );
}

void _registerProviders(
  AdeleRuntime runtime,
  _ProviderChannel channel, {
  bool environment = false,
}) {
  for (final descriptor in [
    ProviderDescriptor(
      id: _projectProvider,
      capability: projectProviderCapability,
      pluginId: 'test.provider',
      displayName: 'Project',
      serviceId: projectProviderServiceId,
    ),
    if (environment)
      ProviderDescriptor(
        id: _environmentProvider,
        capability: environmentProviderCapability,
        pluginId: 'test.provider',
        displayName: 'Environment',
        serviceId: environmentProviderServiceId,
      ),
  ]) {
    final registration = runtime.registry.register(
      provider: descriptor,
      endpoint: AdeleRequestChannelEndpoint(
        channel: channel,
        serviceId: descriptor.serviceId,
        isAvailable: () => true,
      ),
    );
    addTearDown(registration.close);
  }
}

final class _ProviderChannel implements AdeleRequestChannel {
  int environmentCalls = 0;
  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    if (method == projectProviderServicePrepareSourceId) {
      return {
        'sourceLocation': payload['sourceLocation'],
        'databaseRelativePath': '.adele/data.db',
      };
    }
    expect(method, environmentProviderServiceEstablishId);
    environmentCalls++;
    return {'providerState': <String, Object?>{}, 'initialState': null};
  }
}

final class _Model implements ModelPort {
  bool fail = false;
  final requests = <SemanticModelRequest>[];
  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    requests.add(request);
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: ModelTextOutput(
        'Actual previous output',
        providerItemId: 'actual-text',
      ),
    );
    if (fail) {
      yield ModelInvocationFailedEvent(
        invocationId: request.invocationId,
        error: ModelFailure(
          kind: ModelFailureKind.providerFailure,
          providerCode: 'seed_failure',
          providerMessage: 'Seed failure',
          providerDetails: const {'private': 'SECRET actual provider details'},
        ),
      );
    } else {
      yield ModelInvocationSettledEvent(invocationId: request.invocationId);
    }
  }
}

final class _NoTools implements ToolPolicy {
  const _NoTools();
  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) =>
      throw StateError('Reading history must not execute tools or policy.');
}
