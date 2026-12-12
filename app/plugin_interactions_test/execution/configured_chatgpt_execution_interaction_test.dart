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
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../../../tools/backend_artifacts.dart';
import '../../test/support/agent_selector_installation.dart'
    show agentConfigurationPluginId;
import '../../test/support/model_preset_fixture.dart'
    show modelConfigurationPluginId, presetRecordType;
import '../../test/support/openai_provider_fixture.dart';
import '../../test/support/project_provider.dart';
import '../../test/support/review_execution_fixture.dart';
import '../../test/support/selection_sessions.dart';
import '../../tool/model_configuration_frontend_compiler.dart';
import '../configuration/configured_chatgpt_browser.dart';

const _model = 'gpt-6.2-sol';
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
  Map<String, Object?>? nextItem;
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
    nextItem = null;
    peer = await ManagedSiwcPeer.start(
      now: DateTime.now,
      catalogModelIds: const [_model, 'fixture-unknown'],
      responseItem: (body) {
        bodies.add(body);
        final item = nextItem;
        nextItem = null;
        return item;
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
  late ChatGptAuthenticationServiceClient auth;
  late ModelPresetSelectionServiceClient presets;
  late AgentSelectionServiceClient agents;
  late ChatSessionServiceClient chat;
  late SessionExecutionController owner;
  late ReviewExecutionFixture tool;
  late ExtensionRegistration tools;

  Future<void> withSession(
    WidgetTester tester,
    Future<void> Function(ProviderSettings) exercise, {
    SessionId? restore,
  }) async {
    final app = NativeAdeleRuntime(
      localStateRoot: () => host.roots.localStateRoot,
    );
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
        value: tool,
      );
      final policy = app.extensions.register(
        point: toolAuthorizationPolicies,
        id: ExtensionId('test.review.ask'),
        value: ToolAuthorizationPolicyContribution(
          evaluate: (_) => ToolAuthorizationDecision.ask,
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

  Future<void> createPreset(String provider, {String? effort}) async {
    await host.settings.createRecord(
      presetRecordType,
      ConfigurationRecordId('review'),
      {
        'name': 'Code review',
        'model': {'provider-id': provider, 'model-id': _model},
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
        nextItem = _call;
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

        Map<String, Object?> message(String role, String text, {String? id}) =>
            {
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
              if (role == 'assistant') 'status': 'completed',
            };
        List<Map<String, Object?>> input() =>
            (bodies.last['input']! as List).cast<Map<String, Object?>>();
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
        nextItem = call;
        final failed = await advance(prompt, RunState.waiting);
        nextItem = message('assistant', partial, id: 'msg-partial');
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
        nextItem = message('assistant', 'Once.', id: 'msg-count');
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
        expect(peer.badRequests, 0);
      });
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
        nextItem = _call;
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
