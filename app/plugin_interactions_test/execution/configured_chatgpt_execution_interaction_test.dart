@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/execution/session_execution_owners.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart'
    show chatToolNarrationGuidance;
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:openai_contract/chatgpt_authentication.dart';
import 'package:session_evaluator_contract/session_evaluator_contract.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../../../tools/backend_artifacts.dart';
import '../../test/support/agent_selector_installation.dart'
    show agentConfigurationPluginId;
import '../../test/support/model_preset_fixture.dart'
    show modelConfigurationPluginId, presetRecordType;
import '../../test/support/openai_provider_fixture.dart';
import '../../test/support/prepared_durable_chat.dart' show RecordingReadTool;
import '../../test/support/project_provider.dart';
import '../../test/support/review_execution_fixture.dart';
import '../../test/support/selection_sessions.dart';
import '../../tool/model_configuration_frontend_compiler.dart';
import '../configuration/configured_chatgpt_browser.dart';

const _model = 'gpt-6.2-sol';
const _astra = 'gpt-6.3-astra';
const _continuity = 'openai.requestContinuity.v1';
const _work = '$openaiRecordType.work-openai';
const _siwc = '$openaiSiwcType.stock-chat';
const _instructions = 'Inspect the evidence before answering.';
const _call = {
  'type': 'function_call',
  'id': 'fc-review',
  'call_id': 'call-review',
  'namespace': 'adele',
  'name': 'review_probe',
  'arguments': '{}',
  'status': 'completed',
};
const _bound = Duration(seconds: 15);

void main() {
  final repository = Directory.current.parent;
  final prepared = PreparedOpenaiProvider(repository);
  final artifacts = <String, File>{};
  late List<int> editor;
  setUpAll(() async {
    await prepared.prepare(
      entrypoint: 'app/test/core/fixtures/openai_siwc_loopback.dart',
    );
    for (final (id, package) in [
      (modelConfigurationPluginId, 'model_configuration'),
      (agentConfigurationPluginId, 'agent_configuration'),
      (chatStrategyPluginId.value, 'chat_strategy'),
      (sessionEvaluatorPluginId.value, 'session_evaluator'),
    ]) {
      artifacts[id] = await prepared.compileBackend(
        'plugins/$package/packages/backend/bin/${package}_backend.dart',
        '$package.aot',
      );
    }
    editor = await Isolate.run(
      () => compileModelConfigurationFrontend(repositoryRoot: repository),
    );
  });

  late OpenaiProviderFixture host;
  late ManagedSiwcPeer peer;
  late Directory source;
  final bodies = <Map<String, Object?>>[];
  List<Map<String, Object?>>? nextItems;
  final record = ChatGptRecord(recordId: 'stock-chat');
  setUp(() async {
    host = await prepared.prepareFixture(
      installConsumer: (root) async {
        for (final MapEntry(:key, :value) in artifacts.entries) {
          final dir = await Directory('$root/$key').create(recursive: true);
          await value.copy('${dir.path}/backend.aot');
          final frontend = key == modelConfigurationPluginId;
          if (frontend) {
            await File('${dir.path}/frontend.evc').writeAsBytes(editor);
          }
          await publishStockPluginInstallation(
            repositoryRoot: repository,
            installationDirectory: dir,
            pluginId: key,
            displayName: key,
            backend: true,
            frontend: frontend,
          );
        }
      },
    );
    bodies.clear();
    nextItems = null;
    peer = await ManagedSiwcPeer.start(
      now: DateTime.now,
      catalogModelIds: const [_model, 'fixture-unknown', _astra],
      responseItems: (body) {
        bodies.add(body);
        final items = nextItems;
        nextItems = null;
        return items;
      },
    );
    addTearDown(peer.close);
    source = await Directory('${host.directory.path}/project').create();
    host.catalogModels['/work/models'] = [_model];
    host.startupArguments[openaiId] = ['${peer.port}', '${host.server.port}'];
    await host.settings.createRecord(
      RecordTypeId(openaiSiwcType),
      ConfigurationRecordId(record.recordId),
      {'display-name': 'Stock ChatGPT'},
    );
  });

  late Session session;
  late NativeAdeleRuntime app;
  late ChatGptAuthenticationServiceClient auth;
  late ModelPresetSelectionServiceClient presets;
  late AgentSelectionServiceClient agents;
  late ChatSessionServiceClient chat;
  late SessionEvaluationHandoffServiceClient handoffs;
  late SessionExecutionController owner;
  late ReviewExecutionFixture tool;
  late ExtensionRegistration tools;
  var policyCalls = 0;

  Future<void> withSession(
    WidgetTester tester,
    Future<void> Function(ProviderSettings) exercise, {
    SessionId? restore,
    ModelToolContribution? reader,
  }) async {
    app = NativeAdeleRuntime(localStateRoot: () => host.roots.localStateRoot);
    final provider = TestProjectProvider(app.registry);
    addTearDown(provider.close);
    await host.withApplication(tester, app, (ui, _) async {
      AdeleStreamChannel channel(String plugin, String service) {
        final connection = host.bootstrap.backends
            .singleWhere((b) => b.installation.metadata.id.value == plugin)
            .connection!;
        return connection.channelFor(
          connection.defaultConfigurationContext,
          service,
        );
      }

      auth = ChatGptAuthenticationServiceClient(
        channel(openaiId, chatGptAuthenticationServiceId),
      );
      presets = ModelPresetSelectionServiceClient(
        channel(modelConfigurationPluginId, modelPresetSelectionServiceId),
      );
      agents = AgentSelectionServiceClient(
        channel(agentConfigurationPluginId, agentSelectionServiceId),
      );
      chat = ChatSessionServiceClient(
        channel(chatStrategyPluginId.value, chatSessionServiceId),
      );
      handoffs = SessionEvaluationHandoffServiceClient(
        channel(
          sessionEvaluatorPluginId.value,
          sessionEvaluationHandoffServiceId,
        ),
      );
      final project = await app.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: app.lifecycle.resolveProjectProvider(provider.providerId),
      );
      session = restore == null
          ? app.lifecycle.createSession(
              taskId: (await createSelectionTask(app, project)).task.id,
              strategyId: chatStrategyId,
            )
          : app.store.session(restore)!;
      tool = ReviewExecutionFixture();
      // Register only the deterministic tool, never this fixture's model.
      tools = app.extensions.register(
        point: modelToolContributions,
        id: ExtensionId('test.review.tools'),
        value: reader ?? tool,
      );
      policyCalls = 0;
      final policy = app.extensions.register(
        point: toolAuthorizationPolicies,
        id: ExtensionId('test.review.ask'),
        value: ToolAuthorizationPolicyContribution(
          evaluate: (_) {
            policyCalls++;
            return ToolAuthorizationDecision.ask;
          },
        ),
      );
      final owners = SessionExecutionOwners(runtime: app);
      owner = owners.getOrCreate(session);
      try {
        await exercise(ui);
      } finally {
        await owners.close();
        await policy.close();
        await tools.close();
      }
    });
  }

  ConfiguredBinding pair() => host.captureSiwc(record.recordId);
  Future<void> authorize(ChatGptAuthorizationIntent intent) async {
    final previous = pair();
    final result = await auth.authorize(record, intent).single;
    expect(result.outcome, ChatGptOutcome.planAuthorized);
    expect(result.publication, ChatGptPublication.applied);
    expect(result.status?.state, ChatGptAuthState.planAuthorized);
    previous.expectReplacement(pair());
  }

  Future<void> createPreset(
    String provider, {
    String model = _model,
    String? effort,
  }) async {
    await host.settings.createRecord(
      presetRecordType,
      ConfigurationRecordId('review'),
      {
        'name': 'Code review',
        'model': {'provider-id': provider, 'model-id': model},
        'reasoning-effort': ?effort,
      },
    );
  }

  ConfigurationStore presetFile() => ConfigurationStore(
    host.roots,
  ).recordFile(collectionId: 'model-presets', fileName: 'code-review.toml');
  Future<void> selectPreset() async {
    final selection = await presets.updateSessionSelection(
      session.id.value,
      'review',
      0,
    );
    expect((selection.selectedPresetId, selection.revision), ('review', 1));
  }

  Future<void> expectSelected() async {
    final selection = await presets.readSessionSelection(session.id.value);
    expect((selection.selectedPresetId, selection.revision), ('review', 1));
  }

  Future<RunId> advance(String prompt, RunState expected) async {
    await chat.appendUserMessage(session.id.value, prompt);
    final run = await owner.startRun();
    await owner.activeRunFuture?.timeout(_bound);
    expect(owner.stateForRun(run), expected, reason: owner.failureMessage);
    return run;
  }

  Future<void> approve() async {
    expect(
      owner.resolveApproval(owner.pendingApproval!, approved: true),
      isTrue,
    );
    await owner.activeRunFuture!.timeout(_bound);
  }

  Map<String, Object?> message(
    String role,
    String text, {
    String? id,
    String? phase,
  }) => {
    'type': 'message',
    'role': role,
    'content': [
      {
        'type': role == 'user' ? 'input_text' : 'output_text',
        'text': text,
        if (role == 'assistant') 'annotations': <Object?>[],
      },
    ],
    'id': ?id,
    'phase': ?phase,
    if (role == 'assistant') 'status': 'completed',
  };

  Map<String, Object?> reasoning(String id) => {
    'type': 'reasoning',
    'id': 'rs-$id',
    'summary': <Object?>[],
    'encrypted_content': 'opaque-$id',
  };

  List<Map<String, Object?>> input([int? index]) =>
      (bodies[index ?? bodies.length - 1]['input']! as List)
          .cast<Map<String, Object?>>();

  // Independent of the provider's comparison state. Check exact serialized
  // prefixes (including key order), and every item appended by the script.
  void checkGrowth(int n, List<Map<String, Object?>> suffix) {
    expect(bodies, hasLength(n));
    final current = input();
    if (n == 1) {
      expect(current.first['role'], 'developer');
      expect(current.first['content'], contains(_instructions));
      expect(current.skip(1), suffix);
      return;
    }
    final previous = input(n - 2);
    expect(
      jsonEncode(current.take(previous.length).toList()) ==
          jsonEncode(previous),
      isTrue,
      reason: 'input prefix at request $n',
    );
    String settings(Map<String, Object?> body) =>
        jsonEncode(Map.of(body)..remove('input'));
    expect(settings(bodies.last), settings(bodies.first), reason: 'request $n');
    expect(current.skip(previous.length), suffix, reason: 'request $n');
    final bytes = peer.requestBodyBytes;
    expect(
      bytes.last - bytes[n - 2],
      suffix.fold<int>(
        0,
        (size, item) => size + 1 + utf8.encode(jsonEncode(item)).length,
      ),
      reason: 'request $n',
    );
  }

  // Use the installed Prepare Evaluation Handoff service after a complete
  // application restart, not a collector over the still-open Project.
  Future<({List<Map<String, Object?>> models, Map<String, Object?> summary})>
  reopenedHandoff(
    WidgetTester tester,
    List<(String, String, String?)> entries,
    List<RunActivitySnapshot> activities,
  ) async {
    late Map<String, Object?> evidence, summary;
    await withSession(tester, restore: session.id, (ui) async {
      await ui.dismiss();
      final path = await handoffs.prepareSession(session.id.value).single;
      final directory = File(path).parent;
      final raw = await File('${directory.path}/evidence.json').readAsString();
      final overview = await File(
        '${directory.path}/summary.json',
      ).readAsString();
      expect(raw.contains('openai.continuity.v1'), isFalse);
      expect(raw.contains('fingerprint'), isFalse);
      expect(raw.contains('opaque-'), isFalse);
      expect(overview.contains('openai'), isFalse);
      expect(peer.containsSessionId(raw), isFalse);
      expect(peer.containsSessionId(overview), isFalse);
      evidence = jsonDecode(raw) as Map<String, Object?>;
      summary = jsonDecode(overview) as Map<String, Object?>;
      expect(
        (summary['context'] as Map)['cache_ratios'],
        startsWith('omitted_'),
      );
    });
    final conversation = ((evidence['conversation'] as Map)['entries'] as List)
        .cast<Map<String, Object?>>();
    expect(
      conversation.map((e) => (e['role'], e['content'], e['run_id'])),
      entries,
    );
    final runs = {
      for (final run in (evidence['runs'] as List).cast<Map<String, Object?>>())
        run['id']: run['evidence'] as Map,
    };
    expect(runs, hasLength(activities.length));
    final models = <Map<String, Object?>>[];
    for (final activity in activities) {
      final id = activity.runId.value;
      final rows = (runs[id]!['model_invocations'] as List)
          .cast<Map<String, Object?>>();
      expect(rows, hasLength(activity.models.length));
      for (final (turn, row) in rows.indexed) {
        final i = models.length;
        models.add(row);
        final live = activity.models[turn];
        expect((row['run_id'], row['invocation_id']), (id, live.id.value));
        expect(row['native_state_kind'], isNull);
        final encoded = row['usage_provider_details_json'] as String?;
        expect(row['usage_present'], encoded == null ? 0 : 1);
        final details = encoded == null ? null : jsonDecode(encoded);
        expect(details, live.metadata!.usage?.providerDetails);
        if (encoded == null) continue;
        // A whole-map allowlist also excludes opaque handles, fingerprints,
        // replay contents and any growing list of historical observations.
        final items = input(i);
        final previous = turn == 0 ? 0 : input(i - 1).length;
        final types = <String, int>{};
        for (final item in items.skip(previous)) {
          final type = (item['role'] ?? item['type'])! as String;
          types[type] = (types[type] ?? 0) + 1;
        }
        expect(details, {
          _continuity: {
            'local': {
              'profile': 'siwc',
              'sessionIdHeaderSent': true,
              'status': turn == 0 ? 'initial' : 'match',
              'inputItems': items.length,
              'requestBytes': peer.requestBodyBytes[i],
              'httpAttempts': 1,
              'transportRetries': 0,
              'reasoningEffort': (bodies[i]['reasoning'] as Map)['effort'],
              if (turn > 0) ...{
                'previousInputItems': previous,
                'matchingItems': previous,
                'inputPrefix': true,
                'instructionsChanged': false,
                'toolsChanged': false,
                'settingsChanged': false,
                'ownerCompatible': true,
                'appendedItems': items.length - previous,
                'appendedTypes': types,
                'intervalMs': greaterThanOrEqualTo(0),
              },
            },
          },
        }, reason: 'request ${i + 1}');
      }
    }
    expect(peer.responses, List.filled(models.length, 1));
    expect(peer.sessionRoutes, List.filled(models.length, 0));
    expect(peer.badRequests, 0);
    expect(
      peer.requestHeaderNames,
      everyElement(
        isIn({
          'accept',
          'authorization',
          'session_id',
          'content-type',
          'accept-encoding',
          'host',
          'user-agent',
          'transfer-encoding',
          'content-length',
          'connection',
        }),
      ),
    );
    return (models: models, summary: summary);
  }

  testWidgets(
    'a browsed ChatGPT preset and independent Agent reopen into a stock Chat tool Run',
    (tester) => tester.runAsync(() async {
      await createPreset(_work);
      await host.settings.createRecord(
        RecordTypeId('$agentConfigurationPluginId.agent'),
        ConfigurationRecordId('reviewer'),
        {'name': 'Reviewer', 'instructions': _instructions},
      );
      await withSession(tester, (ui) async {
        await authorize(ChatGptAuthorizationIntent.initial);
        await selectChatGptPreset(tester, host, ui, peer);
        final saved = presetFile().load().document;
        expect(
          saved.tableKeys(['values']),
          unorderedEquals(['name', 'model', 'reasoning-effort']),
        );
        expect(
          saved.tableKeys(['values', 'model']),
          unorderedEquals(['provider-id', 'model-id']),
        );
        expect(saved.source.contains('[credentials'), isFalse);
        await selectPreset();
        expect(
          (await agents.readSessionSelection(session.id.value)).selectedAgentId,
          isNull,
        );
        await agents.updateSessionSelection(session.id.value, 'reviewer', 0);
        await ui.dismiss();
      });

      final before = peer.requests;
      await withSession(tester, restore: session.id, (ui) async {
        await ui.dismiss();
        expect(
          (await auth.readStatus(record)).state,
          ChatGptAuthState.planAuthorized,
        );
        await expectSelected();
        expect(
          (await agents.readSessionSelection(session.id.value)).selectedAgentId,
          'reviewer',
        );
        expect(
          peer.requests,
          before,
          reason: 'Reopen needs no OAuth or catalog request.',
        );
        final captured = pair();
        nextItems = [_call];
        const prompt = 'Review the evidence once.';
        final run = await advance(prompt, RunState.waiting);
        expect(peer.responses, [1]);
        expect(
          owner.pendingApproval!.toolId,
          ReviewExecutionFixture.toolId.value,
        );
        expect(tool.executedSessions, isEmpty);
        await approve();
        expect(
          owner.stateForRun(run),
          RunState.completed,
          reason: owner.failureMessage,
        );
        expect(peer.responses, [1, 1]);
        captured.expectSame(pair());
        for (final body in bodies) {
          expect(body['model'], _model);
          expect((body['reasoning']! as Map)['effort'], 'medium');
          final input = (body['input']! as List).cast<Map<String, Object?>>();
          expect(input.first['role'], 'developer');
          expect(input.first['content'], contains(_instructions));
          expect((input[1]['content'] as List).single['text'], prompt);
          final namespace = (body['tools']! as List).single as Map;
          expect(
            (namespace['type'], namespace['name']),
            ('namespace', 'adele'),
          );
          expect((namespace['tools'] as List).single['name'], 'review_probe');
        }
        final result = owner.retainedActivityForRun(run)!.tools.single;
        expect(
          (result.toolId, result.alias, result.providerCallId),
          (ReviewExecutionFixture.toolId, 'review_probe', 'call-review'),
        );
        expect(result.outcome!.disposition, ToolOutcomeDisposition.success);
        expect(
          (bodies.last['input']! as List).cast<Map<String, Object?>>().where(
            (i) => i['type'] == 'function_call_output',
          ),
          [
            {
              'type': 'function_call_output',
              'call_id': result.providerCallId,
              'output': result.outcome!.modelContent,
            },
          ],
        );
        expect(tool.executedSessions, [session.id.value]);
        final history = await chat.snapshot(session.id.value);
        expect(history.entries.map((e) => (e.role, e.content, e.runId)), [
          ('user', prompt, run.value),
          ('assistant', 'Hello.', null),
        ]);
        final continuation = bodies.last;
        const followUp = 'Which evidence?';
        await advance(followUp, RunState.completed);
        captured.expectSame(pair());
        expect(peer.responses, [1, 1, 1]);
        expect(peer.sessionRoutes, [0, 0, 0]);
        expect(tool.executedSessions, [session.id.value]);
        final prefix = continuation['input']! as List;
        expect(prefix[2], _call);
        expect(bodies.last, {
          ...continuation,
          'input': [
            ...prefix,
            {
              'type': 'message',
              'id': 'msg-test',
              'role': 'assistant',
              'status': 'completed',
              'content': [
                {
                  'type': 'output_text',
                  'text': 'Hello.',
                  'annotations': <Object?>[],
                },
              ],
            },
            {
              'type': 'message',
              'role': 'user',
              'content': [
                {'type': 'input_text', 'text': followUp},
              ],
            },
          ],
        });
        expect(host.requests.map((r) => r['method']), everyElement('GET'));
        expect(peer.browserCalls, 1);
        expect(peer.badRequests, 0);
      });
    }),
  );

  testWidgets(
    'ChatGPT replays a failed Run prefix natively only for the same sign-in',
    (tester) => tester.runAsync(() async {
      await createPreset(_siwc, effort: 'medium');
      await withSession(tester, (ui) async {
        await ui.dismiss();
        await authorize(ChatGptAuthorizationIntent.initial);
        await selectPreset();
        await chat.configureSession(session.id.value, _instructions);
        final captured = pair();
        const prompt = 'Inspect once.';
        const partial = 'The evidence suggests...';
        const followUp = 'What was observed?';
        const changed = 'Answer in one word.';
        const count = 'How often?';
        const afterReconnect = 'Check the history.';

        Future<List<Map<String, Object?>>> ask(String text) async {
          final run = await advance(text, RunState.completed);
          final activity = owner.retainedActivityForRun(run)!;
          expect(activity.tools, isEmpty);
          expect(activity.rejectedProposals, isEmpty);
          expect(tool.executedSessions, [session.id.value]);
          return input();
        }

        // Noncanonical spelling and item ID distinguish native from portable.
        final call = {..._call, 'arguments': '{ }'};
        nextItems = [call];
        final failed = await advance(prompt, RunState.waiting);
        nextItems = [message('assistant', partial, id: 'msg-partial')];
        peer.failResponse = true;
        await approve();
        peer.failResponse = false;
        expect(owner.stateForRun(failed), RunState.failed);
        final activity = owner.retainedActivityForRun(failed)!;
        final result = activity.tools.single;
        expect(result.outcome!.disposition, ToolOutcomeDisposition.success);
        expect(activity.models, hasLength(2));
        final tail = activity.models.last;
        expect(tail.failure!.kind, 'providerFailure');
        expect((tail.outputs.single.item as ModelTextOutput).content, partial);
        expect(tool.executedSessions, [session.id.value]);
        final live = input();
        final offered = bodies.last['tools'];
        expect(offered, isNotEmpty);
        expect(live.first['role'], 'developer');
        expect(live.first['content'], contains(_instructions));
        expect(live.skip(1), [
          message('user', prompt),
          call,
          {
            'type': 'function_call_output',
            'call_id': call['call_id'],
            'output': result.outcome!.modelContent,
          },
        ]);

        // Compare the actual peer-decoded inputs, including JSON key order.
        final replay = await ask(followUp);
        expect(jsonEncode(replay.sublist(0, live.length)), jsonEncode(live));
        expect(bodies.last['tools'], offered);
        final observation = replay[live.length];
        final text = (observation['content']! as List).single['text'] as String;
        expect(replay.skip(live.length), [
          message('assistant', text),
          message('user', followUp),
        ]);
        expect(text, startsWith('Historical execution observations '));
        expect(text, isNot(contains('msg-partial')));
        expect(text, isNot(contains(result.outcome!.modelContent)));
        final record =
            jsonDecode(text.split('Historical Run JSON:\n').last)
                as Map<String, Object?>;
        expect(record['runId'], failed.value);
        expect(record['terminalStatus'], 'failed');
        expect(record['replayedThroughSequence'], result.changes.last.sequence);
        final events = (record['events']! as List).cast<Map<String, Object?>>();
        expect(events.where((e) => e['kind'] == 'assistantText'), [
          {
            'sequence': tail.outputs.single.sequence,
            'kind': 'assistantText',
            'modelInvocationId': tail.id.value,
            'content': partial,
          },
        ]);
        expect(
          events.lastWhere((e) => e['kind'] == 'modelTerminal')['failure'],
          containsPair('kind', tail.failure!.kind),
        );

        await chat.configureSession(session.id.value, changed);
        await tools.close();
        nextItems = [message('assistant', 'Once.', id: 'msg-count')];
        final fresh = await ask(count);
        captured.expectSame(pair());
        expect(bodies.last['tools'], isEmpty);
        expect(fresh.first, {
          'role': 'developer',
          'content': (live.first['content']! as String).replaceFirst(
            _instructions,
            changed,
          ),
        });
        expect(fresh.skip(1), [
          ...replay.skip(1),
          message('assistant', 'Hello.', id: 'msg-test'),
          message('user', count),
        ]);

        await authorize(ChatGptAuthorizationIntent.reconnect);
        expect(await ask(afterReconnect), [
          fresh.first,
          live[1],
          Map.of(_call)..remove('id'),
          live.last,
          observation,
          message('user', followUp),
          message('assistant', 'Hello.'),
          message('user', count),
          message('assistant', 'Once.'),
          message('user', afterReconnect),
        ]);
        expect(peer.responses, [1, 1, 1, 1, 2]);
        expect(peer.sessionRoutes, [0, 0, 0, 0, 1]);
        expect(peer.badRequests, 0);
      });
    }),
  );

  testWidgets(
    'configured ChatGPT preserves cumulative input and usage across ten live Chat Runs',
    (tester) => tester.runAsync(() async {
      const original =
          'upload: "small"\nlatency=125\tunit=\u00b5s\nlimit=200\n';
      const revised = 'upload: "small"\nlatency=170\tunit=\u00b5s\nlimit=200\n';
      const rule = 'release gate\nmaximum=160\n';
      const adjusted = 'release gate\nmaximum=180\n';
      final baseline = await File(
        '${source.path}/baseline.txt',
      ).writeAsString(original);
      final details = await File(
        '${source.path}/details.txt',
      ).writeAsString(rule);
      final reader = RecordingReadTool(baseline, details: details);
      final entries = <(String, String, String?)>[];
      final activities = <RunActivitySnapshot>[];
      final invocations = <String>[];
      await createPreset(_siwc, effort: 'medium');
      await withSession(tester, reader: reader, (ui) async {
        await ui.dismiss();
        await authorize(ChatGptAuthorizationIntent.initial);
        await selectPreset();
        await chat.configureSession(session.id.value, _instructions);
        final captured = pair();
        final executions = <String>[];
        var suffix = <Map<String, Object?>>[];
        late RunActivitySnapshot failed;

        // The failed response still proposed a tool, but the proposal can
        // appear only inside the observation, never as a replayable call.
        Map<String, Object?> unfinished(Map<String, Object?> observation) {
          final text =
              (observation['content']! as List).single['text'] as String;
          expect(text, startsWith('Historical execution observations '));
          final record =
              jsonDecode(text.split('Historical Run JSON:\n').last) as Map;
          expect(record['runId'], failed.runId.value);
          expect(record['terminalStatus'], 'failed');
          expect(
            record['replayedThroughSequence'],
            failed.tools.last.changes.last.sequence,
          );
          final events = (record['events'] as List)
              .cast<Map<String, Object?>>();
          expect(
            events.singleWhere((e) => e['kind'] == 'toolProposed')['proposal'],
            containsPair('providerCallId', 'read-7'),
          );
          expect(
            record['missingObservations'],
            contains(containsPair('kind', 'proposalResolutionNotRecorded')),
          );
          for (final excluded in [
            'rs-7',
            'opaque-7',
            'fc-7',
            'latency=',
            'maximum=',
          ]) {
            expect(text, isNot(contains(excluded)));
          }
          return message('assistant', text);
        }

        // One Run: approve each scripted read, then answer or fail with an
        // unresolved proposal. Each response supplies the next expected suffix.
        Future<void> send(
          String prompt,
          String? answer, {
          List<(String, String)> reads = const [],
        }) async {
          suffix.add(message('user', prompt));
          late RunId run;
          for (var turn = 0; turn <= reads.length; turn++) {
            final n = invocations.length + 1;
            final read = turn < reads.length ? reads[turn] : null;
            final failure = read == null && answer == null;
            final output = [
              reasoning('$n'),
              if (read != null || answer == null)
                {
                  ..._call,
                  'id': 'fc-$n',
                  'call_id': 'read-$n',
                  'name': 'read_fixture',
                  'arguments': '{ "path" : "${read?.$1 ?? 'details.txt'}" }',
                }
              else
                message(
                  'assistant',
                  answer,
                  id: 'msg-$n',
                  phase: 'final_answer',
                ),
              if (read != null) reasoning('after-$n'),
            ];
            nextItems = output;
            peer.failResponse = failure;
            // No usage on the middle turn of Run 4. Even the failed seventh
            // response must compare against request 6, not the older fifth.
            peer.responseUsage = n == 6
                ? null
                : {
                    'input_tokens': 100 * n,
                    'output_tokens': n,
                    'input_tokens_details': {
                      if (!failure) 'cached_tokens': 10 * (n - 1),
                      if (n == 1 || failure)
                        'cache_write_tokens': failure ? 3 : 0,
                    },
                  };
            final state = read != null
                ? RunState.waiting
                : failure
                ? RunState.failed
                : RunState.completed;
            if (turn == 0) {
              run = await advance(prompt, state);
              entries.add(('user', prompt, run.value));
            } else {
              await approve();
              expect(
                owner.stateForRun(run),
                state,
                reason: owner.failureMessage,
              );
              executions.add(run.value);
            }
            invocations.add(run.value);
            expect(reader.runIds, executions);
            expect(policyCalls, executions.length + (read == null ? 0 : 1));
            if (turn == 0 && prompt == 'Continue') {
              final previous = input(n - 2);
              suffix.insert(0, unfinished(input()[previous.length]));
            }
            checkGrowth(n, suffix);
            suffix = [
              if (!failure) ...output,
              if (read != null)
                {
                  'type': 'function_call_output',
                  'call_id': 'read-$n',
                  'output': '${read.$1}:\n${read.$2}',
                },
            ];
          }
          final activity = owner.retainedActivityForRun(run)!;
          activities.add(activity);
          expect(activity.rejectedProposals, isEmpty);
          expect(
            activity.tools.map((t) => t.canonicalArguments['path']),
            reads.map((r) => r.$1),
          );
          if (answer == null) {
            failed = activity;
            expect(failed.models.last.failure!.kind, 'providerFailure');
            expect(failed.models.last.outputs.map((o) => o.item), [
              isA<ModelNativeOutput>(),
              isA<ModelToolProposalOutput>(),
            ]);
          } else {
            entries.add(('assistant', answer, null));
          }
        }

        await send(
          'Read baseline.txt. Which upload?',
          'Small.',
          reads: [('baseline.txt', original)],
        );
        await baseline.writeAsString(revised);
        await send('What was its latency?', '125 microseconds.');
        await send('How far below the limit?', '75 microseconds.');
        await send(
          'Compare the revised baseline and details.txt gate.',
          null,
          reads: [('baseline.txt', revised), ('details.txt', rule)],
        );
        await details.writeAsString(adjusted);
        await send(
          'Continue',
          'The adjusted gate now passes.',
          reads: [('details.txt', adjusted)],
        );
        await send('By how much?', '10 microseconds.');
        await send('Would the previous gate pass?', 'No, 170 exceeds 160.');
        await send(
          'What changed from the initial latency?',
          'It rose by 45 microseconds.',
        );
        await send('Did the baseline limit change?', 'It stayed at 200.');
        await send('List the two gate values in order.', '160, then 180.');
        captured.expectSame(pair());
        expect(executions, hasLength(4));
      });
      expect(activities, hasLength(10));
      final (:models, :summary) = await reopenedHandoff(
        tester,
        entries,
        activities,
      );
      expect(models, hasLength(14));
      expect(models.map((m) => m['run_id']), invocations);
      for (final (index, model) in models.indexed) {
        final n = index + 1;
        expect((
          model['settlement'],
          model['failure_kind'],
        ), n == 7 ? (null, 'providerFailure') : ('completed', null));
        expect(model['usage_present'], n == 6 ? 0 : 1);
        expect(model['input_tokens'], n == 6 ? null : 100 * n);
        expect(model['output_tokens'], n == 6 ? null : n);
        expect(
          model['cache_read_tokens'],
          n == 6 || n == 7 ? null : 10 * index,
        );
        expect(model['cache_write_tokens'], switch (n) {
          1 => 0,
          7 => 3,
          _ => null,
        });
      }
      final tools = summary['tools'] as Map;
      expect(tools['observed_execution_starts'], 4);
      expect(tools['recorded_completions'], 4);
      expect((tools['approvals'] as Map)['requests'], 4);
      expect((tools['approvals'] as Map)['approved'], 4);
      final modelSummary = summary['models'] as Map;
      expect(modelSummary['with_reported_usage'], 13);
      expect(modelSummary['usage'], {
        for (final (key, total, count) in [
          ('input_tokens', 9900, 13),
          ('output_tokens', 99, 13),
          ('cache_read_tokens', 800, 12),
          ('cache_write_tokens', 3, 2),
        ])
          key: {
            'reported_total': total,
            'contributing_invocations': count,
            'denominator_invocations': 14,
            'coverage': 'partial',
          },
      });
    }),
  );

  testWidgets(
    '39 SIWC invocations in one Chat Run agree with captured HTTP and reopened evidence',
    (tester) => tester.runAsync(() async {
      const prompt = 'Compare the upload samples in each batch.';
      const answer = 'All batches reviewed.';
      const guidance = 'Report latency in \u00b5s.';
      final baseline = File('${source.path}/baseline.txt');
      final details = File('${source.path}/details.txt');
      final reader = RecordingReadTool(baseline, details: details);
      late RunActivitySnapshot activity;
      await createPreset(_siwc, model: _astra, effort: 'xhigh');
      await withSession(tester, reader: reader, (ui) async {
        await ui.dismiss();
        await authorize(ChatGptAuthorizationIntent.initial);
        await selectPreset();
        await chat.configureSession(session.id.value, _instructions);
        final captured = pair();
        var captures = 0;
        final context = app.extensions.register(
          point: inferenceContextSources,
          id: ExtensionId('test.batch.instructions'),
          value: InferenceContextSourceContribution(
            failureMode: InferenceContextFailureMode.required,
            snapshot: (_) async => [
              InferenceInstructionMaterial(
                key: 'batch',
                text: guidance,
                revision: '${++captures}',
              ),
            ],
          ),
        );
        addTearDown(context.close);

        late RunId run;
        var suffix = [message('user', prompt)];
        for (var n = 1; n <= 39; n++) {
          // Large initial reads, then progressively smaller follow-ups.
          final (count, rows) = switch (n) {
            <= 12 => (4, 240),
            <= 22 => (4, 150),
            <= 38 => (3, 60),
            _ => (0, 0),
          };
          final output = [
            reasoning('$n'),
            if (n <= 30)
              message(
                'assistant',
                'Checking batch $n \u2014 latency in \u00b5s.',
                id: 'msg-$n',
                phase: 'commentary',
              ),
            for (var j = 0; j < count; j++)
              {
                ..._call,
                'id': 'fc-$n-$j',
                'call_id': 'read-$n-$j',
                'name': 'read_fixture',
                'arguments':
                    '{ "path" : "${j.isEven ? 'baseline' : 'details'}.txt" }',
              },
            if (count > 0)
              reasoning('after-$n')
            else
              message('assistant', answer, id: 'msg-$n', phase: 'final_answer'),
          ];
          nextItems = output;
          // Synthetic usage is independent of request size and prefix matches.
          peer.responseUsage = {
            'input_tokens': 4000 * n,
            'output_tokens': 700,
            'input_tokens_details': {
              'cached_tokens': 0,
              'cache_write_tokens': 0,
            },
          };
          if (n == 1) {
            run = await advance(prompt, RunState.waiting);
          } else {
            await approve(); // Last read of the preceding batch.
          }
          checkGrowth(n, suffix);
          suffix = [...output];
          // Rotate the synthetic files between approvals. Later requests must
          // retain the exact earlier contents, not a reread of the same path.
          for (var j = 0; j < count; j++) {
            final file = j.isEven ? baseline : details;
            final text = [
              for (var i = 0; i < rows; i++)
                'batch_$n/part_$j\t"upload_$i"\tlatency=${n + i}\u00b5s\n',
            ].join();
            await file.writeAsString(text);
            suffix.add({
              'type': 'function_call_output',
              'call_id': 'read-$n-$j',
              'output': '${file.uri.pathSegments.last}:\n$text',
            });
            if (j + 1 < count) await approve();
          }
        }
        expect(
          owner.stateForRun(run),
          RunState.completed,
          reason: owner.failureMessage,
        );
        captured.expectSame(pair());
        expect(captures, 39);
        expect(reader.runIds, List.filled(136, run.value));
        expect(input(), hasLength(380));
        expect(peer.requestBodyBytes.last, inInclusiveRange(900000, 1200000));
        expect(bodies.first, {
          'model': _astra,
          'input': [
            {
              'role': 'developer',
              'content':
                  '$chatToolNarrationGuidance\n\n$_instructions\n\n$guidance',
            },
            message('user', prompt),
          ],
          'tools': [
            {
              'type': 'namespace',
              'name': 'adele',
              'description': 'Functions provided by ADELE.',
              'tools': [
                {
                  'type': 'function',
                  'name': 'read_fixture',
                  'description': 'Read baseline.txt or details.txt.',
                  'parameters': {'type': 'object'},
                  'strict': false,
                },
              ],
            },
          ],
          'tool_choice': 'auto',
          'parallel_tool_calls': true,
          'reasoning': {'effort': 'xhigh'},
          'include': ['reasoning.encrypted_content'],
          'store': false,
          'stream': true,
        });
        activity = owner.retainedActivityForRun(run)!;
      });
      final (:models, :summary) = await reopenedHandoff(
        tester,
        [('user', prompt, activity.runId.value), ('assistant', answer, null)],
        [activity],
      );
      expect(models, hasLength(39));
      expect(models.map((m) => m['settlement']), everyElement('completed'));
      expect(
        models.map((m) => (m['cache_read_tokens'], m['cache_write_tokens'])),
        everyElement((0, 0)),
      );
      expect((summary['models'] as Map)['with_reported_usage'], 39);
      expect((summary['tools'] as Map)['recorded_completions'], 136);
    }),
  );

  testWidgets(
    'reconnect fences a waiting Run; renewal and explicit sign-in reuse only the saved semantic reference',
    (tester) => tester.runAsync(() async {
      await createPreset(_siwc, effort: 'medium');
      final saved = presetFile().load().document.source;
      await withSession(tester, (ui) async {
        await ui.dismiss();
        await authorize(ChatGptAuthorizationIntent.initial);
        await selectPreset();
        final sibling = host.capture('work');
        expectProviderCompleted(
          await sibling.inferenceClient
              .invoke(providerRequest(_model))
              .toList(),
          '/work/responses',
        );
        expect(
          host.registry
              .providersFor(modelProviderCapability)
              .map((p) => p.id.value),
          unorderedEquals([_work, '$openaiRecordType.personal-openai', _siwc]),
        );
        final apiRequests = host.requests.length;
        nextItems = [_call];
        final waiting = await advance(
          'Check before proceeding.',
          RunState.waiting,
        );
        expect(peer.responses, [1]);
        expect(tool.executedSessions, isEmpty);

        final old = pair();
        peer.expiresIn = 1;
        await authorize(ChatGptAuthorizationIntent.reconnect);
        final reconnected = pair();
        final expiresBy = DateTime.now().add(Duration(seconds: peer.expiresIn));
        final afterReconnect = peer.requests;
        expect(
          old.inference.endpointAs<CapabilityEndpoint>,
          throwsA(
            isA<ProviderUnavailable>().having(
              (e) => e.stale,
              'retired',
              isTrue,
            ),
          ),
        );
        await approve();
        // The tool's valid approval is independent of model authorization. The
        // next model turn cannot re-resolve the stable provider ID after retirement.
        expect(owner.stateForRun(waiting), RunState.failed);
        final turns = owner.retainedActivityForRun(waiting)!.models;
        expect(turns, hasLength(2));
        expect(turns.last.failure, isNotNull);
        expect(tool.executedSessions, [session.id.value]);
        expect(peer.requests, afterReconnect);
        expect(host.requests.length, apiRequests);
        await expectSelected();

        // Actual stock clock, bounded by the acknowledged short-lived grant.
        await Future<void>.delayed(expiresBy.difference(DateTime.now()));
        expect(
          (await auth.readStatus(record)).planAccess,
          ChatGptPlanAccess.expiredRenewable,
        );
        // Hold the host's readback of the ready replacement. The token exchange
        // has succeeded, but Chat cannot use those credentials until verified.
        final verification = ProviderReadGate();
        host.storage.verifyManagedState = 'R';
        host.storage.verifyNextWrite = verification;
        final fresh = advance('Use the current sign-in.', RunState.completed);
        try {
          await Future.any([
            verification.entered.future,
            fresh.then<void>((_) => fail('Run settled before renewal.')),
          ]).timeout(_bound);
          expect(peer.refreshed, [2]);
          expect(peer.responses, [1]);
        } finally {
          verification.release();
        }
        expect(await fresh, isNot(waiting));
        reconnected.expectSame(pair());
        expect(peer.responses, [1, 3]);

        final signedOut = await auth.change(
          record,
          ChatGptChangeIntent.signOut,
        );
        expect(signedOut.outcome, ChatGptOutcome.signedOutRevoked);
        expect(signedOut.status?.state, ChatGptAuthState.signedOut);
        expect(signedOut.publication, ChatGptPublication.applied);
        reconnected.expectReplacement(pair());
        final afterSignOut = peer.requests;
        final denied = await advance(
          'Do not substitute another provider.',
          RunState.failed,
        );
        final failure = owner
            .retainedActivityForRun(denied)!
            .models
            .single
            .failure!;
        expect(
          (failure.kind, failure.providerCode, failure.message),
          (
            'authentication',
            'siwc_authenticationRequired',
            'The SIWC session could not authorize this request.',
          ),
        );
        expect(failure.providerDetails, {
          'transportStage': 'authorization',
          'cause': 'authentication',
          'httpAttemptCount': 0,
          'transportRetryCount': 0,
          'outputPublished': false,
        });
        expectProviderRedacted(owner.failureMessage);
        expect(peer.requests, afterSignOut);
        expect(peer.browserCalls, 2);
        expect(host.requests.length, apiRequests);
        sibling.expectSame(host.capture('work'));
        await expectSelected();
        expect(presetFile().load().document.source == saved, isTrue);

        // Sign-out retains the returning registration, so this is reconnect,
        // not another initial registration or automatic sign-in from Chat.
        peer.expiresIn = 3600;
        await authorize(ChatGptAuthorizationIntent.reconnect);
        await advance('Use the same preset again.', RunState.completed);
        expect(peer.responses, [1, 3, 4]);
        expect(
          bodies.map((b) => (b['model'], (b['reasoning'] as Map)['effort'])),
          everyElement((_model, 'medium')),
        );
        expect(tool.executedSessions, [session.id.value]);
        expect(host.requests.length, apiRequests);
        expect(peer.browserCalls, 3);
        expect(peer.badRequests, 0);
        await expectSelected();
        expect(presetFile().load().document.source == saved, isTrue);
      });
    }),
  );
}
