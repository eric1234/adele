@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/model_provider_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/remote_orchestration_host.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart'
    show chatToolNarrationGuidance;
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import '../../test/support/openai_provider_fixture.dart'
    show
        ProviderStorage,
        configureOpenaiApiKeyFixture,
        openaiId,
        openaiRecordType;
import '../../test/support/prepared_durable_chat.dart';

void main() {
  final prepared = PreparedDurableChat(Directory.current.parent);
  setUpAll(prepared.prepare);

  test(
    'installed Chat replays the live OpenAI prefix only with compatible evidence',
    () async {
      const recordId = 'replay-openai';
      const apiKey = 'test-replay-key';
      const replacementKey = 'test-replacement-key';
      const modelId = 'gpt-5.4';
      const prompt = 'Read baseline.txt.';
      const narration = 'Checking the baseline.';
      const answer = 'The baseline is ready.';
      const followUp = 'Which file?';
      const fileAnswer = 'baseline.txt';
      const changedPrompt = 'Was it read?';
      const changedAnswer = 'Yes.';
      const restoredPrompt = 'What was read?';
      const restoredAnswer = 'The baseline.';
      const recentPrompt = 'Read again?';
      const recentAnswer = 'No.';
      const rotatedPrompt = 'How many reads?';
      const bound = Duration(seconds: 15);

      final directory = await Directory.systemTemp.createTemp('adele-replay-');
      addTearDown(() => directory.delete(recursive: true));
      final installations = Directory('${directory.path}/installations');
      for (final id in [chatPluginId, openaiId]) {
        await publishStockPluginInstallation(
          repositoryRoot: prepared.repository,
          installationDirectory: Directory('${installations.path}/$id'),
          pluginId: id,
          displayName: id,
          backend: true,
        );
      }
      await prepared
          .artifact(chatPluginId)
          .copy('${installations.path}/$chatPluginId/backend.aot');
      await compileAotSnapshot(
        dartExecutable: prepared.sdk.dart,
        workingDirectory: prepared.repository,
        entrypoint: 'app/test/core/fixtures/openai_model_browser_loopback.dart',
        artifact: File('${installations.path}/$openaiId/backend.aot'),
        stage: 'durable-chat-openai-replay',
      );

      Map<String, Object?> reasoning(String id) => {
        'type': 'reasoning',
        'id': 'rs_$id',
        'summary': <Object?>[],
        'encrypted_content': 'opaque-$id',
      };
      Map<String, Object?> finalMessage(String id, String text) =>
          _message('assistant', text, id: id, phase: 'final_answer');
      final proposalTurn = [
        reasoning('a'),
        _message('assistant', narration, id: 'msg_read', phase: 'commentary'),
        reasoning('b'),
        {
          'type': 'function_call',
          'id': 'fc_read',
          'call_id': 'call_read',
          'name': 'read_fixture',
          'arguments': '{ "path" : "baseline.txt" }',
          'status': 'completed',
          'namespace': 'fixture',
        },
        reasoning('after_call'),
      ];
      final finalTurn = [reasoning('c'), finalMessage('msg_ready', answer)];
      final followUpTurn = [
        reasoning('d'),
        finalMessage('msg_file', fileAnswer),
      ];
      final restoredTurn = [
        reasoning('e'),
        finalMessage('msg_old', restoredAnswer),
      ];
      final replies = [
        proposalTurn,
        finalTurn,
        followUpTurn,
        [finalMessage('msg_changed', changedAnswer)],
        restoredTurn,
        [finalMessage('msg_recent', recentAnswer)],
        [finalMessage('msg_count', 'One.')],
      ];
      final outbound = <String>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final origin = 'http://127.0.0.1:${server.port}';
      final subscription = server.listen((request) async {
        final response = request.response;
        try {
          expect(request.method, 'POST');
          expect(request.uri.toString(), '/work/responses');
          outbound.add(await utf8.decoder.bind(request).join());
          expect(outbound.length, lessThanOrEqualTo(replies.length));
          final key = outbound.length == replies.length
              ? replacementKey
              : apiKey;
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            'Bearer $key',
          );
          response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          for (final event in [
            {'type': 'response.created'},
            for (final item in replies[outbound.length - 1])
              {'type': 'response.output_item.done', 'item': item},
            {
              'type': 'response.completed',
              'response': {'id': 'resp_${outbound.length}', 'model': modelId},
            },
          ]) {
            response.write('data: ${jsonEncode(event)}\n\n');
          }
        } finally {
          await response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
      });

      var instructions = 'Answer briefly.';
      var contextText = 'Revision A.';
      final captures = <String>[];
      Future<DurableChatRuntime> start(String seed) async {
        late ProviderStorage storage;
        final backends = await prepared.start(
          MonotonicProductIdSource(seed: seed),
          maxModelInvocations: 2,
          startInstalled: (bootstrap) async {
            storage = await configureOpenaiApiKeyFixture(
              bootstrap: bootstrap,
              directory: await Directory('${directory.path}/$seed').create(),
              installations: installations,
              recordId: recordId,
              endpoint: 'https://api.openai.com/v1/responses',
              apiKey: apiKey,
            );
            bootstrap.configureSettingsLoader(
              (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
            );
            // Only the final HTTP destination changes. Both stock backends
            // are discovered installations in the same AOT host.
            await bootstrap.start(
              installationRoot: installations.path,
              dartaotruntimeExecutable: prepared.sdk.aotRuntime,
              hostArtifactPath: prepared.hostArtifact.path,
              startupArguments: {
                openaiId: [origin, origin],
              },
            );
            expect(bootstrap.backends, hasLength(2));
            for (final backend in bootstrap.backends) {
              expect(
                backend.state,
                InstalledBackendState.active,
                reason: '${backend.failure}',
              );
            }
          },
        );
        final source = backends.runtime.extensions.register(
          point: inferenceContextSources,
          id: ExtensionId('test.replay.context'),
          value: InferenceContextSourceContribution(
            failureMode: InferenceContextFailureMode.required,
            snapshot: (context) async {
              captures.add(context.runId.value);
              if (context.runId.value == 'rotated') {
                // Chat has selected the history but inference has not read
                // the key yet. Simulate an external edit at the same reference.
                final reference = storage.values.keys.single;
                storage.values[reference] = storage.values[reference]!
                    .replaceFirst(apiKey, replacementKey);
              }
              return [
                InferenceInstructionMaterial(
                  key: 'revision',
                  text: contextText,
                ),
              ];
            },
          ),
        );
        addTearDown(source.close);
        return backends;
      }

      final repository = await createChatRepository();
      var backends = await start('live');
      final product = await createChatSession(backends.runtime, repository);
      final sessionId = product.session.id;
      final baseline = File.fromUri(
        repository.uri.resolve(
          '${product.environment.providerState!['worktreeRelativePath']}/baseline.txt',
        ),
      );
      await baseline.writeAsString('Original baseline.\n');
      final tool = RecordingReadTool(baseline);
      final policy = CountingToolPolicy(askAt: {1});
      final conversation = <(String, String)>[];
      ChatSessionServiceClient chat() => chatClient(
        backends.runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == chatPluginId,
            )
            .connection!,
      );

      Future<String> send(String id, String text, String expectedAnswer) async {
        final runtime = backends.runtime;
        await chat().appendUserMessage(sessionId.value, text);
        // Fresh Run adapter (even the routing hint is different).
        final model = ModelProviderCapabilityAdapter(
          runtime.registry.resolve(
            modelProviderCapability,
            providerId: ProviderId('$openaiRecordType.$recordId'),
          ),
          selectedModel: modelId,
          reasoningEffort: ModelReasoningEffort.medium,
        );
        final run = await createChatRun(
          runtime,
          sessionId,
          id,
          model,
          toolCatalog: readCatalog(tool),
          policy: policy,
        );
        final before = outbound.length;
        await run.start().timeout(bound);
        if (id == 'first') {
          expect(run.run.state, RunState.waiting);
          expect(tool.runIds, isEmpty);
          await approve(run).timeout(bound);
        }
        expect(run.run.state, RunState.completed, reason: '${run.run.failure}');
        final activity = runtime.lifecycle.runActivity(run.run.id)!;
        expect(activity.tools, hasLength(id == 'first' ? 1 : 0));
        expect(activity.rejectedProposals, isEmpty);
        expect(model.invocationCount, id == 'first' ? 2 : 1);
        expect(outbound.length - before, model.invocationCount);
        expect(policy.calls, 1);
        expect(tool.runIds, ['first']);
        await run.close();
        conversation.addAll([('user', text), ('assistant', expectedAnswer)]);
        expectChatHistory(
          await chat().snapshot(sessionId.value),
          conversation,
          instructions: instructions,
        );
        return outbound.last;
      }

      String body(List<Object?> input) => jsonEncode({
        'model': modelId,
        'instructions':
            '$chatToolNarrationGuidance\n\n$instructions\n\n$contextText',
        'input': input,
        'tools': [
          {
            'type': 'function',
            'name': 'read_fixture',
            'description': 'Read baseline.txt.',
            'parameters': {'type': 'object'},
            'strict': false,
          },
        ],
        'tool_choice': 'auto',
        'parallel_tool_calls': true,
        'reasoning': {'summary': 'auto', 'effort': 'medium'},
        'include': ['reasoning.encrypted_content'],
        'store': false,
        'stream': true,
      });

      await chat().configureSession(sessionId.value, instructions);
      final live = await send('first', prompt, answer);
      final user = _message('user', prompt);
      const result = {
        'type': 'function_call_output',
        'call_id': 'call_read',
        'output': 'baseline.txt:\nOriginal baseline.\n',
      };
      expect(outbound.first, body([user]));
      expect(live, body([user, ...proposalTurn, result]));
      await baseline.writeAsString('Changed after execution.\n');

      // Extend the actual serialized continuation, including all settings
      // and tools, by exactly the final output and the new user entry.
      final next = await send('second', followUp, fileAnswer);
      final continuation = jsonDecode(live) as Map<String, Object?>;
      final nextInput = [
        ...continuation['input']! as List<Object?>,
        ...finalTurn,
        _message('user', followUp),
      ];
      expect(next, jsonEncode({...continuation, 'input': nextInput}));

      // Local eligibility does not imply provider reasoning or cache reuse.
      instructions = 'Answer in one word.';
      contextText = 'Revision B.';
      await chat().configureSession(sessionId.value, instructions);
      expect(
        await send('changed', changedPrompt, changedAnswer),
        body([...nextInput, ...followUpTurn, _message('user', changedPrompt)]),
      );
      await backends.close();

      // The same provider ID, key and model cannot prove live ownership on
      // reopen. Old portable exchanges must not disable newer native ones.
      backends = await start('reopened');
      final lifecycle = backends.runtime.lifecycle;
      await lifecycle.openProject(
        sourceLocation: repository.uri,
        provider: lifecycle.resolveProjectProvider(localDirectoryProviderId),
      );
      final retained = lifecycle.runActivity(RunId('first'))!;
      expect(
        retained.models
            .expand((model) => model.outputs)
            .map((output) => output.item)
            .whereType<ModelNativeOutput>()
            .map((item) => item.providerItemId),
        ['rs_a', 'rs_b', 'rs_after_call', 'rs_c'],
      );
      final history = HistoricalRunEvidence.fromActivity(
        record: backends.runtime.store.runRecord(retained.runId),
        activity: retained,
      );
      expect(jsonEncode(history), isNot(contains('opaque-')));
      expectChatHistory(
        await chat().snapshot(sessionId.value),
        conversation,
        instructions: instructions,
      );
      final portable = [
        user,
        _message('assistant', narration),
        _readCall('call_read'),
        result,
        _message('assistant', answer),
        _message('user', followUp),
        _message('assistant', fileAnswer),
        _message('user', changedPrompt),
        _message('assistant', changedAnswer),
        _message('user', restoredPrompt),
      ];
      expect(
        await send('restored', restoredPrompt, restoredAnswer),
        body(portable),
      );
      expect(
        await send('recent', recentPrompt, recentAnswer),
        body([...portable, ...restoredTurn, _message('user', recentPrompt)]),
      );
      expect(
        await send('rotated', rotatedPrompt, 'One.'),
        body([
          ...portable,
          _message('assistant', restoredAnswer),
          _message('user', recentPrompt),
          _message('assistant', recentAnswer),
          _message('user', rotatedPrompt),
        ]),
      );
      expect(captures, [
        'first',
        'first',
        'second',
        'changed',
        'restored',
        'recent',
        'rotated',
      ]);
    },
  );

  test(
    'configured OpenAI replays oversized durable history after reopen and retries continuation EOF without repeating tools',
    () async {
      const recordId = 'retry-openai';
      const apiKey = 'test-durable-retry-key';
      const modelId = 'fixture-retry-model';
      const path = '/v1/responses';
      const priorPrompt = 'Inspect the baseline manifest.';
      const priorAnswer = 'The baseline manifest is available.';
      const prompt = 'Read baseline.txt once after approval, then answer.';
      const answer = 'The already completed read was not repeated.';
      const bound = Duration(seconds: 15);
      final directory = await Directory.systemTemp.createTemp(
        'adele-chat-retry-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final installations = Directory('${directory.path}/installations');
      final openai = Directory('${installations.path}/openai');
      await publishStockPluginInstallation(
        repositoryRoot: prepared.repository,
        installationDirectory: openai,
        pluginId: openaiId,
        displayName: 'OpenAI',
        backend: true,
      );
      await compileAotSnapshot(
        dartExecutable: prepared.sdk.dart,
        workingDirectory: prepared.repository,
        entrypoint:
            'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
        artifact: File('${openai.path}/backend.aot'),
        stage: 'durable-chat-openai-retry',
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      StreamSubscription<HttpRequest>? subscription;
      addTearDown(() async {
        await server.close(force: true);
        await subscription?.cancel();
      });
      late ProviderStorage storage;
      final source = await createChatRepository();
      final original = await prepared.start(
        MonotonicProductIdSource(seed: 'retry'),
      );
      final initialChat = chatClient(
        (await original.activate(chatPluginId)).connection,
      );
      final product = await createChatSession(original.runtime, source);
      final sessionId = product.session.id;
      final baseline = File.fromUri(
        source.uri.resolve(
          '${product.environment.providerState!['worktreeRelativePath']}/baseline.txt',
        ),
      );
      final priorManifest = largeChatManifest();
      await baseline.writeAsString(priorManifest);
      final tool = RecordingReadTool(baseline);
      await initialChat.configureSession(sessionId.value, prompt);
      await initialChat.appendUserMessage(sessionId.value, priorPrompt);
      final seed = await createChatRun(
        original.runtime,
        sessionId,
        'before-retry',
        _PriorReadModel(priorAnswer),
        toolCatalog: readCatalog(tool),
        policy: CountingToolPolicy(),
      );
      await seed.start().timeout(bound);
      expect(seed.run.state, RunState.completed);
      expect(tool.runIds, [seed.run.id.value]);
      await seed.close();
      await original.close();

      // The new runtime must use the retained result, not the current file.
      await baseline.writeAsString('New baseline after reopen.\n');
      final backends = await prepared.start(
        MonotonicProductIdSource(seed: 'reopened'),
        maxModelInvocations: 2,
        startInstalled: (bootstrap) async {
          storage = await configureOpenaiApiKeyFixture(
            bootstrap: bootstrap,
            directory: directory,
            installations: installations,
            recordId: recordId,
            endpoint: 'http://${server.address.address}:${server.port}$path',
            apiKey: apiKey,
          );
          bootstrap.configureSettingsLoader(
            (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
          );
          await bootstrap.start(
            installationRoot: installations.path,
            dartaotruntimeExecutable: prepared.sdk.aotRuntime,
            hostArtifactPath: prepared.hostArtifact.path,
          );
          final backend = bootstrap.backends.single;
          expect(
            backend.state,
            InstalledBackendState.active,
            reason: '${backend.failure}',
          );
        },
      );
      expect(
        storage.calls,
        isEmpty,
        reason: 'Publishing a provider does not read its key.',
      );
      final reference = storage.values.keys.single;
      final observer = _HistoryReadObservingAdapter();
      final chatBackend = await backends.activate(
        chatPluginId,
        adapters: RemoteExtensionAdapterRegistry([observer]),
      );
      final runtime = backends.runtime;
      await runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: runtime.lifecycle.resolveProjectProvider(
          localDirectoryProviderId,
        ),
      );
      final restored = HistoricalRunEvidence.fromActivity(
        record: runtime.store.runRecord(seed.run.id),
        activity: runtime.lifecycle.runActivity(seed.run.id)!,
      );
      final evidenceBytes = utf8.encode(jsonEncode(restored)).length;
      expect(evidenceBytes, greaterThan(512 * 1024));
      expect(evidenceBytes, lessThan(HistoricalRunEvidenceLimits.maxBytes));
      final historicalTool = restored.activity.tools.single;
      final content = historicalTool.outcome!.modelContent;
      expect(content, 'baseline.txt:\n$priorManifest');
      expect(
        historicalTool.changes
            .singleWhere((change) => change.kind == ToolActivityKind.completed)
            .outcome!
            .modelContent,
        content,
      );
      // Even retaining all the bookkeeping, one copy rather than two would
      // have fit the former whole-response ceiling. Keep the quotes in both.
      expect(
        evidenceBytes - (utf8.encode(jsonEncode(content)).length - 2),
        lessThan(512 * 1024),
      );
      final chat = chatClient(chatBackend.connection);
      expectChatHistory(await chat.snapshot(sessionId.value), [
        ('user', priorPrompt),
        ('assistant', priorAnswer),
      ], instructions: prompt);
      await chat.appendUserMessage(sessionId.value, prompt);

      var captures = 0;
      final contextSource = runtime.extensions.register(
        point: inferenceContextSources,
        id: ExtensionId('test.retry.context'),
        value: InferenceContextSourceContribution(
          failureMode: InferenceContextFailureMode.required,
          snapshot: (context) async {
            expect(context.session.id, sessionId);
            expect(context.runId, RunId('retry-continuation'));
            return [
              InferenceInstructionMaterial(
                key: 'capture',
                text: 'Context capture ${++captures}.',
              ),
            ];
          },
        ),
      );
      addTearDown(contextSource.close);
      final policy = CountingToolPolicy(askAt: {1});
      final outbound = <String>[];
      final failures = <(Object, StackTrace)>[];
      final retryArrived = Completer<void>();
      final releaseRetry = Completer<void>();
      late SessionOrchestrationRun run;
      late List<ExecutionEventRecord> beforeRetry;
      subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, path);
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            'Bearer $apiKey',
          );
          outbound.add(await utf8.decoder.bind(request).join());
          final body = jsonDecode(outbound.last) as Map<String, Object?>;
          expect(body['model'], modelId);
          final input = (body['input']! as List).cast<Map<String, Object?>>();
          expect(utf8.encode(outbound.last).length, lessThan(512 * 1024));
          // Check the entire ordered request, not merely the presence of the
          // outcome. No notice, partial batch, duplicate final or native ID.
          expect(input, hasLength(outbound.length == 1 ? 6 : 8));
          expect(input, [
            _message('user', priorPrompt),
            _message('assistant', _PriorReadModel.narration),
            _readCall('prior-read'),
            {
              'type': 'function_call_output',
              'call_id': 'prior-read',
              'output': 'baseline.txt:\n$priorManifest',
            },
            _message('assistant', priorAnswer),
            _message('user', prompt),
            if (outbound.length > 1) ...[
              _readCall('read-call', itemId: 'read-item'),
              {
                'type': 'function_call_output',
                'call_id': 'read-call',
                'output': 'baseline.txt:\nNew baseline after reopen.\n',
              },
            ],
          ]);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          void event(Map<String, Object?> value) =>
              request.response.write('data: ${jsonEncode(value)}\n\n');
          event({'type': 'response.created'});
          if (outbound.length == 1) {
            expect(body['instructions'], contains('Context capture 1.'));
            expect(tool.runIds, [seed.run.id.value]);
            event({
              'type': 'response.output_item.done',
              'item': _readCall('read-call', itemId: 'read-item'),
            });
          } else {
            expect(outbound.length, lessThanOrEqualTo(3));
            expect(body['instructions'], contains('Context capture 2.'));
            expect(tool.runIds, [seed.run.id.value, run.run.id.value]);
            expect(policy.calls, 1);
            if (outbound.length == 2) {
              // Valid HTTP/SSE, but EOF before semantic output or a terminal.
              // The earlier tool outcome has already crossed the real Chat RPC.
              beforeRetry = run.run.journal.records;
              return;
            }
            expect(outbound[2], outbound[1]);
            retryArrived.complete();
            await releaseRetry.future;
            event({
              'type': 'response.output_item.done',
              'item': {
                'type': 'message',
                'id': 'final-answer',
                'role': 'assistant',
                'status': 'completed',
                'content': [
                  {
                    'type': 'output_text',
                    'text': answer,
                    'annotations': <Object?>[],
                  },
                ],
              },
            });
          }
          event({
            'type': 'response.completed',
            'response': {'id': 'response-${outbound.length}', 'model': modelId},
          });
        } on Object catch (error, stack) {
          failures.add((error, stack));
          if (!retryArrived.isCompleted) retryArrived.complete();
        } finally {
          await request.response.close();
        }
      });
      final model = ModelProviderCapabilityAdapter(
        runtime.registry.resolve(
          modelProviderCapability,
          providerId: ProviderId('$openaiRecordType.$recordId'),
        ),
        selectedModel: modelId,
      );
      run = await createChatRun(
        runtime,
        sessionId,
        'retry-continuation',
        model,
        toolCatalog: readCatalog(tool),
        policy: policy,
      );
      addTearDown(() {
        if (!releaseRetry.isCompleted) releaseRetry.complete();
      });
      await run.start().timeout(bound);
      expect(run.run.state, RunState.waiting);
      expect(tool.runIds, [seed.run.id.value]);
      expect(policy.calls, 1);
      expect(captures, 1);
      expect(storage.readReferences, [reference]);
      expect(outbound, hasLength(1));
      final advancing = approve(run);
      final settled = expectLater(advancing, completes);
      await retryArrived.future.timeout(bound);
      if (failures.isNotEmpty) {
        final (error, stack) = failures.first;
        Error.throwWithStackTrace(error, stack);
      }
      expect(outbound, hasLength(3));
      expect(run.run.state, RunState.running);
      expect(run.run.journal.records, orderedEquals(beforeRetry));
      final continuedInvocation = beforeRetry
          .map((record) => record.event)
          .whereType<ModelInvocationStarted>()
          .last
          .invocationId;
      expect(model.invocationCount, 2);
      expect(storage.readReferences, [reference, reference]);
      expect(captures, 2);
      expect(observer.hosts.single.historyReads, [seed.run.id]);
      expect(runtime.store.runRecord(run.run.id), isNull);
      final waiting = await chat.snapshot(sessionId.value);
      expect(waiting.entries.map((entry) => entry.runId), [
        seed.run.id.value,
        null,
        run.run.id.value,
      ]);
      releaseRetry.complete();
      await settled.timeout(bound);

      expect(run.run.state, RunState.completed);
      expect(run.run.failure, isNull);
      expect(run.run.interruptions, isEmpty);
      expect(model.invocationCount, 2);
      expect(captures, 2);
      expect(observer.hosts.single.historyReads, [seed.run.id]);
      expect(tool.runIds, [seed.run.id.value, run.run.id.value]);
      expect(policy.calls, 1);
      expect(outbound, hasLength(3));
      expect(failures, isEmpty);
      final events = run.run.journal.records.map((record) => record.event);
      expect(events.whereType<RunStarted>(), hasLength(1));
      expect(events.whereType<RunCompleted>(), hasLength(1));
      expect(events.whereType<RunFailed>(), isEmpty);
      expect(events.whereType<ModelInvocationStarted>(), hasLength(2));
      expect(events.whereType<ModelInvocationSettled>(), hasLength(2));
      expect(events.whereType<ModelInvocationFailed>(), isEmpty);
      expect(events.whereType<ToolInvocationPrepared>(), hasLength(1));
      expect(events.whereType<ToolPolicyEvaluated>(), hasLength(1));
      expect(events.whereType<RunInterrupted>(), hasLength(1));
      expect(events.whereType<RunInterruptionResolved>(), hasLength(1));
      expect(events.whereType<ToolExecutionStarted>(), hasLength(1));
      expect(events.whereType<ToolExecutionCompleted>(), hasLength(1));
      expect(events.whereType<ToolInvocationCompleted>(), isEmpty);
      final activity = runtime.lifecycle.runActivity(run.run.id)!;
      expect(activity.models.map((model) => model.id).toSet(), hasLength(2));
      expect(activity.models.last.id, continuedInvocation);
      expect(activity.tools.single.providerCallId, 'read-call');
      expect(
        activity.tools.single.outcome!.disposition,
        ToolOutcomeDisposition.success,
      );
      expect(
        runtime.store.runsForSession(sessionId).map((record) => record.id),
        unorderedEquals([seed.run.id, run.run.id]),
      );
      final completed = await chat.snapshot(sessionId.value);
      expectChatHistory(completed, [
        ('user', priorPrompt),
        ('assistant', priorAnswer),
        ('user', prompt),
        ('assistant', answer),
      ], instructions: prompt);
      expect(
        completed.entries.take(3).map((entry) => (entry.id, entry.runId)),
        waiting.entries.map((entry) => (entry.id, entry.runId)),
      );
    },
  );
}

Map<String, Object?> _message(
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

Map<String, Object?> _readCall(String callId, {String? itemId}) => {
  'type': 'function_call',
  'id': ?itemId,
  'call_id': callId,
  'name': 'read_fixture',
  'arguments': jsonEncode({'path': 'baseline.txt'}),
  'status': 'completed',
};

final class _PriorReadModel implements ModelPort {
  _PriorReadModel(this.answer);
  final String answer;
  static const narration = 'I will read the baseline manifest.';
  var calls = 0;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    expect(++calls, lessThanOrEqualTo(2));
    for (final item in [
      if (calls == 1) ...[
        ModelTextOutput(narration),
        ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'prior-read',
            alias: 'read_fixture',
            arguments: const {'path': 'baseline.txt'},
          ),
          providerItemId: 'prior-native-item',
        ),
      ] else
        ModelTextOutput(answer),
    ]) {
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: item,
      );
    }
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

/// Observe history reads without replacing the real AOT strategy or host work.
final class _HistoryReadObservingAdapter
    implements RemoteExtensionAdapter<OrchestrationStrategyContribution> {
  final hosts = <_HistoryReadObservingHost>[];

  @override
  ExtensionPoint<OrchestrationStrategyContribution> get point =>
      orchestrationStrategyContributions;

  @override
  OrchestrationStrategyContribution createContribution(
    RemoteExtensionContext remote,
  ) {
    final delegate = const RemoteOrchestrationStrategyAdapter()
        .createContribution(remote);
    return OrchestrationStrategyContribution(
      strategyId: delegate.strategyId,
      displayName: delegate.displayName,
      feedbackTarget: delegate.feedbackTarget,
      materialize: (context) {
        final host = _HistoryReadObservingHost(context.host);
        hosts.add(host);
        return delegate.materialize(
          OrchestrationStrategyHostContext(
            session: context.session,
            host: host,
            expectedFeedback: context.expectedFeedback,
          ),
        );
      },
    );
  }
}

final class _HistoryReadObservingHost implements OrchestrationExecutionHost {
  _HistoryReadObservingHost(this.delegate);
  final OrchestrationExecutionHost delegate;
  final historyReads = <RunId>[];

  @override
  RunId get id => delegate.id;
  @override
  SessionId get sessionId => delegate.sessionId;
  @override
  RunState get state => delegate.state;
  @override
  void validateBinding({bool forHistoricalRead = false}) =>
      delegate.validateBinding(forHistoricalRead: forHistoricalRead);
  @override
  void start() => delegate.start();
  @override
  void complete() => delegate.complete();
  @override
  void fail(Object error) => delegate.fail(error);
  @override
  Future<HistoricalRunEvidence> readHistoricalRun(RunId runId) {
    historyReads.add(runId);
    return delegate.readHistoricalRun(runId);
  }

  @override
  Future<void> requireModelInvocationAvailable() =>
      delegate.requireModelInvocationAvailable();
  @override
  Future<StrategyModelTurn> invokeModel(StrategyInferenceMaterial material) =>
      delegate.invokeModel(material);
  @override
  Future<StrategyToolResult> processProposal({
    required StrategyToolSnapshot tools,
    required ProviderToolProposal proposal,
  }) => delegate.processProposal(tools: tools, proposal: proposal);
  @override
  Future<SemanticToolOutcomeInput> resolveApproval(
    ToolApprovalResolution resolution,
  ) => delegate.resolveApproval(resolution);
}
