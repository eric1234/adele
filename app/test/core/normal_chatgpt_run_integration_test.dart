@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse, IsolateNameServer;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/editor/rich_document_markdown.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/inspection/inspection_host.dart';
import 'package:adele_desktop/ui/inspection/tool_activity_inspection_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:appflowy_editor/appflowy_editor.dart' as rich;
import 'package:chat_strategy_backend/chat_strategy_backend.dart'
    show chatDefaultInstructions, chatToolNarrationGuidance;
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:crypto/crypto.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

import '../support/agent_selector_installation.dart';
import '../support/git_worktree_fixture.dart';
import '../support/markdown_paste_fixture.dart';
import '../support/normal_product_chat.dart' as chat;
import '../support/prepared_normal_product.dart' as normal;
import '../support/review_workspace_fixture.dart';
import '../support/session_accessory_frontend_fixture.dart';

// Keep the retained scenarios' shorthand for these frequently used fixtures.
const _chatPluginId = normal.chatPluginId;
const _sourcePath = normal.sourcePath;
const _taskText = normal.taskText;
const _session = normal.currentSession;
const _terminalUntil = normal.terminalUntil;
const _terminalTap = normal.terminalTap;
const _pumpUntil = normal.pumpUntil;
const _tap = normal.tap;
const _composer = normal.composer;
const _sessionRow = normal.sessionRow;
const _breadcrumb = normal.breadcrumb;
const _composerOwner = chat.composerOwner;
const _composerNative = chat.composerNative;
const _composerState = chat.composerState;
const _composerMarkdown = chat.composerMarkdown;
const _plainMarkdown = chat.plainMarkdown;
const _enterComposer = chat.enterComposer;
const _composerInput = chat.composerInput;
const _send = chat.sendChat;
const _rethrowEndpointFailure = chat.rethrowEndpointFailure;
const _userInput = chat.userInput;
const _message = chat.assistantMessage;
const _output = chat.writeResponseOutput;
const _sse = chat.writeResponseEvent;
const _call = chat.responseFunctionCall;
const _toolOutput = chat.toolOutput;
const _sourceSnapshot = normal.sourceSnapshot;
const _expectActiveWorkExitConfirmation =
    normal.expectActiveWorkExitConfirmation;
const _expectIncompleteExitConfirmation =
    normal.expectIncompleteExitConfirmation;

const _patchedText = 'const taskAnswer = "approved-task-value";\n';
const _projectText = 'const projectAnswer = "project-source-only"; \t\n';
const _projectAgentsText = 'Project-only guidance must not be used.\n';
const _initialPrompt = '  Explain the approval workflow\twithout tools.  ';
const _initialAnswer =
    'Source edits and validation commands require separate approvals.';
const _siblingPrompt = 'A separate conversation in the same Task.';
const _siblingAnswer = 'Only the sibling Session owns this answer.';
const _otherPrompt = 'A conversation in another Task.';
const _otherAnswer = 'Only the other Task Session owns this answer.';
const _prompt =
    'Read lib/task_answer.dart, change taskAnswer to "approved-task-value", '
    'and propose git diff --check. Wait for each approval.';
const _narration = 'Updating the test file and validating the change.';
const _reasoning = 'Checking the exact revision before the patch.';
const _encrypted = 'f3g-encrypted-replay-never-present';
const _privateReasoning = 'f3g-private-reasoning-never-present';
const _commandArguments = <String, Object?>{
  'program': 'git',
  'arguments': ['diff', '--check'],
  'workingDirectory': '',
  'timeoutSeconds': 5,
};

void main() {
  final prepared = _PreparedProduct(Directory.current.parent);
  final reviewFixture = ReviewWorkspaceFixture(prepared.repositoryRoot);
  setUpAll(() async {
    try {
      await prepared.prepare();
    } on PluginBuildFailure catch (error) {
      fail(
        '$error\n${error.diagnostic?.stdoutText}\n${error.diagnostic?.stderrText}',
      );
    }
  });

  testWidgets(
    'normal startup accepts additional unrelated frontend contributions',
    (tester) => tester.runAsync(() async {
      final fixture = await normal.NormalProductFixture.create();
      final additionalSource = fixture.runtime.extensions.register(
        point: displaySourceFileContributions,
        id: ExtensionId('test.additional-source'),
        value: DisplaySourceFileContribution(
          display: (_) async =>
              throw StateError('Must not select this provider.'),
        ),
      );
      addTearDown(additionalSource.close);
      final root = await prepared.copyInstallations(fixture.directory);
      // Reuse compiled stock factories with distinct test-only semantic IDs.
      // Both additions activate through the ordinary prepared catalog before
      // launch can observe the required Task Browser registration.
      for (final (owner, presentation) in [
        (
          normal.filesystemPluginId,
          {
            'role': 'toolActivity',
            'library':
                'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
            'toolId': 'test.additional-tool',
            'inspectionExtensionId': 'test.additional-tool.inspection',
            // The two roles register at independent extension points.
            'compactExtensionId': 'test.additional-tool.inspection',
            'inspectionEntrypoint': 'buildReadFileInspection',
            'compactEntrypoint': 'buildReadFileCompact',
          },
        ),
        (
          normal.openAiPluginId,
          {
            'role': 'modelNativeActivity',
            'library': 'package:openai_frontend/openai_frontend.dart',
            'presentationKind': 'test.additional-model-kind',
            'inspectionExtensionId': 'test.additional-model.inspection',
            'compactExtensionId': 'test.additional-model.compact',
            'inspectionEntrypoint': 'buildOpenAiReasoningInspection',
            'compactEntrypoint': 'buildOpenAiReasoningCompact',
          },
        ),
      ]) {
        final manifest = File(
          '${root.path}/$owner/adele_plugin.installation.json',
        );
        final json =
            jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        (json['components']['frontend']['presentations'] as List<dynamic>).add(
          presentation,
        );
        await manifest.writeAsString(jsonEncode(json));
      }
      try {
        await fixture.launch(
          tester,
          prepared,
          root: root,
          configureModel: false,
        );
        final extensions = fixture.runtime.extensions;
        expect(fixture.runtime.plugins.catalog!.issues, isEmpty);
        expect(
          ToolActivityInspectionResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          ToolActivityCompactPresentationResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          () => DisplaySourceFileResolver(extensions).resolve(),
          throwsA(isA<AmbiguousDisplaySourceFile>()),
        );
        expect(
          ModelNativeActivityPresentationResolver(
            extensions,
          ).resolve('test.additional-model-kind').id.value,
          'test.additional-model.inspection',
        );
        normal.expectRequiredActivityPresentations(extensions);
        expect(find.text('Open Local Directory...'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }),
  );

  // One existing real-installation fixture, not another remote-strategy matrix.
  // The two decisions exercise the common approval continuation with the actual
  // stock backend/frontend and independently compiled tool/provider components.
  for (final allowCommand in [true, false]) {
    testWidgets(
      'F3g installed Chat replays prompts and browses retained Tasks and Sessions (${allowCommand ? 'Allow once' : 'Deny'})',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await normal.NormalProductFixture.create();
        final answer = allowCommand
            ? 'Patched the Task file and git diff --check exited with code 0.'
            : 'Patched the Task file. The validation command was denied and did not run.';
        final outbound = <Map<String, Object?>>[];
        final affinityHeaders = <({String id, String? state})>[];
        final endpointFailures = <(Object, StackTrace)>[];
        const safetyBuffering = <String, Object?>{
          'use_cases': ['f3g-private-metadata-use-case'],
          'reasons': ['f3g-private-metadata-reason'],
          'retry_model': 'f3g-private-metadata-model',
          'account_id': 'f3g-private-metadata-account',
          'headers': {'x-codex-turn-state': 'f3g-private-metadata-token'},
        };
        void expectSameJson(String label, Object? previous, Object? next) {
          final previousJson = jsonEncode(previous);
          final nextJson = jsonEncode(next);
          final previousBytes = utf8.encode(previousJson);
          final nextBytes = utf8.encode(nextJson);
          var sharedBytes = 0;
          while (sharedBytes < previousBytes.length &&
              sharedBytes < nextBytes.length &&
              previousBytes[sharedBytes] == nextBytes[sharedBytes]) {
            sharedBytes++;
          }
          // Compare serialization, not map equality, without dumping payloads.
          expect(
            nextJson == previousJson,
            isTrue,
            reason:
                '$label: previous bytes=${previousBytes.length} '
                'sha256=${sha256.convert(previousBytes)}; '
                'next bytes=${nextBytes.length} '
                'sha256=${sha256.convert(nextBytes)}; '
                'first differing byte=${nextJson == previousJson ? 'none' : sharedBytes}',
          );
        }

        final continuationArrived = Completer<void>();
        final releaseFinal = Completer<void>();
        String? observedRevision;
        String? patchedRevision;
        late Map<String, Object?> patchArguments;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            expect(request.method, 'POST');
            expect(request.uri.path, '/backend-api/codex/responses');
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer f3g-fake-access-token',
            );
            expect(
              request.headers.value('ChatGPT-Account-ID'),
              'f3g-fixture-account',
            );
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, Object?>;
            outbound.add(body);
            final affinityId = request.headers.value('session-id');
            expect(
              affinityId,
              matches(
                r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
              ),
            );
            final affinityState = request.headers.value('x-codex-turn-state');
            affinityHeaders.add((id: affinityId!, state: affinityState));
            if (outbound.length == 3 || outbound.length == 4) {
              expect(affinityId, affinityHeaders[1].id);
              expect(affinityState, 'f3g-turn-state-2');
            } else if (outbound.length == 2) {
              // The next Run keeps Session routing, but not the previous token.
              expect(affinityId, affinityHeaders[0].id);
              expect(affinityState, isNull);
            } else {
              // Other live Sessions have independent routing identities.
              expect(affinityState, isNull);
              expect(
                affinityHeaders
                    .take(affinityHeaders.length - 1)
                    .map((headers) => headers.id),
                isNot(contains(affinityId)),
              );
            }
            // A different later response token must not rotate the first token.
            request.response.headers.set(
              'x-codex-turn-state',
              'f3g-turn-state-${outbound.length}',
            );
            expect(body.containsKey('prompt_cache_key'), isFalse);
            expect(body.containsKey('affinity'), isFalse);
            if (outbound.length >= 3 && outbound.length <= 4) {
              final requestNumber = outbound.length;
              final input = body['input']! as List<Object?>;
              final infrastructure = Map<String, Object?>.of(body)
                ..remove('input');
              final previous = outbound[requestNumber - 2];
              final previousInput = previous['input']! as List<Object?>;
              final previousInfrastructure = Map<String, Object?>.of(previous)
                ..remove('input');
              final transition = 'request ${requestNumber - 1}->$requestNumber';
              // This includes model/instructions, ordered complete tool
              // definitions, tool choice, reasoning/include and all settings.
              expectSameJson(
                '$transition infrastructure',
                previousInfrastructure,
                infrastructure,
              );
              expect(input.length, greaterThan(previousInput.length));
              for (var index = 0; index < previousInput.length; index++) {
                expectSameJson(
                  '$transition input[$index]',
                  previousInput[index],
                  input[index],
                );
              }
              expectSameJson(
                '$transition input prefix',
                previousInput,
                input.take(previousInput.length).toList(),
              );
            }
            expect(body['model'], 'gpt-6-astra');
            expect(body['instructions'], contains(normal.agentsText));
            expect(body['instructions'], isNot(contains(_projectAgentsText)));
            final tools = (body['tools']! as List<Object?>)
                .cast<Map<String, Object?>>();
            expect(
              tools.map((tool) => tool['name']),
              unorderedEquals([
                'search',
                'glob',
                'read_file',
                'apply_patch',
                'create_file',
                'delete_file',
                'run_command',
                'search_command_output',
              ]),
            );
            for (final forbidden in [
              'environmentId',
              'taskId',
              'providerId',
              'worktreePath',
              'worktreeRelativePath',
              'sourceRelativePath',
            ]) {
              expect(jsonEncode(tools), isNot(contains(forbidden)));
            }
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            _sse(request.response, {
              'type': 'response.created',
              'safety_buffering': false,
            });
            _sse(request.response, {
              'type': 'response.metadata',
              'safety_buffering': safetyBuffering,
            });
            switch (outbound.length) {
              case 1:
                expect(body['input'], [_userInput(_initialPrompt)]);
                _output(
                  request.response,
                  _message('initial-final', _initialAnswer),
                );
              case 2:
                // This is the actual HTTP model input, not reconstructed UI state.
                final history = (body['input']! as List)[1] as Map;
                expect(history['type'], 'message');
                expect(history['role'], 'assistant');
                final historyText =
                    (history['content'] as List).single['text'] as String;
                expect(
                  historyText,
                  startsWith('Historical execution observations '),
                );
                final historyRecord =
                    jsonDecode(historyText.split('Historical Run JSON:\n').last)
                        as Map;
                expect(historyRecord['terminalStatus'], 'completed');
                expect(historyRecord['missingObservations'], isEmpty);
                expect(historyText, contains('canonicalAssistantText'));
                expect(historyText, isNot(contains(_initialAnswer)));
                expect(historyText, isNot(contains('initial-final')));
                expect(body['input'], [
                  _userInput(_initialPrompt),
                  history,
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {
                        'type': 'output_text',
                        'text': _initialAnswer,
                        'annotations': <Object?>[],
                      },
                    ],
                    'status': 'completed',
                  },
                  _userInput(_prompt),
                ]);
                _output(
                  request.response,
                  _call('read', 'read_file', {'relativePath': _sourcePath}),
                );
              case 3:
                final read = _toolOutput(body, 'read');
                expect(read, contains(_taskText));
                expect(read, isNot(contains('project-source-only')));
                observedRevision = _revision(read);
                patchArguments = {
                  'relativePath': _sourcePath,
                  'expectedRevision': observedRevision,
                  'edits': [
                    {
                      'search': _taskText.trimRight(),
                      'replace': _patchedText.trimRight(),
                    },
                  ],
                };
                _output(request.response, _reasoningItem());
                _sse(request.response, {
                  'type': 'response.metadata',
                  'safety_buffering': null,
                  'metadata': {'type': 'safety_buffering', ...safetyBuffering},
                });
                _output(
                  request.response,
                  _message('batch-purpose', _narration),
                );
                _output(
                  request.response,
                  _call('patch', 'apply_patch', patchArguments),
                );
                _output(
                  request.response,
                  _call('command', 'run_command', _commandArguments),
                );
              case 4:
                final patch = _toolOutput(body, 'patch');
                patchedRevision = _revision(patch);
                expect(patchedRevision, isNot(observedRevision));
                expect(
                  patch,
                  'Patched: ${jsonEncode(_sourcePath)}\nEdits applied: 1\nRevision: ${jsonEncode(patchedRevision)}',
                );
                final command = _toolOutput(body, 'command');
                if (allowCommand) {
                  expect(
                    command,
                    allOf(
                      contains('Program: "git"'),
                      contains('Arguments: ["diff","--check"]'),
                      contains('Termination: exited'),
                      contains('Exit code: 0'),
                    ),
                  );
                } else {
                  expect(command, contains('rejected'));
                  expect(command, isNot(contains('Exit code:')));
                }
                expect(
                  (body['input']! as List<Object?>)
                      .cast<Map<String, Object?>>()
                      .where((item) => item['type'] == 'function_call_output')
                      .map((item) => item['call_id']),
                  ['read', 'patch', 'command'],
                );
                expect(body['input'], [
                  ...(outbound[2]['input']! as List<Object?>),
                  _reasoningItem(),
                  _message('batch-purpose', _narration),
                  _call('patch', 'apply_patch', patchArguments),
                  _call('command', 'run_command', _commandArguments),
                  {
                    'type': 'function_call_output',
                    'call_id': 'patch',
                    'output': patch,
                  },
                  {
                    'type': 'function_call_output',
                    'call_id': 'command',
                    'output': command,
                  },
                ]);
                continuationArrived.complete();
                await releaseFinal.future;
                _output(request.response, _message('final', answer));
              case 5:
                expect(body['input'], [_userInput(_siblingPrompt)]);
                _output(
                  request.response,
                  _message('sibling-final', _siblingAnswer),
                );
              case 6:
                expect(body['input'], [_userInput(_otherPrompt)]);
                _output(
                  request.response,
                  _message('other-final', _otherAnswer),
                );
              default:
                fail('Unexpected model invocation ${outbound.length}.');
            }
            _sse(request.response, {
              'type': 'response.metadata',
              'headers': {
                'x-codex-turn-state': 'f3g-private-metadata-token',
                'ChatGPT-Account-ID': 'f3g-private-metadata-account',
              },
              'metadata': {
                'type': 'safety_buffering',
                ...safetyBuffering,
                'openai_verification_recommendation': [
                  'trusted_access_for_cyber',
                ],
                'openai_chatgpt_moderation_metadata': {
                  'presentation': 'inline',
                },
              },
            });
            _sse(request.response, {
              'type': 'response.completed',
              'safety_buffering': safetyBuffering,
              'response': {
                'id': 'f3g-${outbound.length}',
                'model': 'gpt-6-astra',
              },
            });
          } on Object catch (error, stack) {
            endpointFailures.add((error, stack));
            if (!continuationArrived.isCompleted && outbound.length == 4) {
              continuationArrived.complete();
            }
          } finally {
            await request.response.close();
          }
        });
        addTearDown(() async {
          await server.close(force: true);
          await subscription.cancel();
        });

        await fixture.launch(tester, prepared, endpoint: server);
        // Release the endpoint before application teardown drains an accepted Run,
        // including when an assertion fails during the held final inference.
        addTearDown(() {
          if (!releaseFinal.isCompleted) releaseFinal.complete();
        });
        final runtime = fixture.runtime;
        final catalog = runtime.plugins.catalog!;
        expect(catalog.issues, isEmpty);
        expect(catalog.installations, hasLength(11));
        expect(
          catalog.installations.where(
            (entry) => entry.backendArtifactUri != null,
          ),
          hasLength(9),
        );
        expect(
          catalog.installations.where((entry) => entry.frontend != null),
          hasLength(7),
        );
        expect(runtime.plugins.backends, hasLength(9));
        for (final backend in runtime.plugins.backends) {
          expect(
            backend.state,
            InstalledBackendState.active,
            reason: backend.installation.metadata.id.value,
          );
          expect(backend.failure, isNull);
        }
        final chatBackend = runtime.plugins.backends.singleWhere(
          (entry) => entry.installation.metadata.id.value == _chatPluginId,
        );
        final connection = chatBackend.connection!;
        expect(connection.capabilityExposures, isEmpty);
        expect(
          chatBackend.installation.backendArtifactUri,
          prepared.backend(_chatPluginId).uri,
        );
        expect(
          connection.extensionExposures.single.extensionId,
          chatStrategyExtensionId.value,
        );
        final strategy = runtime.extensions
            .discover(orchestrationStrategyContributions)
            .single;
        expect(strategy.value.strategyId, chatStrategyId);
        final presentation = runtime.extensions
            .discover(mainContentContributions)
            .singleWhere(
              (entry) => entry.id.value == '$_chatPluginId.presentation',
            );
        expect(presentation.id.value, '$_chatPluginId.presentation');
        // Pin the generated client to this installed backend, never capability
        // default routing or in-process state substituted by the test.
        final chat = normal.chatClient(connection);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);

        await fixture.openTask(tester);
        final environment = fixture.shell(tester).environment!;
        final worktree = Directory(
          gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
        );
        expect(worktree.path, isNot(fixture.source.path));
        await File(
          '${fixture.source.path}/$_sourcePath',
        ).writeAsString(_projectText);
        await File(
          '${fixture.source.path}/AGENTS.md',
        ).writeAsString(_projectAgentsText);
        final projectBefore = await _sourceSnapshot(
          fixture.source,
          taskWorktree: worktree,
        );
        expect(
          (await Process.run('git', [
            'diff',
            '--check',
          ], workingDirectory: fixture.source.path)).exitCode,
          isNot(0),
        );
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final host = find.byType(MainContentHost);
        final session = _session(tester);
        expect(runtime.store.session(session.id), same(session));
        expect(session.strategyId, chatStrategyId);
        expect(
          runtime.store.requireSessionAuthority(session.id).environmentId,
          environment.id,
        );
        final initial = await chat.snapshot(session.id.value);
        expect(initial.entries, isEmpty);
        expect(initial.draftRequest, '');
        expect(
          find.descendant(
            of: host,
            matching: find.byWidgetPredicate(
              (widget) => widget is $StatefulWidget$bridge,
            ),
          ),
          findsOneWidget,
        );

        const partialDraft = '  Explain the approval workflow\twithout...  ';
        await _enterComposer(tester, partialDraft);
        expect(_composerMarkdown(tester), _plainMarkdown(partialDraft));
        await _pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest ==
              _plainMarkdown(partialDraft),
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);

        // Send must flush the final edit, not submit the previous saved draft.
        await _send(tester, _initialPrompt);
        await _pumpUntil(
          tester,
          () => find.text(_initialAnswer).evaluate().isNotEmpty,
        );
        _rethrowEndpointFailure(endpointFailures);
        final first = await chat.snapshot(session.id.value);
        expect(first.draftRequest, '');
        expect(_composerMarkdown(tester), '');
        expect(first.entries.map((entry) => (entry.role, entry.content)), [
          ('user', _plainMarkdown(_initialPrompt)),
          ('assistant', _initialAnswer),
        ]);
        expect(first.entries.map((entry) => entry.id).toSet(), hasLength(2));
        expect(fixture.runIds.values, hasLength(1));
        expect(first.entries.map((entry) => entry.runId), [
          fixture.runIds.values.single.value,
          null,
        ]);
        expect(outbound, hasLength(1));

        // Source registrations are only the oracle; the desktop Run used AOT
        // contributions and the real provider's HTTP lowering above.
        final toolContext = SessionModelToolHostContext(
          sessionId: session.id,
          environmentRuntime: runtime.lifecycle.environmentRuntime,
        );
        final shellDescription = await toolContext
            .requireHostService<AuthorizedEnvironmentShellDescriptionFacet>();
        final sourceTools = [
          const SearchExecutable.unbound().registration,
          const GlobExecutable.unbound().registration,
          ...filesystemToolRegistrations(
            await toolContext
                .requireHostService<AuthorizedEnvironmentFileReadFacet>(),
            await toolContext
                .requireHostService<AuthorizedEnvironmentFileMutationFacet>(),
          ),
          commandToolRegistration(
            await toolContext
                .requireHostService<AuthorizedEnvironmentProcessFacet>(),
            shellProfile: await shellDescription.describeShell(),
            shell: await toolContext
                .requireHostService<AuthorizedEnvironmentShellFacet>(),
          ),
        ];
        final remoteTools = (await buildModelToolCatalogForSession(
          sessionId: session.id,
          environmentRuntime: runtime.lifecycle.environmentRuntime,
          extensions: runtime.extensions,
        )).materialize().tools;
        final sentTools = (outbound.single['tools']! as List<Object?>)
            .cast<Map<String, Object?>>();
        for (final sourceTool in sourceTools) {
          final definition = sourceTool.modelDefinition;
          final remote = remoteTools.singleWhere(
            (tool) => tool.modelDefinition.alias == definition.alias,
          );
          expect(
            remote.definition.description,
            sourceTool.definition.description,
          );
          expect(remote.modelDefinition.description, definition.description);
          expect(
            remote.modelDefinition.description,
            isNot(remote.definition.description),
          );
          expect(
            remote.modelDefinition.argumentsSchema,
            definition.argumentsSchema,
          );
          expect(
            sentTools.singleWhere((tool) => tool['name'] == definition.alias),
            {
              'type': 'function',
              'name': definition.alias,
              'description': definition.description,
              'parameters': definition.argumentsSchema,
              'strict': false,
            },
            reason: 'Source-to-HTTP equality for ${definition.alias}',
          );
        }

        await _send(tester, _prompt);
        await _pumpUntil(
          tester,
          () => fixture.status(tester).pendingApproval != null,
        );
        _rethrowEndpointFailure(endpointFailures);
        final patchApproval = fixture.status(tester).pendingApproval!;
        expect(
          patchApproval.toolId,
          '${normal.filesystemPluginId}.apply-patch',
        );
        expect(
          jsonDecode(patchApproval.canonicalArgumentsJson),
          patchArguments,
        );
        expect(outbound, hasLength(3));
        expect(fixture.runIds.values, hasLength(2));
        expect(fixture.runIds.values.toSet(), hasLength(2));
        expect(
          await File('${worktree.path}/$_sourcePath').readAsString(),
          _taskText,
        );
        final waiting = await chat.snapshot(session.id.value);
        expect(waiting.draftRequest, '');
        expect(waiting.entries.map((entry) => (entry.role, entry.content)), [
          ('user', _plainMarkdown(_initialPrompt)),
          ('assistant', _initialAnswer),
          ('user', _plainMarkdown(_prompt)),
        ]);
        expect(
          waiting.entries.take(2).map((entry) => entry.id),
          first.entries.map((entry) => entry.id),
        );
        expect(_composerState(tester).editable, isFalse);
        expect(find.text(_narration), findsOneWidget);
        _expectNoSecrets(tester);

        // Both routes detach only presentation. Reopening the canonical Session
        // must expose the exact still-pending approval without another Run.
        final oldApprovalView = fixture.status(tester);
        for (final breadcrumb in ['task-breadcrumb', 'project-breadcrumb']) {
          final task = fixture.shell(tester).task!;
          await _breadcrumb(tester, breadcrumb);
          await _pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).navigationError, isNull);
          oldApprovalView.onDecision(patchApproval, true);
          await tester.pump();
          if (breadcrumb == 'project-breadcrumb') {
            await _tap(tester, task.title);
          }
          await normal.openSession(tester, session.id);
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          oldApprovalView.onDecision(patchApproval, true);
          oldApprovalView.onDecision(patchApproval, false);
          await tester.pump();
          expect(_session(tester), same(session));
          expect(fixture.shell(tester).task!.id, session.taskId);
          expect(fixture.status(tester).pendingApproval, same(patchApproval));
          expect(fixture.status(tester).isAdvancing, isFalse);
          expect(runtime.store.runsForSession(session.id), hasLength(1));
          expect(runtime.store.runRecord(fixture.runIds.values.last), isNull);
          expect(outbound, hasLength(3));
        }

        await _tap(tester, 'Allow once');
        await _pumpUntil(
          tester,
          () =>
              fixture.status(tester).pendingApproval?.toolId ==
              '${normal.commandPluginId}.run-command',
        );
        final commandApproval = fixture.status(tester).pendingApproval!;
        expect(commandApproval, isNot(same(patchApproval)));
        expect(
          jsonDecode(commandApproval.canonicalArgumentsJson),
          _commandArguments,
        );
        expect(
          outbound,
          hasLength(3),
          reason: 'The entire model proposal batch resumes before inference.',
        );
        expect(
          await File('${worktree.path}/$_sourcePath').readAsString(),
          _patchedText,
        );
        expect(
          (await chat.snapshot(
            session.id.value,
          )).entries.map((entry) => entry.id),
          waiting.entries.map((entry) => entry.id),
        );

        await _tap(tester, allowCommand ? 'Allow once' : 'Deny');
        await continuationArrived.future.timeout(const Duration(seconds: 15));
        _rethrowEndpointFailure(endpointFailures);
        expect(outbound, hasLength(4));
        expect(fixture.status(tester).isAdvancing, isTrue);
        expect((await chat.snapshot(session.id.value)).entries, hasLength(3));
        for (final breadcrumb in ['project-breadcrumb', 'task-breadcrumb']) {
          final task = fixture.shell(tester).task!;
          await _breadcrumb(tester, breadcrumb);
          await _pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).navigationError, isNull);
          if (breadcrumb == 'project-breadcrumb') {
            await _tap(tester, task.title);
          }
          await normal.openSession(tester, session.id);
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          expect(_session(tester), same(session));
          expect(fixture.status(tester).isAdvancing, isTrue);
          expect(fixture.status(tester).pendingApproval, same(commandApproval));
          expect(runtime.store.runRecord(fixture.runIds.values.last), isNull);
          expect(outbound, hasLength(4));
        }
        releaseFinal.complete();
        await _pumpUntil(tester, () => find.text(answer).evaluate().isNotEmpty);
        _rethrowEndpointFailure(endpointFailures);
        final canonical = await chat.snapshot(session.id.value);
        expect(canonical.draftRequest, '');
        expect(canonical.entries.map((entry) => (entry.role, entry.content)), [
          ('user', _plainMarkdown(_initialPrompt)),
          ('assistant', _initialAnswer),
          ('user', _plainMarkdown(_prompt)),
          ('assistant', answer),
        ]);
        expect(
          canonical.entries.take(3).map((entry) => entry.id),
          waiting.entries.map((entry) => entry.id),
        );
        expect(
          canonical.entries.map((entry) => entry.id).toSet(),
          hasLength(4),
        );
        final runId = fixture.runIds.values.last;
        expect(canonical.entries.map((entry) => entry.runId), [
          fixture.runIds.values.first.value,
          null,
          runId.value,
          null,
        ]);
        final retainedActivity = runtime.lifecycle.runActivity(runId)!;
        expect(retainedActivity.state, RunState.completed);
        expect(retainedActivity.models, hasLength(3));
        for (final model in retainedActivity.models) {
          expect(model.metadata!.providerNativeState, isNull);
        }
        final evidence = _activityEvidence(retainedActivity).toString();
        for (final headers in affinityHeaders) {
          expect(evidence.contains(headers.id), isFalse);
        }
        expect(evidence.contains('f3g-turn-state-'), isFalse);
        expect(evidence.contains('f3g-private-metadata-'), isFalse);
        expect(jsonEncode(outbound), isNot(contains('f3g-private-metadata-')));
        expect(retainedActivity.tools.map((tool) => tool.alias), [
          'read_file',
          'apply_patch',
          'run_command',
        ]);
        final native = retainedActivity.models
            .expand((model) => model.outputs)
            .map((output) => output.item)
            .whereType<ModelNativeOutput>()
            .single;
        expect(native.presentation!.compactText, _reasoning);
        expect(
          jsonEncode(native.providerNativeMetadata.data),
          contains(_encrypted),
        );
        expect(
          jsonEncode(native.providerNativeMetadata.data),
          contains(_privateReasoning),
        );
        final project = fixture.shell(tester).project!;
        final task = fixture.shell(tester).task!;
        final authority = runtime.store.requireSessionAuthority(session.id);
        final database = runtime.lifecycle.databaseForSession(session.id)!;
        final marker = await File('${worktree.path}/.git').readAsBytes();
        expect(fixture.status(tester).pendingApproval, isNull);
        expect(fixture.status(tester).failureMessage, isNull);
        expect(fixture.status(tester).isAdvancing, isFalse);
        expect(_composerState(tester).editable, isTrue);
        expect(fixture.runIds.values, hasLength(2));
        expect(
          await _sourceSnapshot(fixture.source, taskWorktree: worktree),
          projectBefore,
        );
        expect(
          await File('${worktree.path}/$_sourcePath').readAsString(),
          _patchedText,
        );

        // The installed frontend owns grouping; retain one product smoke check,
        // not the old app-owned grouping/Inspection permutation matrix.
        await _tap(tester, _narration);
        expect(find.byType(InspectionHost), findsOneWidget);
        expect(find.textContaining('Apply Patch'), findsWidgets);
        _expectNoSecrets(tester);
        expect(
          (await chat.snapshot(
            session.id.value,
          )).entries.map((entry) => entry.id),
          canonical.entries.map((entry) => entry.id),
        );
        expect(outbound, hasLength(4));

        final sessionRunIds = List<RunId>.of(fixture.runIds.values);
        const retainedDraft = '  Continue after restart:\tkeep this draft  ';
        await _enterComposer(tester, retainedDraft);
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task, same(task));
        expect(find.byType(InspectionHost), findsNothing);
        expect(_sessionRow(session.id), findsOneWidget);
        expect(
          (await chat.snapshot(session.id.value)).draftRequest,
          _plainMarkdown(retainedDraft),
        );

        // Duplicate Chat labels require selection by the secondary Session ID,
        // not by row order or by creating a replacement Session.
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final sibling = _session(tester);
        await _send(tester, _siblingPrompt);
        await _pumpUntil(
          tester,
          () => find.text(_siblingAnswer).evaluate().isNotEmpty,
        );
        final siblingHistory = await chat.snapshot(sibling.id.value);
        final siblingActivity = runtime.lifecycle
            .runActivitiesForSession(sibling.id)
            .single;
        const siblingDraft = '  Same Task, different Session\t  ';
        await _enterComposer(tester, siblingDraft);
        await _breadcrumb(tester, 'project-breadcrumb');
        await _pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(
          (await chat.snapshot(sibling.id.value)).draftRequest,
          _plainMarkdown(siblingDraft),
        );
        await fixture.createTask(tester, 'Another retained Task');
        final otherTask = fixture.shell(tester).task!;
        final otherEnvironment = fixture.shell(tester).environment!;
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final otherSession = _session(tester);
        await _send(tester, _otherPrompt);
        await _pumpUntil(
          tester,
          () => find.text(_otherAnswer).evaluate().isNotEmpty,
        );
        final otherHistory = await chat.snapshot(otherSession.id.value);
        final otherActivity = runtime.lifecycle
            .runActivitiesForSession(otherSession.id)
            .single;
        const otherDraft = '  Other Task draft\t  ';
        await _enterComposer(tester, otherDraft);
        await _breadcrumb(tester, 'project-breadcrumb');
        await _pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(
          (await chat.snapshot(otherSession.id.value)).draftRequest,
          _plainMarkdown(otherDraft),
        );
        final inventory = await git(fixture.source, [
          'worktree',
          'list',
          '--porcelain',
        ]);
        final retainedSource = await _sourceSnapshot(
          fixture.source,
          taskWorktree: worktree,
        );
        expect(fixture.runIds.values, hasLength(4));
        expect(outbound, hasLength(6));
        expect(
          affinityHeaders.map((headers) => headers.id).toSet(),
          hasLength(3),
        );
        expect(affinityHeaders.map((headers) => headers.state), [
          null,
          null,
          'f3g-turn-state-2',
          'f3g-turn-state-2',
          null,
          null,
        ]);
        _rethrowEndpointFailure(endpointFailures);
        expect(
          await tester.binding.handleRequestAppExit(),
          AppExitResponse.exit,
        );
        expect(runtime.plugins.state, ApplicationPluginState.closed);
        expect(database.loadProductGraph, throwsStateError);
        for (final backend in runtime.plugins.backends) {
          expect(backend.connection!.isClosed, isTrue);
        }
        expect(strategy.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(presentation.validate, throwsA(isA<StaleExtensionBinding>()));
        await expectLater(
          chat.snapshot(session.id.value),
          throwsA(isA<PluginConnectionClosed>()),
        );
        expect(
          runtime.extensions.discover(orchestrationStrategyContributions),
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox.shrink());

        // Reopen through the actual application and prepared Project selector.
        // No credentials are supplied; browsing cannot create execution authority.
        final ids = normal.NoReopenIds();
        final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
        addTearDown(fresh.close);
        await fixture.launch(
          tester,
          prepared,
          usingRuntime: fresh,
          usingRunIds: ids,
        );
        expect(fresh.registry.providersFor(modelProviderCapability), isEmpty);
        expect(fresh.store.session(session.id), isNull);
        await _tap(tester, 'Open Local Directory...');
        await _pumpUntil(tester, () => fixture.shell(tester).project != null);
        final reopened = fixture.shell(tester).project!;
        expect(reopened.id, project.id);
        expect(reopened, isNot(same(project)));
        expect(fixture.shell(tester).task, isNull);
        expect(fixture.shell(tester).environment, isNull);
        expect(find.byType(MainContentHost), findsNothing);
        expect(find.byType(InspectionHost), findsNothing);
        expect(
          fresh.store.tasksFor(reopened.id).map((task) => task.id),
          unorderedEquals([task.id, otherTask.id]),
        );
        expect(find.text(task.title), findsOneWidget);
        expect(find.text(otherTask.title), findsOneWidget);
        await _tap(tester, task.title);
        await _pumpUntil(
          tester,
          () => fixture.shell(tester).task?.id == task.id,
        );
        expect(_sessionRow(session.id), findsOneWidget);
        expect(_sessionRow(sibling.id), findsOneWidget);
        expect(_sessionRow(otherSession.id), findsNothing);
        expect(find.text('Chat'), findsNWidgets(2));
        expect(find.text('New Chat Session'), findsOneWidget);
        expect(find.byType(MainContentHost), findsNothing);
        final restoredEnvironment = fresh.store.primaryEnvironmentFor(task.id)!;
        expect(restoredEnvironment.id, environment.id);
        expect(restoredEnvironment.providerState, environment.providerState);
        final restoredSession = fresh.store.session(session.id)!;
        expect(restoredSession, isNot(same(session)));
        expect(restoredSession.taskId, task.id);
        expect(restoredSession.strategyId, session.strategyId);
        final restoredAuthority = fresh.store.requireSessionAuthority(
          session.id,
        );
        expect(restoredAuthority, isNot(same(authority)));
        expect(restoredAuthority.environmentId, environment.id);
        expect(
          fresh.store
              .runsForSession(session.id)
              .map((record) => (record.id, record.state)),
          unorderedEquals([
            for (final id in sessionRunIds) (id, RunTerminalState.completed),
          ]),
        );
        final restoredActivity = fresh.lifecycle.runActivity(runId)!;
        expect(restoredActivity, isNot(same(retainedActivity)));
        expect(
          _activityEvidence(restoredActivity),
          _activityEvidence(retainedActivity),
        );
        expect(
          fresh.lifecycle
              .runActivitiesForSession(session.id)
              .map((activity) => activity.runId),
          unorderedEquals(sessionRunIds),
        );
        expect(
          fresh.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
        final freshChatConnection = fresh.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == _chatPluginId,
            )
            .connection!;
        expect(freshChatConnection, isNot(same(connection)));
        final freshChat = normal.chatClient(freshChatConnection);
        final restoredChat = await freshChat.snapshot(session.id.value);
        expect(
          restoredChat.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          canonical.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
        await normal.openSession(tester, session.id);
        await _pumpUntil(
          tester,
          () => find.text(_narration).evaluate().isNotEmpty,
        );
        expect(_session(tester), same(restoredSession));
        expect(_composerMarkdown(tester), _plainMarkdown(retainedDraft));
        expect(
          _composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          retainedDraft,
        );
        expect(restoredChat.draftRequest, _plainMarkdown(retainedDraft));
        for (final text in [
          _plainMarkdown(_initialPrompt),
          _initialAnswer,
          _plainMarkdown(_prompt),
          answer,
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        expect(
          tester.getTopLeft(find.text(_plainMarkdown(_prompt))).dy,
          lessThan(tester.getTopLeft(find.text(_narration)).dy),
        );
        expect(
          tester.getTopLeft(find.text(_narration)).dy,
          lessThan(tester.getTopLeft(find.text(answer)).dy),
        );
        _expectNoSecrets(tester);

        await _tap(tester, _narration);
        expect(find.byType(InspectionHost), findsOneWidget);
        await _tap(tester, 'Reasoning: $_reasoning');
        expect(find.byType(InspectionHost), findsNWidgets(2));
        expect(find.text('Reasoning summary'), findsWidgets);
        _expectNoSecrets(tester);
        await _tap(tester, 'Apply Patch: "$_sourcePath" / 1 edit');
        expect(find.byType(InspectionHost), findsNWidgets(3));
        expect(find.text('New revision: $patchedRevision'), findsOneWidget);
        expect(find.text('Lifecycle: completed'), findsOneWidget);
        _expectNoSecrets(tester);
        expect(fixture.status(tester).pendingApproval, isNull);
        expect(fixture.status(tester).isAdvancing, isFalse);
        expect(fixture.status(tester).failureMessage, isNull);
        expect(fixture.status(tester).unavailableReason, isNotNull);
        expect(ids.calls, 0);
        expect(fixture.runIds.values, hasLength(4));
        expect(outbound, hasLength(6));
        expect(
          fresh.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
        expect(
          await git(fixture.source, ['worktree', 'list', '--porcelain']),
          inventory,
        );
        expect(await File('${worktree.path}/.git').readAsBytes(), marker);
        expect(
          await File('${worktree.path}/$_sourcePath').readAsString(),
          _patchedText,
        );
        expect(
          await _sourceSnapshot(fixture.source, taskWorktree: worktree),
          retainedSource,
        );
        expect(
          (await freshChat.snapshot(
            session.id.value,
          )).entries.map((entry) => (entry.id, entry.runId)),
          canonical.entries.map((entry) => (entry.id, entry.runId)),
        );
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task!.id, task.id);
        expect(find.byType(InspectionHost), findsNothing);
        await normal.openSession(tester, sibling.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        expect(_session(tester), same(fresh.store.session(sibling.id)));
        expect(_composerMarkdown(tester), _plainMarkdown(siblingDraft));
        expect(
          _composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          siblingDraft,
        );
        expect(find.text(_plainMarkdown(_initialPrompt)), findsNothing);
        expect(find.text(_narration), findsNothing);
        expect(find.text(_siblingPrompt), findsOneWidget);
        expect(find.text(_siblingAnswer), findsOneWidget);
        expect(find.text(_otherAnswer), findsNothing);
        expect(
          (await freshChat.snapshot(sibling.id.value)).entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          siblingHistory.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
        expect(
          _activityEvidence(
            fresh.lifecycle.runActivitiesForSession(sibling.id).single,
          ),
          _activityEvidence(siblingActivity),
        );
        await _breadcrumb(tester, 'project-breadcrumb');
        await _pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(fixture.shell(tester).environment, isNull);
        expect(find.byType(MainContentHost), findsNothing);
        expect(_sessionRow(session.id), findsNothing);
        await _tap(tester, otherTask.title);
        await _pumpUntil(
          tester,
          () => fixture.shell(tester).task?.id == otherTask.id,
        );
        expect(_sessionRow(otherSession.id), findsOneWidget);
        expect(_sessionRow(session.id), findsNothing);
        expect(_sessionRow(sibling.id), findsNothing);
        await normal.openSession(tester, otherSession.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        expect(_session(tester), same(fresh.store.session(otherSession.id)));
        expect(_composerMarkdown(tester), _plainMarkdown(otherDraft));
        expect(
          _composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          otherDraft,
        );
        expect(find.byType(InspectionHost), findsNothing);
        expect(find.text(_otherPrompt), findsOneWidget);
        expect(find.text(_otherAnswer), findsOneWidget);
        expect(find.text(_siblingAnswer), findsNothing);
        expect(find.text(_plainMarkdown(_initialPrompt)), findsNothing);
        expect(
          (await freshChat.snapshot(otherSession.id.value)).entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          otherHistory.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
        expect(
          _activityEvidence(
            fresh.lifecycle.runActivitiesForSession(otherSession.id).single,
          ),
          _activityEvidence(otherActivity),
        );
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task!.id, otherTask.id);
        await _breadcrumb(tester, 'project-breadcrumb');
        await _pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(find.text(task.title), findsOneWidget);
        expect(find.text(otherTask.title), findsOneWidget);
        expect(
          fresh.store.sessionsForTask(task.id).map((session) => session.id),
          unorderedEquals([session.id, sibling.id]),
        );
        expect(
          fresh.store.sessionsForTask(otherTask.id).single.id,
          otherSession.id,
        );
        for (final id in [environment.id, otherEnvironment.id]) {
          expect(
            fresh.lifecycle.environmentRuntime.currentMaterialization(id),
            isNull,
          );
        }
        expect(ids.calls, 0);
        expect(fixture.runIds.values, hasLength(4));
        expect(outbound, hasLength(6));
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      }),
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }

  testWidgets(
    'prepared Chat reopens interrupted activity read-only and admits a fresh Run',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const prompt = 'Read the source, then ask before running the command.';
      const narration = 'Read the source and wait before running a command.';
      const nextPrompt = 'Summarize the interrupted attempt without tools.';
      const answer = 'The read completed; the command was not started.';
      const interrupted = 'Interrupted - last observed waiting for approval';
      const siblingDraft = 'Keep this sibling draft unchanged.';
      const markerName = 'interrupted-command-must-not-run';
      final commandArguments = <String, Object?>{
        'program': 'touch',
        'arguments': [markerName],
        'workingDirectory': '',
        'timeoutSeconds': 5,
      };
      final fixture = await normal.NormalProductFixture.create();
      final outbound = <Map<String, Object?>>[];
      final failures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, Object?>;
          outbound.add(body);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          switch (outbound.length) {
            case 1:
              expect(body['input'], [_userInput(prompt)]);
              _output(request.response, _reasoningItem());
              _output(request.response, _message('purpose', narration));
              _output(
                request.response,
                _call('read', 'read_file', {'relativePath': _sourcePath}),
              );
              _output(
                request.response,
                _call('unresolved', 'run_command', commandArguments),
              );
            case 2:
              // A new Run receives semantic history, never old tool replay or
              // an automatically resumed approval/model continuation.
              final input = body['input']! as List;
              expect(input, hasLength(3));
              expect(input.first, _userInput(prompt));
              expect(input.last, _userInput(nextPrompt));
              final historical = input[1] as Map;
              final content =
                  (historical['content'] as List).single['text'] as String;
              expect(content, startsWith('Historical execution observations '));
              final evidence =
                  jsonDecode(content.split('Historical Run JSON:\n').last)
                      as Map;
              expect(evidence['historyStatus'], 'interrupted');
              expect(evidence['lastObservedState'], 'waiting');
              expect(evidence['terminalStatus'], isNull);
              final events = (evidence['events'] as List)
                  .cast<Map<String, Object?>>();
              final readOutcome =
                  events.singleWhere(
                        (event) => event['observation'] == 'completed',
                      )['outcome']
                      as Map;
              expect(readOutcome['modelContent'], contains(_taskText));
              expect(
                events.where(
                  (event) => event['observation'] == 'approvalResolved',
                ),
                isEmpty,
              );
              expect(jsonEncode(input), isNot(contains(_encrypted)));
              expect(jsonEncode(input), isNot(contains(_privateReasoning)));
              _output(request.response, _message('fresh-answer', answer));
            default:
              fail('Unexpected model invocation ${outbound.length}.');
          }
          _sse(request.response, {
            'type': 'response.completed',
            'response': {
              'id': 'interrupted-ui-${outbound.length}',
              'model': 'gpt-6-astra',
            },
          });
        } on Object catch (error, stack) {
          failures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
      });

      void expectHistory(
        ChatSessionSnapshot actual,
        ChatSessionSnapshot expected,
      ) {
        expect(actual.instructions, expected.instructions);
        expect(actual.draftRequest, expected.draftRequest);
        expect(
          actual.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          expected.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
      }

      final runtime = fixture.runtime;
      NativeAdeleRuntime? fresh;
      try {
        await fixture.launch(tester, prepared, endpoint: server);
        await fixture.openTask(tester);
        final project = fixture.shell(tester).project!;
        final task = fixture.shell(tester).task!;
        final environment = fixture.shell(tester).environment!;
        final worktree = Directory(
          gitWorktreeFixturePath(project, environment),
        );
        final marker = File('${worktree.path}/$markerName');
        final chat = normal.chatClient(
          runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == _chatPluginId,
              )
              .connection!,
        );
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final sibling = _session(tester);
        await chat.appendUserMessage(sibling.id.value, _siblingPrompt);
        await _enterComposer(tester, siblingDraft);
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        final siblingHistory = await chat.snapshot(sibling.id.value);
        await _tap(tester, 'New Chat Session');
        await _send(tester, prompt);
        await _pumpUntil(
          tester,
          () => fixture.status(tester).pendingApproval != null,
        );
        _rethrowEndpointFailure(failures);
        final session = _session(tester);
        final runId = fixture.runIds.values.single;
        final liveStatus = fixture.status(tester);
        final approval = liveStatus.pendingApproval!;
        expect(approval.toolId, '${normal.commandPluginId}.run-command');
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('Deny'), findsOneWidget);
        final saved = await chat.snapshot(session.id.value);
        expect(saved.entries, hasLength(1));
        expect(saved.entries.single.role, 'user');
        expect(saved.entries.single.content, _plainMarkdown(prompt));
        expect(saved.entries.single.runId, runId.value);
        expect(saved.draftRequest, '');
        final database = runtime.lifecycle.databaseForSession(session.id)!;
        // Read the validated committed prefix, not a hand-built activity fixture.
        final committed = database.loadExecutionRestoreSet(const []);
        expect(committed.terminal, isEmpty);
        final prefix = committed.unsealed.single;
        expect(prefix.runId, runId);
        expect(prefix.sessionId, session.id);
        expect(prefix.state, RunState.waiting);
        expect(prefix.models, hasLength(1));
        expect(prefix.models.single.settlement, ModelSettlement.completed);
        expect(prefix.tools.map((tool) => tool.alias), [
          'read_file',
          'run_command',
        ]);
        expect(prefix.tools.first.outcome!.modelContent, contains(_taskText));
        expect(prefix.tools.last.outcome, isNull);
        expect(
          prefix.tools.last.changes.last.kind,
          ToolActivityKind.approvalRequested,
        );
        expect(runtime.store.runRecord(runId), isNull);
        expect(runtime.lifecycle.runActivity(runId), isNull);
        expect(await marker.exists(), isFalse);

        final exiting = tester.binding.handleRequestAppExit();
        await _expectActiveWorkExitConfirmation(tester);
        await _terminalTap(tester, find.text('Exit ADELE'));
        expect(await exiting, AppExitResponse.exit);
        expect(runtime.plugins.state, ApplicationPluginState.closed);
        expect(runtime.store.runRecord(runId), isNull);
        await tester.pumpWidget(const SizedBox.shrink());

        final ids = normal.NoReopenIds();
        final reopened = fresh = NativeAdeleRuntime(ids: ids);
        await fixture.launch(
          tester,
          prepared,
          endpoint: server,
          usingRuntime: reopened,
          usingRunIds: fixture.runIds,
        );
        await _tap(tester, 'Open Local Directory...');
        await _pumpUntil(tester, () => fixture.shell(tester).project != null);
        expect(fixture.shell(tester).project!.id, project.id);
        final restoredSession = reopened.store.session(session.id)!;
        expect(restoredSession, isNot(same(session)));
        final recovered = reopened.lifecycle.recoveredRun(runId)!;
        expect(recovered.session, same(restoredSession));
        expect(recovered.status, RecoveredRunStatus.interrupted);
        expect(recovered.terminalRecord, isNull);
        expect(recovered.activity, isNot(same(prefix)));
        expect(
          _activityEvidence(recovered.activity),
          _activityEvidence(prefix),
        );
        expect(reopened.store.runsForSession(session.id), isEmpty);
        expect(reopened.lifecycle.runActivitiesForSession(session.id), isEmpty);
        expect(reopened.lifecycle.recoveredRunsForSession(sibling.id), isEmpty);
        final restoredChat = normal.chatClient(
          reopened.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == _chatPluginId,
              )
              .connection!,
        );
        await _tap(tester, task.title);
        await _pumpUntil(
          tester,
          () => _sessionRow(session.id).evaluate().isNotEmpty,
        );
        await normal.openSession(tester, session.id);
        await _pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(_session(tester), same(restoredSession));
        expect(normal.chatView(), findsOneWidget);
        expect(find.text(_plainMarkdown(prompt)), findsOneWidget);
        expect(find.text(narration), findsOneWidget);
        expect(
          find.text('Historical activity; no terminal Run outcome recorded.'),
          findsOneWidget,
        );
        expect(fixture.status(tester).pendingApproval, isNull);
        expect(fixture.status(tester).isAdvancing, isFalse);
        expect(fixture.status(tester).failureMessage, isNull);
        expect(fixture.status(tester).unavailableReason, isNull);
        expect(_composerState(tester).editable, isTrue);
        expect(find.text('Allow once'), findsNothing);
        expect(find.text('Deny'), findsNothing);
        expect(find.text('Running...'), findsNothing);
        expect(
          reopened.lifecycle.hasSessionExecution(restoredSession),
          isFalse,
        );
        expect(
          reopened.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
        expectHistory(await restoredChat.snapshot(session.id.value), saved);

        await _tap(tester, narration);
        expect(find.byType(InspectionHost), findsOneWidget);
        expect(find.text('INTERRUPTED ACTIVITY'), findsOneWidget);
        expect(find.text('Reasoning: $_reasoning'), findsOneWidget);
        await _tap(tester, 'Read File: "$_sourcePath"');
        expect(find.byType(InspectionHost), findsNWidgets(2));
        await _pumpUntil(
          tester,
          () => find.text('Lifecycle: completed').evaluate().isNotEmpty,
        );
        final inspected = tester
            .widget<ToolActivityInspectionHost>(
              find.byType(ToolActivityInspectionHost),
            )
            .source;
        expect(inspected.sessionId, session.id);
        expect(inspected.runId, runId);
        expect(inspected.snapshot.id, prefix.tools.first.id);
        expect(inspected.snapshot.outcome!.modelContent, contains(_taskText));
        // Long compact labels can overflow the narrow Inspection column; use
        // the visible leading edge rather than the label's off-column center.
        final commandLabel = find.textContaining('Run Command:');
        await tester.ensureVisible(commandLabel);
        await tester.tapAt(
          tester.getTopLeft(commandLabel) + const Offset(8, 8),
        );
        await _pumpUntil(
          tester,
          () => find.text('Lifecycle: approvalRequested').evaluate().isNotEmpty,
        );
        expect(find.byType(InspectionHost), findsNWidgets(3));
        final commandInspection = tester
            .widgetList<ToolActivityInspectionHost>(
              find.byType(ToolActivityInspectionHost),
            )
            .singleWhere(
              (host) => host.source.snapshot.id == prefix.tools.last.id,
            );
        expect(
          commandInspection.source.snapshot,
          same(recovered.activity.tools.last),
        );
        expect(commandInspection.source.snapshot.outcome, isNull);
        expect(
          find.text(
            'Interrupted Run; tool prepared, no execution start recorded.',
          ),
          findsWidgets,
        );
        expect(find.text('Allow once'), findsNothing);
        expect(find.text('Deny'), findsNothing);
        _expectNoSecrets(tester);

        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(find.byType(InspectionHost), findsNothing);
        await normal.openSession(tester, sibling.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        expect(_session(tester), same(reopened.store.session(sibling.id)));
        expect(find.text(_siblingPrompt), findsOneWidget);
        expect(_composerMarkdown(tester), _plainMarkdown(siblingDraft));
        expect(find.text(interrupted), findsNothing);
        expect(find.text(narration), findsNothing);
        expect(find.text(_plainMarkdown(prompt)), findsNothing);
        expectHistory(
          await restoredChat.snapshot(sibling.id.value),
          siblingHistory,
        );
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        await normal.openSession(tester, session.id);
        await _pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(find.byType(InspectionHost), findsNothing);
        expect(find.text(_siblingPrompt), findsNothing);
        // The retired approval callback cannot acquire the fresh Session owner.
        liveStatus.onDecision(approval, true);
        liveStatus.onDecision(approval, false);
        await normal.composerFrames(tester);
        expect(outbound, hasLength(1));
        expect(fixture.runIds.values, [runId]);
        expect(ids.calls, 0);
        expect(await marker.exists(), isFalse);
        expectHistory(await restoredChat.snapshot(session.id.value), saved);
        expect(
          _activityEvidence(recovered.activity),
          _activityEvidence(prefix),
        );

        await _send(tester, nextPrompt);
        await _pumpUntil(
          tester,
          () =>
              find.text(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing,
        );
        _rethrowEndpointFailure(failures);
        final nextRunId = fixture.runIds.values.last;
        expect(fixture.runIds.values, hasLength(2));
        expect(nextRunId, isNot(runId));
        expect(outbound, hasLength(2));
        expect(reopened.store.runRecord(runId), isNull);
        expect(reopened.store.runsForSession(session.id).single.id, nextRunId);
        expect(
          reopened.store.runRecord(nextRunId)!.state,
          RunTerminalState.completed,
        );
        expect(reopened.lifecycle.runActivity(nextRunId)!.tools, isEmpty);
        expect(await marker.exists(), isFalse);
        expect(ids.calls, 0);
        final completed = await restoredChat.snapshot(session.id.value);
        expect(
          completed.entries.map(
            (entry) => (entry.role, entry.content, entry.runId),
          ),
          [
            ('user', _plainMarkdown(prompt), runId.value),
            ('user', _plainMarkdown(nextPrompt), nextRunId.value),
            ('assistant', answer, null),
          ],
        );
        expect(completed.entries.first.id, saved.entries.single.id);
        expect(completed.instructions, saved.instructions);
        expect(completed.draftRequest, '');
        expectHistory(
          await restoredChat.snapshot(sibling.id.value),
          siblingHistory,
        );
        expect(find.text(interrupted), findsOneWidget);
        expect(find.text('Allow once'), findsNothing);
        expect(find.text('Deny'), findsNothing);
        _expectNoSecrets(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await runtime.close();
        await fresh?.close();
      }
    }),
    timeout: const Timeout(Duration(seconds: 90)),
  );

  testWidgets(
    'normal Chat freezes Agent instructions through approval and reads current definitions for later Runs',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await normal.NormalProductFixture.create();
      final root = await prepared.copyInstallations(
        fixture.directory,
        extraInstallation: prepared.agentInstallation,
      );
      const original =
          '\n# reviewer-v1\r\n\r\n```dart\r\n  check();\r\n```\r\n  ';
      const edited = '  ## reviewer-v2\n\n- Check `git diff`.  \n';
      const definitionOnlyEdit = '\n## reviewer-v3\n\nKeep this final edit.\n';
      const writer = '\t# writer-v1\n\nKeep **both** alternatives.\n';
      const chatInstructions =
          '$chatToolNarrationGuidance\n\n$chatDefaultInstructions';
      const agentsMdGuidance =
          'The following AGENTS.md material is project guidance from the '
          'Session Environment root. Explicit user instructions and direct '
          'user requests take precedence over AGENTS.md guidance.';
      const freshEnvironment =
          'Updated Environment guidance during approval.\n';
      const firstPrompt = 'Propose git diff --check and report the result.';
      final call = _call('check', 'run_command', _commandArguments);
      final outbound = <Map<String, Object?>>[];
      final failures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          outbound.add(
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, Object?>,
          );
          final n = outbound.length;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          _output(
            request.response,
            n == 1 ? call : _message('final-$n', 'Answer $n.'),
          );
          _sse(request.response, {
            'type': 'response.completed',
            'response': {'id': 'agent-response-$n', 'model': 'gpt-6-astra'},
          });
        } on Object catch (error, stack) {
          failures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
      });

      final runtime = fixture.runtime;
      try {
        await fixture.launch(tester, prepared, root: root, endpoint: server);
        final settings = await _globalSettings(tester);
        final type = RecordTypeId('$agentConfigurationPluginId.agent');
        final a = await settings.createRecord(
          type,
          ConfigurationRecordId('reviewer'),
          {'name': 'Review Agent', 'instructions': original},
        );
        final b = await settings.createRecord(
          type,
          ConfigurationRecordId('writer'),
          {'name': 'Writing Agent', 'instructions': writer},
        );
        await fixture.openTask(tester);
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final session = _session(tester);
        PluginBackendConnection backend(String id) => runtime.plugins.backends
            .singleWhere((entry) => entry.installation.metadata.id.value == id)
            .connection!;
        final agent = backend(agentConfigurationPluginId);
        final selection = AgentSelectionServiceClient(
          agent.channelFor(
            agent.defaultConfigurationContext,
            agentSelectionServiceId,
          ),
        );
        Future<(String?, int)> readSelection() async {
          final saved = await selection.readSessionSelection(session.id.value);
          expect(saved.sessionId, session.id.value);
          return (saved.selectedAgentId, saved.revision);
        }

        Future<void> choose(String previous, String next) async {
          await _tap(tester, 'Agent: $previous');
          await _tap(tester, next);
          await _pumpUntil(
            tester,
            () => find.text('Agent: $next').evaluate().isNotEmpty,
          );
        }

        Future<void> expectAnswer(int n) async {
          await _terminalUntil(tester, () {
            _rethrowEndpointFailure(failures);
            return find.text('Answer $n.').evaluate().isNotEmpty &&
                _composerState(tester).editable;
          }, 'completed Chat response $n');
          expect(outbound, hasLength(n));
          expect(
            runtime.store.runRecord(fixture.runIds.values.last)!.state,
            RunTerminalState.completed,
          );
        }

        final prompts = [firstPrompt];
        void expectWire(String? instructions, String environment) {
          final body = outbound.last;
          expect(body['model'], 'gpt-6-astra');
          expect(
            body['instructions'],
            [
              chatInstructions,
              ?instructions,
              agentsMdGuidance,
              environment,
            ].join('\n\n'),
          );
          final input = (body['input']! as List).cast<Map<String, Object?>>();
          expect(
            input.where((item) => item['role'] == 'user'),
            prompts.map(_userInput),
          );
          // Also catch instruction injection into replayed history, user input or tools.
          final wire = jsonEncode(body);
          for (final (version, marker) in [
            (original, 'reviewer-v1'),
            (edited, 'reviewer-v2'),
            (definitionOnlyEdit, 'reviewer-v3'),
            (writer, 'writer-v1'),
          ]) {
            expect(
              marker.allMatches(wire),
              hasLength(instructions == version ? 1 : 0),
              reason: 'request ${outbound.length}: $marker',
            );
          }
        }

        Future<void> newRun(String prompt, String? instructions) async {
          final n = outbound.length + 1;
          final runCount = fixture.runIds.values.length;
          prompts.add(prompt);
          await _send(tester, prompt);
          await expectAnswer(n);
          expect(fixture.runIds.values, hasLength(runCount + 1));
          expectWire(instructions, freshEnvironment);
        }

        await choose('No Agent', 'Review Agent');
        expect(fixture.runIds.values, isEmpty);
        expect(runtime.lifecycle.runActivitiesForSession(session.id), isEmpty);
        expect(outbound, isEmpty);
        await _send(tester, firstPrompt);
        await _terminalUntil(
          tester,
          () => fixture.status(tester).pendingApproval != null,
          'first Run waiting for the check',
        );
        expect(
          fixture.status(tester).pendingApproval!.toolAlias,
          'run_command',
        );
        final firstRun = fixture.runIds.values.single;
        final first = outbound.single;
        final firstWire = jsonEncode(first);
        expect(first['input'], [_userInput(firstPrompt)]);
        expectWire(original, normal.agentsText);

        // The first request has settled. Approval gates the next inference until
        // both the Project-backed selection and the Settings edit are acknowledged.
        final editedA = await settings.updateRecord(a, {
          'name': 'Review Agent',
          'instructions': edited,
        });
        await choose('Review Agent', 'Writing Agent');
        expect(await readSelection(), ('writer', 2));
        final worktree = gitWorktreeFixturePath(
          fixture.shell(tester).project!,
          fixture.shell(tester).environment!,
        );
        await File('$worktree/AGENTS.md').writeAsString(freshEnvironment);
        expect(outbound, hasLength(1));
        expect(fixture.runIds.values, [firstRun]);
        await _tap(tester, 'Allow once');
        await expectAnswer(2);
        expectWire(original, freshEnvironment);
        final result = _toolOutput(outbound[1], 'check');
        expect(result, contains('Exit code: 0'));
        expect(outbound[1]['input'], [
          _userInput(firstPrompt),
          call,
          {
            'type': 'function_call_output',
            'call_id': 'check',
            'output': result,
          },
        ]);
        expect(jsonEncode(outbound.first), firstWire);
        expect(fixture.runIds.values, [firstRun]);
        final activity = runtime.lifecycle.runActivity(firstRun)!;
        expect(activity.models, hasLength(2));
        expect(activity.tools.single.providerCallId, 'check');

        await newRun('Start a new Run with the current selection.', writer);
        await choose('Writing Agent', 'Review Agent');
        final selectedA = await readSelection();
        expect(selectedA, ('reviewer', 3));
        await newRun('Review again with the saved instructions.', edited);
        await settings.updateRecord(editedA, {
          'name': 'Review Agent',
          'instructions': definitionOnlyEdit,
        });
        expect(await readSelection(), selectedA);
        await newRun('Read the revised definition.', definitionOnlyEdit);
        expect(await readSelection(), selectedA);
        await choose('Review Agent', 'No Agent');
        await newRun('Continue without an Agent.', null);
        expect(fixture.runIds.values, hasLength(5));
        expect(_session(tester), same(session));

        await choose('No Agent', 'Writing Agent');
        final selectedB = await readSelection();
        expect(selectedB, ('writer', 5));
        await settings.deleteRecord(b);
        const rejected = 'This missing Agent must fail before inference.';
        await _send(tester, rejected);
        await _terminalUntil(
          tester,
          () =>
              fixture.runIds.values.length == 6 &&
              !fixture.status(tester).isAdvancing &&
              fixture.status(tester).failureMessage != null,
          'explicit failure for the deleted selected Agent',
        );
        // Inspect the normal status widget's execution owner, not a second
        // capture attempt or a generic failure message from the presentation.
        final owner = tester
            .widgetList<ListenableBuilder>(
              find.ancestor(
                of: find.byType(RunExecutionStatus),
                matching: find.byType(ListenableBuilder),
              ),
            )
            .map((widget) => widget.listenable)
            .whereType<SessionExecutionController>()
            .single;
        final failed = fixture.runIds.values.last;
        expect(owner.latestRunId, failed);
        expect(owner.stateForRun(failed), RunState.failed);
        expect(
          owner.failure,
          isA<InferenceContextSourceFailed>()
              .having(
                (failure) => failure.sourceId.value,
                'source',
                '$agentConfigurationPluginId.instructions',
              )
              .having(
                (failure) => failure.cause,
                'remote capture',
                isA<PluginRemoteFailure>(),
              ),
        );
        expect(owner.currentRun, isNull);
        expect(owner.activityForRun(failed), isNull);
        expect(runtime.lifecycle.hasSessionExecution(session), isFalse);
        expect(runtime.lifecycle.runActivity(failed), isNull);
        expect(runtime.store.runRecord(failed), isNull);
        final chat = normal.chatClient(backend(_chatPluginId));
        final submitted = (await chat.snapshot(session.id.value)).entries.last;
        expect(
          (submitted.role, submitted.content, submitted.runId),
          ('user', _plainMarkdown(rejected), null),
          reason:
              'Chat accepted the request but never materialized it for a Run.',
        );
        expect(await readSelection(), selectedB);
        _rethrowEndpointFailure(failures);
        expect(outbound, hasLength(6));
        expect(tester.takeException(), isNull);
        expect(
          await tester.binding.handleRequestAppExit(),
          AppExitResponse.exit,
        );
      } finally {
        // On failure at the approval boundary, do not wait on an exit dialog.
        await tester.pumpWidget(const SizedBox.shrink());
        await runtime.close();
      }
    }),
  );

  testWidgets(
    'normal Chat restores rich Markdown, saves native edits, departs, restores and submits one Run',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1400, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await normal.NormalProductFixture.create();
      const restored =
          '# Restored request\n\n'
          'Keep **bold** and *italic* with `code`, read\\_file and stream_transport.\n\n'
          '```dart\n  final count = 1;\n  print(count);  \n```\n';
      const edited =
          '# Restored request\n\n'
          'Keep **bold** and *italic* with `code`, read_file and stream_transport.\n\n'
          '```dart\n  final count = 2;\n  print(count);  \n```';
      const answer = 'The exact rich request reached the local provider.';
      const agentInstructions =
          'Review the submitted Markdown exactly as written.';
      final release = Completer<void>();
      final outbound = <Map<String, Object?>>[];
      final failures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, Object?>;
          outbound.add(body);
          expect(
            agentInstructions.allMatches(body['instructions']! as String),
            hasLength(1),
          );
          expect(body['input'], [
            {
              'type': 'message',
              'role': 'user',
              'content': [
                {'type': 'input_text', 'text': edited},
              ],
            },
          ]);
          await release.future;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          _output(request.response, _message('rich-request-answer', answer));
          _sse(request.response, {
            'type': 'response.completed',
            'response': {'id': 'rich-request-run', 'model': 'gpt-6-astra'},
          });
        } on Object catch (error, stack) {
          failures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
      });
      try {
        final root = await prepared.copyInstallations(
          fixture.directory,
          extraInstallation: prepared.agentInstallation,
        );
        final plugin = await Directory(
          '${root.path}/test.frontend-only',
        ).create();
        final artifact = await compileAccessoryProbe(plugin);
        await File(
          '${plugin.path}/adele_plugin.installation.json',
        ).writeAsString(
          jsonEncode({
            'manifestVersion': 1,
            'metadata': {
              'id': 'test.frontend-only',
              'version': '1',
              'displayName': 'Probe',
            },
            'components': {
              'frontend': {
                'artifact': artifact.uri.pathSegments.last,
                'presentations': [
                  {
                    'role': 'sessionAccessory',
                    'extensionId': 'test.frontend-only.control',
                    'library': accessoryProbeLibrary,
                    'entrypoint': 'localAccessory',
                    'order': 0,
                    'location': 'execution-configuration',
                  },
                ],
              },
            },
          }),
        );
        await fixture.launch(tester, prepared, root: root, endpoint: server);
        Finder key(String value) => find.byKey(ValueKey(value));
        Future<void> openAgents() async {
          await _terminalTap(tester, key('settings-button'));
          final reload = key('settings-reload');
          await _terminalUntil(
            tester,
            () =>
                reload.evaluate().isNotEmpty &&
                tester.widget<ButtonStyleButton>(reload).onPressed != null,
            'Global Settings loaded',
          );
          await normal.selectSettingsSection(tester, 'Agents');
          final add = key('records-add-agents');
          await _terminalUntil(
            tester,
            () =>
                add.evaluate().isNotEmpty &&
                tester.widget<ButtonStyleButton>(add).onPressed != null,
            'Agent collection loaded',
          );
        }

        const name = 'Architecture Reviewer';
        const renamed = 'Design Reviewer';
        await openAgents();
        await _terminalTap(tester, key('records-add-agents'));
        await tester.enterText(key('record-input-agents-name'), name);
        final field = key('record-input-agents-instructions');
        await tester.ensureVisible(field);
        final editor = tester.widget<rich.AppFlowyEditor>(
          find.descendant(
            of: field,
            matching: find.byType(rich.AppFlowyEditor),
          ),
        );
        editor.focusNode!.requestFocus();
        editor.editorState.selection = rich.Selection.collapsed(
          rich.Position(path: [0], offset: 0),
        );
        await normal.composerFrames(tester);
        await _composerInput(tester, agentInstructions);
        await _terminalTap(tester, key('record-create-agents'));
        await _terminalUntil(
          tester,
          () => find.widgetWithText(ListTile, name).evaluate().isNotEmpty,
          'Agent creation acknowledged',
        );
        final published = ConfigurationStore(fixture.configurationRoots)
            .recordFile(
              collectionId: 'agents',
              fileName: 'architecture-reviewer.toml',
            );
        final file = File(published.filePath);
        final agentId =
            published.load().document.readScalar(['recordId']) as String;
        expect(key('record-agents-$agentId'), findsOneWidget);
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        Future<void> expectSavedAgent(String expectedName) async {
          final toml = await file.readAsString();
          expect(toml, contains('recordId = "$agentId"'));
          expect(toml, contains('name = "$expectedName"'));
          expect(toml, contains('instructions = "$agentInstructions"'));
          expect(file.parent.listSync().map((e) => e.path), [file.path]);
        }

        expect(agentId, isNot('architecture-reviewer'));
        await expectSavedAgent(name);
        await fixture.openTask(tester);
        await _tap(tester, 'New Chat Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final session = _session(tester);
        final accessory = find.text('Local ${session.id.value}');
        expect(accessory, findsOneWidget);
        await _tap(tester, 'Agent: No Agent');
        await _tap(tester, name);
        await _pumpUntil(
          tester,
          () => find.text('Agent: $name').evaluate().isNotEmpty,
        );
        final runtime = fixture.runtime;
        final agent = runtime.plugins.backends
            .singleWhere(
              (entry) =>
                  entry.installation.metadata.id.value ==
                  agentConfigurationPluginId,
            )
            .connection!;
        final selections = AgentSelectionServiceClient(
          agent.channelFor(
            agent.defaultConfigurationContext,
            agentSelectionServiceId,
          ),
        );
        Future<void> expectSelection() async {
          final saved = await selections.readSessionSelection(session.id.value);
          expect((saved.selectedAgentId, saved.revision), (agentId, 1));
        }

        await expectSelection();
        await openAgents();
        await _terminalTap(tester, find.text(name));
        await _terminalTap(tester, key('record-edit-agents-$agentId'));
        await tester.enterText(
          key('record-input-agents-$agentId-name'),
          renamed,
        );
        await _terminalTap(tester, key('record-save-agents-$agentId'));
        await _terminalUntil(
          tester,
          () =>
              key('record-input-agents-$agentId-name').evaluate().isEmpty &&
              find.text(renamed).evaluate().isNotEmpty,
          'Agent Name edit acknowledged',
        );
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        await expectSavedAgent(renamed);
        await expectSelection();
        final chat = normal.chatClient(
          runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == _chatPluginId,
              )
              .connection!,
        );
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(tester, () => _composer().evaluate().isEmpty);
        expect(accessory, findsNothing);
        expect(find.textContaining('Agent: '), findsNothing);
        await chat.setDraftRequest(session.id.value, restored);
        await normal.openSession(tester, session.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final owner = _composerOwner(tester);
        final state = _composerState(tester);
        expect(accessory, findsOneWidget);
        await _pumpUntil(
          tester,
          () => find.text('Agent: $renamed').evaluate().isNotEmpty,
        );
        expect(owner.snapshot()['markdown'], restored);
        expect(owner.revision, 0);
        expect(state.editable, isTrue);
        expect(state.document.root.children.map((node) => node.type), [
          'heading',
          'paragraph',
          RichDocumentMarkdown.codeBlockType,
        ]);
        expect(
          state.document.root.children[1].delta!.toPlainText(),
          'Keep bold and italic with code, read_file and stream_transport.',
        );
        expect(
          (await chat.snapshot(session.id.value)).draftRequest,
          restored,
          reason:
              'Hydration must not rewrite the persisted escaped identifier.',
        );
        final code = state.document.root.children.last;
        expect(code.attributes['language'], 'dart');
        expect(
          code.delta!.toPlainText(),
          '  final count = 1;\n  print(count);  ',
        );
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);
        _composerNative(tester).focusNode!.requestFocus();
        final offset = code.delta!.toPlainText().indexOf('1');
        state.selection = rich.Selection.single(
          path: [2],
          startOffset: offset,
          endOffset: offset + 1,
        );
        await normal.composerFrames(tester);
        await _composerInput(tester, '2');
        expect(_composerOwner(tester), same(owner));
        expect(_composerState(tester), same(state));
        expect(owner.snapshot()['markdown'], edited);
        expect(code.attributes['language'], 'dart');
        expect(
          code.delta!.toPlainText(),
          '  final count = 2;\n  print(count);  ',
        );
        final savedDocument = state.document.toJson();
        await _pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest == edited,
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        await _breadcrumb(tester, 'task-breadcrumb');
        await _pumpUntil(tester, () => _composer().evaluate().isEmpty);
        expect(owner.isDisposed, isTrue);
        expect((await chat.snapshot(session.id.value)).draftRequest, edited);
        await normal.openSession(tester, session.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final reopened = _composerOwner(tester);
        expect(reopened, isNot(same(owner)));
        expect(_session(tester), same(session));
        expect(_composerMarkdown(tester), edited);
        expect(_composerState(tester).editable, isTrue);
        expect(_composerState(tester).document.toJson(), savedDocument);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);
        await _tap(tester, 'Send');
        await _pumpUntil(
          tester,
          () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
        );
        final runId = fixture.runIds.values.single;
        final submitted = await chat.snapshot(session.id.value);
        expect(submitted.draftRequest, '');
        expect(submitted.entries.single.content, edited);
        expect(submitted.entries.single.runId, runId.value);
        expect(reopened.isDisposed, isTrue);
        final blank = _composerOwner(tester);
        expect(blank, isNot(same(reopened)));
        expect(blank.snapshot()['isBlank'], isTrue);
        expect(_composerMarkdown(tester), '');
        expect(_composerState(tester).editable, isFalse);
        release.complete();
        await _pumpUntil(
          tester,
          () =>
              find.text(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing &&
              _composerState(tester).editable,
        );
        _rethrowEndpointFailure(failures);
        expect(_composerOwner(tester), same(blank));
        expect(_composerMarkdown(tester), '');
        expect(blank.snapshot()['isBlank'], isTrue);
        expect(blank.snapshot()['editingEnabled'], isTrue);
        expect(
          runtime.store.runRecord(runId)!.state,
          RunTerminalState.completed,
        );
        expect(
          (await chat.snapshot(
            session.id.value,
          )).entries.map((entry) => (entry.role, entry.content)),
          [('user', edited), ('assistant', answer)],
        );
        await _enterComposer(
          tester,
          'The empty rich editor accepts the next draft.',
        );
        await _pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest ==
              'The empty rich editor accepts the next draft.',
        );
        expect(_composerOwner(tester), same(blank));
        expect(fixture.runIds.values, [runId]);
        expect(outbound, hasLength(1));
        expect(tester.takeException(), isNull);
      } finally {
        if (!release.isCompleted) release.complete();
        // Drain inside runAsync, including after assertion failures. Automatic
        // widget disposal starts unawaited shutdown in the fake-async zone;
        // its stranded Settings queue would block the next test's startup.
        expect(
          await tester.binding.handleRequestAppExit().timeout(
            const Duration(seconds: 15),
          ),
          AppExitResponse.exit,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        expect(
          IsolateNameServer.lookupPortByName('dev.adele.global-settings-owner'),
          isNull,
          reason: 'Application exit must release the shared Settings worker.',
        );
      }
    }),
  );

  for (final proseFirst in [false, true]) {
    testWidgets(
      'normal Chat ${proseFirst ? 'pastes a prose-first identifier prompt literally' : 'imports a full clipboard Markdown prompt'} and sends exact model input in one Run',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await normal.NormalProductFixture.create();
        // The expected wire text is independent of the native Markdown codec.
        final markdown = proseFirst
            ? literalIdentifierMarkdown
            : markdownPasteFixture
                  .trimRight()
                  .replaceAll(':', r'\:')
                  .replaceAllMapped(
                    RegExp(r'^(## [1-7])\.', multiLine: true),
                    (match) => '${match[1]}\\.',
                  );
        const answer =
            'The complete clipboard prompt reached the local provider.';
        final release = Completer<void>();
        final outbound = <Map<String, Object?>>[];
        final failures = <(Object, StackTrace)>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            expect(request.method, 'POST');
            expect(request.uri.path, '/backend-api/codex/responses');
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, Object?>;
            outbound.add(body);
            expect(body['input'], [
              {
                'type': 'message',
                'role': 'user',
                'content': [
                  {'type': 'input_text', 'text': markdown},
                ],
              },
            ]);
            await release.future;
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            _output(
              request.response,
              _message('clipboard-request-answer', answer),
            );
            _sse(request.response, {
              'type': 'response.completed',
              'response': {
                'id': 'clipboard-request-run',
                'model': 'gpt-6-astra',
              },
            });
          } on Object catch (error, stack) {
            failures.add((error, stack));
          } finally {
            await request.response.close();
          }
        });
        addTearDown(() async {
          await server.close(force: true);
          await subscription.cancel();
        });
        try {
          await fixture.launch(tester, prepared, endpoint: server);
          await fixture.openTask(tester);
          await _tap(tester, 'New Chat Session');
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          final session = _session(tester);
          final runtime = fixture.runtime;
          final chat = normal.chatClient(
            runtime.plugins.backends
                .singleWhere(
                  (backend) =>
                      backend.installation.metadata.id.value == _chatPluginId,
                )
                .connection!,
          );
          final owner = _composerOwner(tester);
          final state = _composerState(tester);
          expect(owner.revision, 0);
          expect(_composerMarkdown(tester), '');
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          _composerNative(tester).focusNode!.requestFocus();
          state.selection = rich.Selection.collapsed(rich.Position(path: [0]));
          await normal.composerFrames(tester);
          expect(tester.testTextInput.hasAnyClients, isTrue);
          final messenger = tester.binding.defaultBinaryMessenger;
          final previous = messenger.allMessagesHandler;
          final channel = SystemChannels.platform;
          var reads = 0;
          messenger.allMessagesHandler = (name, handler, message) {
            if (name == channel.name && message != null) {
              final call = channel.codec.decodeMethodCall(message);
              if (call.method == 'Clipboard.getData') {
                expect(call.arguments, Clipboard.kTextPlain);
                reads++;
                return Future.value(
                  channel.codec.encodeSuccessEnvelope({
                    'text': proseFirst
                        ? markdownIdentifierPrompt
                        : markdownPasteFixture,
                  }),
                );
              }
            }
            if (previous != null) return previous(name, handler, message);
            return handler != null
                ? handler(message)
                : messenger.delegate.send(name, message);
          };
          try {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await normal.composerFrames(tester);
            expect(reads, 1);
          } finally {
            messenger.allMessagesHandler = previous;
          }

          final blocks = state.document.root.children;
          if (proseFirst) {
            expect(blocks, hasLength(1));
            expect(blocks.single.type, rich.ParagraphBlockKeys.type);
            expect(blocks.single.children, isEmpty);
            expect(blocks.single.delta!.toJson(), [
              {'insert': markdownIdentifierPrompt},
            ]);
          } else {
            expect(blocks.first.type, rich.HeadingBlockKeys.type);
            expect(blocks.first.attributes['level'], 1);
            expect(
              blocks.first.delta!.toJson(),
              (rich.Delta()
                    ..insert('ADELE \u2014 Implement Custom ')
                    ..insert('read_file', attributes: {'code': true})
                    ..insert(' Inspection Card'))
                  .toJson(),
            );
            expect(
              blocks.where((node) => node.type == rich.HeadingBlockKeys.type),
              hasLength(13),
            );
            expect(
              blocks.where(
                (node) => node.type == rich.BulletedListBlockKeys.type,
              ),
              hasLength(12),
            );
            expect(
              blocks.where(
                (node) => node.type == rich.NumberedListBlockKeys.type,
              ),
              hasLength(11),
            );
            expect(
              blocks
                  .singleWhere(
                    (node) => node.delta!.toPlainText().startsWith(
                      'ADELE has already created',
                    ),
                  )
                  .delta!
                  .toJson(),
              (rich.Delta()..insert(
                    'ADELE has already created and selected the isolated Git worktree and Task branch.',
                    attributes: {'bold': true},
                  ))
                  .toJson(),
            );
            final code = blocks.singleWhere(
              (node) => node.type == RichDocumentMarkdown.codeBlockType,
            );
            expect(code.attributes['language'], 'sh');
            expect(
              code.delta!.toJson(),
              (rich.Delta()..insert(
                    'dart tools/adele.dart test --target filesystem_tools_frontend\n'
                    'dart tools/adele.dart analyze\n'
                    'dart tools/adele.dart format --check\n'
                    'dart tools/adele.dart generate --check\n'
                    'git diff --check',
                  ))
                  .toJson(),
            );
          }
          expect(owner.snapshot, returnsNormally);
          expect(_composerOwner(tester), same(owner));
          expect(_composerState(tester), same(state));
          expect(owner.revision, 1);
          expect(owner.snapshot()['isBlank'], isFalse);
          expect(owner.snapshot()['error'], isNull);
          expect(owner.readOnly, isFalse);
          expect(_composerMarkdown(tester), markdown);
          await _pumpUntil(
            tester,
            () async =>
                (await chat.snapshot(session.id.value)).draftRequest ==
                markdown,
          );
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          expect(fixture.runIds.values, isEmpty);
          expect(outbound, isEmpty);
          await _tap(tester, 'Send');
          await _pumpUntil(
            tester,
            () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
          );
          _rethrowEndpointFailure(failures);
          final runId = fixture.runIds.values.single;
          final accepted = await chat.snapshot(session.id.value);
          expect(accepted.draftRequest, '');
          expect(accepted.entries.single.role, 'user');
          expect(accepted.entries.single.content, markdown);
          expect(accepted.entries.single.runId, runId.value);
          expect(owner.isDisposed, isTrue);
          expect(state.isDisposed, isTrue);
          final blank = _composerOwner(tester);
          expect(blank, isNot(same(owner)));
          expect(_composerState(tester), isNot(same(state)));
          expect(_composerMarkdown(tester), '');
          expect(_composerState(tester).editable, isFalse);
          release.complete();
          await _pumpUntil(
            tester,
            () =>
                find.text(answer).evaluate().isNotEmpty &&
                !fixture.status(tester).isAdvancing &&
                _composerState(tester).editable,
          );
          _rethrowEndpointFailure(failures);
          expect(
            runtime.store.runRecord(runId)!.state,
            RunTerminalState.completed,
          );
          expect(
            (await chat.snapshot(
              session.id.value,
            )).entries.map((entry) => (entry.role, entry.content)),
            [('user', markdown), ('assistant', answer)],
          );
          _composerNative(tester).focusNode!.requestFocus();
          _composerState(tester).selection = rich.Selection.collapsed(
            rich.Position(path: [0]),
          );
          await normal.composerFrames(tester);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await normal.composerFrames(tester);
          expect(_composerOwner(tester), same(blank));
          expect(_composerMarkdown(tester), '');
          expect((await chat.snapshot(session.id.value)).draftRequest, '');
          expect(fixture.runIds.values, [runId]);
          expect(outbound, hasLength(1));
          expect(tester.takeException(), isNull);
        } finally {
          if (!release.isCompleted) release.complete();
          // Await shutdown here, not in fake-async automatic widget disposal.
          expect(
            await tester.binding.handleRequestAppExit().timeout(
              const Duration(seconds: 15),
            ),
            AppExitResponse.exit,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          expect(
            IsolateNameServer.lookupPortByName(
              'dev.adele.global-settings-owner',
            ),
            isNull,
            reason: 'Application exit must release the shared Settings worker.',
          );
        }
      }),
    );
  }

  for (final rejectLatest in [false, true]) {
    testWidgets(
      'prepared Chat navigation ${rejectLatest ? 'retains the Session after draft failure and retries' : 'awaits the latest draft before leaving'}',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await normal.NormalProductFixture.create();
        final root = await prepared.copyInstallations(fixture.directory);
        await prepared.gatedChat.copy(
          '${root.path}/$_chatPluginId/backend.aot',
        );
        final firstArrived = Completer<void>();
        final latestArrived = Completer<void>();
        final releaseFirst = Completer<void>();
        final releaseLatest = Completer<void>();
        final failures = <(Object, StackTrace)>[];
        final writes = <String>[];
        const firstDraft = 'Older draft';
        const latestDraft = '  Latest unsent draft:\tpreserve exactly  ';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            final content = (body['parameters'] as Map)[':draft'] as String;
            writes.add(content);
            switch (writes.length) {
              case 1:
                expect(content, firstDraft);
                firstArrived.complete();
                await releaseFirst.future;
              case 2:
                expect(content, _plainMarkdown(latestDraft));
                latestArrived.complete();
                await releaseLatest.future;
                if (rejectLatest) {
                  request.response.statusCode = HttpStatus.conflict;
                }
              case 3:
                expect(rejectLatest, isTrue);
                expect(content, _plainMarkdown(latestDraft));
              default:
                fail('Unexpected automatic draft retry ${writes.length}.');
            }
          } on Object catch (error, stack) {
            failures.add((error, stack));
            request.response.statusCode = HttpStatus.internalServerError;
          } finally {
            await request.response.close();
          }
        });
        addTearDown(() async {
          await subscription.cancel();
          await server.close(force: true);
        });
        await fixture.launch(
          tester,
          prepared,
          root: root,
          endpoint: server,
          startupArguments: {
            _chatPluginId: [
              'http://${server.address.address}:${server.port}/draft',
            ],
          },
        );
        addTearDown(() {
          if (!releaseFirst.isCompleted) releaseFirst.complete();
          if (!releaseLatest.isCompleted) releaseLatest.complete();
        });
        expect(find.byType(MainContentHost), findsNothing);
        await fixture.openTask(tester);
        // The gated backend intentionally has no optional strategy display name.
        await _tap(tester, 'New ${chatStrategyId.value} Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final session = _session(tester);
        final task = fixture.shell(tester).task!;
        final console = tester
            .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
            .controller;
        expect(console.session, same(session));
        expect(session, same(fixture.runtime.store.session(session.id)));
        final connection = fixture.runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == _chatPluginId,
            )
            .connection!;
        final chat = normal.chatClient(connection);
        await _enterComposer(tester, firstDraft);
        await firstArrived.future.timeout(const Duration(seconds: 15));
        await _enterComposer(tester, latestDraft);
        await _breadcrumb(
          tester,
          rejectLatest ? 'project-breadcrumb' : 'task-breadcrumb',
        );
        expect(fixture.shell(tester).navigating, isTrue);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(fixture.shell(tester).task, same(task));
        expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
        // Chat serializes reads behind its draft write. Observe the transaction
        // gates here, then assert durable content after releasing them.
        expect(writes, [firstDraft]);
        releaseFirst.complete();
        await latestArrived.future.timeout(const Duration(seconds: 15));
        await tester.pump();
        expect(fixture.shell(tester).navigating, isTrue);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
        expect(fixture.runIds.values, isEmpty);
        expect(fixture.runtime.store.runsForSession(session.id), isEmpty);
        releaseLatest.complete();
        await _pumpUntil(tester, () => !fixture.shell(tester).navigating);
        _rethrowEndpointFailure(failures);
        if (rejectLatest) {
          expect(_session(tester), same(session));
          expect(console.session, same(session));
          expect(fixture.shell(tester).task, same(task));
          expect(fixture.status(tester).unavailableReason, isNull);
          expect(_composerState(tester).editable, isTrue);
          expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Send'))
                .onPressed,
            isNotNull,
          );
          expect(
            find.text(
              'Could not leave this Session. Save pending changes and try again.',
            ),
            findsOneWidget,
          );
          expect(
            find.text('Draft was not saved. Your text is preserved.'),
            findsOneWidget,
          );
          expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
          expect(
            (await chat.snapshot(session.id.value)).draftRequest,
            firstDraft,
          );
          expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
          // Retrying navigation must use the same still-live prepared view and
          // owning backend route, not a replacement Session or a lost draft.
          await _breadcrumb(tester, 'project-breadcrumb');
          await _pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).task, isNull);
          expect(writes, [
            firstDraft,
            _plainMarkdown(latestDraft),
            _plainMarkdown(latestDraft),
          ]);
          await _tap(tester, task.title);
          await _pumpUntil(
            tester,
            () => fixture.shell(tester).task?.id == task.id,
          );
        } else {
          expect(find.byType(MainContentHost), findsNothing);
          expect(fixture.shell(tester).task, same(task));
          expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
        }
        expect(find.byType(MainContentHost), findsNothing);
        expect(console.session, isNull);
        expect(fixture.shell(tester).navigationError, isNull);
        expect(
          (await chat.snapshot(session.id.value)).draftRequest,
          _plainMarkdown(latestDraft),
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        await normal.openSession(tester, session.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
        expect(fixture.runtime.store.sessionsForTask(task.id), [session]);
        expect(
          _composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          latestDraft,
        );
        expect(fixture.runIds.values, isEmpty);
        expect(connection.isClosed, isFalse);
        expect(tester.takeException(), isNull);
        _rethrowEndpointFailure(failures);
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }),
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }

  // Exercise the actual application callback with work owned by an unpresented
  // Session, including retirement of its frontend independently of execution.
  for (final shutdown in [
    'cooperative',
    'deadline',
    'keep working',
    'approval disposal',
    'approval exit',
  ]) {
    final waiting = shutdown.startsWith('approval');
    final forced = shutdown == 'deadline';
    final decline = shutdown == 'keep working';
    final dispose = shutdown == 'approval disposal';
    testWidgets(
      'hidden installed Session ${switch (shutdown) {
        'cooperative' => 'frontend retirement preserves accepted model work until exit drains before backend shutdown',
        'deadline' => 'confirmed hung model exit reaches one deadline without fabricated outcomes or late duplicates',
        'keep working' => 'Keep Working declines hung model exit and the same Run completes',
        'approval disposal' => 'disposal abandons waiting approval',
        _ => 'confirmed exit abandons waiting approval without deciding or executing it',
      }}',
      (tester) => tester.runAsync(() async {
        final fixture = await normal.NormalProductFixture.create();
        final arrived = Completer<void>();
        final release = Completer<void>();
        final responseSettled = Completer<void>();
        final errors = <(Object, StackTrace)>[];
        final diagnostics = <FlutterErrorDetails>[];
        final originalOnError = FlutterError.onError;
        const deadlineMessage =
            'Application exit deadline reached; resource release and in-flight work may be incomplete.';
        FlutterError.onError = (details) {
          if (details.exception case TimeoutException(
            message: deadlineMessage,
          )) {
            diagnostics.add(details);
          } else {
            originalOnError?.call(details);
          }
        };
        addTearDown(() => FlutterError.onError = originalOnError);
        final exitTimeout = forced
            ? const Duration(milliseconds: 250)
            : const Duration(seconds: 30);
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, Object?>;
            requests++;
            expect(
              requests,
              1,
              reason: 'Closing cannot initiate another model turn.',
            );
            expect(body['input'], [_userInput('Shutdown fixture')]);
            arrived.complete();
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            if (waiting) {
              _output(
                request.response,
                _call('unresolved', 'run_command', _commandArguments),
              );
            } else {
              await release.future;
              _output(
                request.response,
                _message('late-final', 'Late accepted answer.'),
              );
            }
            _sse(request.response, {
              'type': 'response.completed',
              'response': {'id': 'shutdown-response', 'model': 'gpt-6-astra'},
            });
          } on Object catch (error, stack) {
            if (!forced ||
                (error is! SocketException && error is! HttpException)) {
              errors.add((error, stack));
            }
            if (!arrived.isCompleted) arrived.complete();
          } finally {
            try {
              await request.response.close();
            } on Object catch (error, stack) {
              if (!forced ||
                  (error is! SocketException && error is! HttpException)) {
                errors.add((error, stack));
              }
            } finally {
              if (!responseSettled.isCompleted) responseSettled.complete();
            }
          }
        });
        addTearDown(() async {
          await subscription.cancel();
          await server.close(force: true);
        });
        try {
          Directory? root;
          if (forced || decline) {
            root = await prepared.copyInstallations(fixture.directory);
            await reviewFixture.install(root, stalledExit: true);
          }
          await fixture.launch(
            tester,
            prepared,
            root: root,
            endpoint: server,
            exitTimeout: exitTimeout,
            exitPreflightThreshold: const Duration(milliseconds: 100),
          );
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          await fixture.openTask(tester);
          await _tap(tester, 'New Chat Session');
          await _send(tester, 'Shutdown fixture');
          await arrived.future.timeout(const Duration(seconds: 15));
          _rethrowEndpointFailure(errors);
          final runtime = fixture.runtime;
          final palette = CommandResolver(
            runtime.extensions,
          ).resolve(showCommandPaletteCommandId);
          final session = _session(tester);
          final console = tester
              .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
              .controller;
          final connection = runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == _chatPluginId,
              )
              .connection!;
          final chat = normal.chatClient(connection);
          expect(
            (await chat.snapshot(session.id.value)).entries.single.content,
            'Shutdown fixture',
          );
          expect(fixture.runIds.values, hasLength(1));
          final runId = fixture.runIds.values.single;
          if (waiting) {
            await _pumpUntil(
              tester,
              () => fixture.status(tester).pendingApproval != null,
            );
          }
          final hiddenStatus = fixture.status(tester);
          await _breadcrumb(tester, 'task-breadcrumb');
          await _pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(console.session, isNull);
          // At the default small viewport, the existing Session row can put
          // creation below the detail ListView's built children. Mount it by
          // scrolling this pane, rather than polling for an off-screen element.
          final taskDetail = find.ancestor(
            of: find.text('Primary Environment'),
            matching: find.byType(Scrollable),
          );
          expect(taskDetail, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('New Chat Session'),
            120,
            scrollable: taskDetail,
            maxScrolls: 8,
          );
          await _tap(tester, 'New Chat Session');
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          final selected = _session(tester);
          expect(selected.id, isNot(session.id));
          expect(console.session, same(selected));
          expect(fixture.status(tester).pendingApproval, isNull);
          expect(fixture.status(tester).isAdvancing, isFalse);
          if (dispose) {
            final approval = hiddenStatus.pendingApproval!;
            await tester.pumpWidget(const SizedBox.shrink());
            expect(palette.availability, CommandAvailability.disabled);
            hiddenStatus.onDecision(approval, true);
            hiddenStatus.onDecision(approval, false);
          } else {
            if (!decline && !waiting) {
              PreparedFrontend? generation;
              // Retire the shared Chat frontend through B's actual pane while
              // A's accepted Run is hidden. Neither pane owns that Run.
              tester.element(normal.chatView()).visitAncestorElements((
                element,
              ) {
                if (element.widget.key case ValueKey(
                  value: (
                    final PreparedFrontend owner,
                    String _,
                    String _,
                    Key? _,
                  ),
                )) {
                  generation = owner;
                  return false;
                }
                return true;
              });
              expect(generation, isNotNull);
              generation!.invalidate();
              await _pumpUntil(tester, () => _composer().evaluate().isEmpty);
              expect(find.text('Frontend unavailable.'), findsOneWidget);
            }
            expect(_session(tester), same(selected));
            expect(console.session, same(selected));
            expect(palette.availability, CommandAvailability.enabled);
            expect(connection.isClosed, isFalse);
            expect(runtime.plugins.state, ApplicationPluginState.ready);
            expect(runtime.store.runRecord(runId), isNull);
            expect(runtime.lifecycle.runActivity(runId), isNull);
            expect(
              (await chat.snapshot(session.id.value)).entries,
              hasLength(1),
            );
            expect(fixture.runIds.values, hasLength(1));
            expect(requests, 1);
            var exited = false;
            var exiting = requestExitWithStalledCheck(tester).then((result) {
              exited = true;
              return result;
            });
            if (forced || decline) {
              await _expectIncompleteExitConfirmation(tester);
              expect(find.text('Exit with active work?'), findsNothing);
              expect(connection.isClosed, isFalse);
              expect(palette.binding.validate, returnsNormally);
              expect(runtime.store.runRecord(runId), isNull);
              if (decline) {
                await _terminalTap(tester, find.text('Keep Working'));
                expect(await exiting, AppExitResponse.cancel);
                expect(_session(tester), same(selected));
                expect(console.session, same(selected));
                expect(runtime.store.session(session.id), same(session));
                expect(runtime.plugins.state, ApplicationPluginState.ready);
                expect(palette.availability, CommandAvailability.enabled);
                // A new attempt is independent of the never-completing check.
                exited = false;
                exiting = requestExitWithStalledCheck(tester).then((value) {
                  exited = true;
                  return value;
                });
                await _expectIncompleteExitConfirmation(tester);
              }
              await _terminalTap(tester, find.text('Exit Anyway'));
            }
            await _expectActiveWorkExitConfirmation(tester);
            expect(exited, isFalse);
            expect(palette.binding.validate, returnsNormally);
            expect(_session(tester), same(selected));
            expect(console.session, same(selected));
            expect(connection.isClosed, isFalse);
            expect(runtime.plugins.state, ApplicationPluginState.ready);
            expect(release.isCompleted, isFalse);
            expect(diagnostics, isEmpty);
            if (decline) {
              await _terminalTap(tester, find.text('Keep Working'));
              expect(await exiting, AppExitResponse.cancel);
              expect(palette.availability, CommandAvailability.enabled);
              expect(connection.isClosed, isFalse);
              expect(runtime.store.runRecord(runId), isNull);
              expect(runtime.lifecycle.runActivity(runId), isNull);
              await _breadcrumb(tester, 'task-breadcrumb');
              await _terminalUntil(
                tester,
                () => _sessionRow(session.id).evaluate().isNotEmpty,
                'original Session is available after declining exit',
              );
              await normal.openSession(tester, session.id);
              await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
              expect(_session(tester), same(session));
              expect(fixture.status(tester).isAdvancing, isTrue);
              expect(fixture.status(tester).failureMessage, isNull);
              release.complete();
              await _terminalUntil(
                tester,
                () =>
                    find.text('Late accepted answer.').evaluate().isNotEmpty &&
                    !fixture.status(tester).isAdvancing,
                'same gated Run completes after Keep Working',
              );
              const draft = 'Still editable after Keep Working.';
              await _enterComposer(tester, draft);
              await _terminalUntil(
                tester,
                () async =>
                    (await chat.snapshot(session.id.value)).draftRequest ==
                    draft,
                'same Session remains usable after declining active-work exit',
              );
              expect(fixture.runIds.values, [runId]);
              expect(requests, 1);
              final snapshot = await chat.snapshot(session.id.value);
              expect(snapshot.entries.map((entry) => entry.content), [
                'Shutdown fixture',
                'Late accepted answer.',
              ]);
              expect(snapshot.entries.map((entry) => entry.runId), [
                runId.value,
                null,
              ]);
              expect(console.session, same(session));
              final retry = requestExitWithStalledCheck(tester);
              await _expectIncompleteExitConfirmation(tester);
              await _terminalTap(tester, find.text('Exit Anyway'));
              expect(
                await retry.timeout(const Duration(seconds: 30)),
                AppExitResponse.exit,
              );
              expect(find.text('Exit with active work?'), findsNothing);
            } else {
              final exitClock = Stopwatch()..start();
              await _terminalTap(tester, find.text('Exit ADELE'));
              if (forced) {
                expect(
                  await exiting.timeout(const Duration(seconds: 5)),
                  AppExitResponse.exit,
                );
                expect(exitClock.elapsed, greaterThanOrEqualTo(exitTimeout));
                expect(exitClock.elapsed, lessThan(const Duration(seconds: 5)));
                expect(release.isCompleted, isFalse);
                expect(diagnostics, hasLength(1));
                expect(
                  (diagnostics.single.exception as TimeoutException).duration,
                  exitTimeout,
                );
                expect(runtime.store.runRecord(runId), isNull);
                expect(runtime.lifecycle.runActivity(runId), isNull);
                expect(
                  runtime.plugins.state,
                  anyOf(
                    ApplicationPluginState.closing,
                    ApplicationPluginState.closed,
                  ),
                  reason: 'Backend retirement must start before model release.',
                );
                // Delivery after the deadline cannot invent completion/failure,
                // start another turn, or publish another selection or warning.
                release.complete();
                await responseSettled.future.timeout(
                  const Duration(seconds: 15),
                );
              } else if (waiting) {
                final approval = hiddenStatus.pendingApproval!;
                hiddenStatus.onDecision(approval, true);
                hiddenStatus.onDecision(approval, false);
                expect(
                  await exiting.timeout(const Duration(seconds: 30)),
                  AppExitResponse.exit,
                );
              } else {
                expect(exited, isFalse);
                expect(palette.availability, CommandAvailability.disabled);
                expect(console.isClosed, isTrue);
                expect(console.session, same(selected));
                expect(runtime.plugins.state, ApplicationPluginState.ready);
                expect(connection.isClosed, isFalse);
                expect(_session(tester), same(selected));
                expect(find.text('Frontend unavailable.'), findsOneWidget);
                expect(
                  (await chat.snapshot(session.id.value)).entries,
                  hasLength(1),
                );
                release.complete();
                expect(
                  await exiting.timeout(const Duration(seconds: 30)),
                  AppExitResponse.exit,
                );
              }
              expect(find.text('Late accepted answer.'), findsNothing);
            }
          }
          expect(palette.availability, CommandAvailability.disabled);
          expect(console.isClosed, isTrue);
          await _pumpUntil(
            tester,
            () => runtime.plugins.state == ApplicationPluginState.closed,
          );
          _rethrowEndpointFailure(errors);
          expect(requests, 1);
          expect(fixture.runIds.values, hasLength(1));
          expect(
            runtime.store.runRecord(runId)?.state,
            waiting || forced ? isNull : RunTerminalState.completed,
          );
          expect(
            runtime.lifecycle.runActivitiesForSession(session.id),
            waiting || forced ? isEmpty : hasLength(1),
          );
          expect(runtime.store.runsForSession(selected.id), isEmpty);
          if (waiting) {
            final approval = hiddenStatus.pendingApproval!;
            hiddenStatus.onDecision(approval, true);
            hiddenStatus.onDecision(approval, false);
          }
          expect(connection.isClosed, isTrue);
          expect(
            runtime.extensions.discover(orchestrationStrategyContributions),
            isEmpty,
          );
          await expectLater(
            chat.snapshot(session.id.value),
            throwsA(isA<PluginConnectionClosed>()),
          );
          expect(
            await tester.binding.handleRequestAppExit(),
            AppExitResponse.exit,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          expect(console.isClosed, isTrue);
          expect(requests, 1);
          expect(fixture.runIds.values, [runId]);
          expect(diagnostics, hasLength(forced ? 1 : 0));
          expect(tester.takeException(), isNull);
        } finally {
          if (!release.isCompleted) release.complete();
          // A failed assertion must not leave the new confirmation blocking
          // fixture teardown. Release the gate and use ordinary disposal cleanup.
          await tester.pumpWidget(const SizedBox.shrink());
          await fixture.runtime.close();
        }
      }),
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}

final class _PreparedProduct extends normal.PreparedNormalProduct {
  _PreparedProduct(super.repositoryRoot);
  File get gatedChat => File('${directory.path}/gated-chat.aot');
  Future<Directory>? _agentInstallation;

  @override
  Future<void> prepare() async {
    await super.prepare();
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint: 'app/test/support/gated_chat_backend.dart',
      artifact: gatedChat,
      stage: 'normal-chatgpt-gated-storage',
    );
  }

  Future<Directory> agentInstallation() =>
      _agentInstallation ??= _prepareAgent();

  Future<Directory> _prepareAgent() async {
    final agent = await Directory(
      '${directory.path}/$agentConfigurationPluginId',
    ).create();
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint:
          'plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart',
      artifact: File('${agent.path}/backend.aot'),
      stage: 'chat-agent-selection',
    );
    await publishAgentSelector(agent, repositoryRoot: repositoryRoot);
    return agent;
  }
}

Map<String, Object?> _activityEvidence(RunActivitySnapshot activity) => {
  'runId': activity.runId.value,
  'sessionId': activity.sessionId.value,
  'state': activity.state.name,
  'sequence': activity.sequence,
  'lifecycle': [
    for (final change in activity.lifecycle) (change.sequence, change.state),
  ],
  'models': [
    for (final model in activity.models)
      {
        'id': model.id.value,
        'start': model.startSequence,
        'terminal': model.terminalSequence,
        'settlement': model.settlement?.name,
        'effectiveModel': model.metadata?.effectiveModel,
        'responseId': model.metadata?.providerResponseId,
        'outputs': [
          for (final output in model.outputs)
            {
              'sequence': output.sequence,
              ...switch (output.item) {
                ModelTextOutput(:final content, :final providerItemId) => {
                  'text': content,
                  'itemId': providerItemId,
                },
                ModelToolProposalOutput(:final proposal) => {
                  'callId': proposal.providerCallId,
                  'alias': proposal.alias,
                  'arguments': proposal.arguments,
                },
                ModelNativeOutput(
                  :final providerItemId,
                  :final providerNativeMetadata,
                  :final presentation,
                ) =>
                  {
                    'itemId': providerItemId,
                    'nativeKind': providerNativeMetadata.kind,
                    'nativeCompatibility': providerNativeMetadata.compatibility,
                    'nativeData': providerNativeMetadata.data,
                    'presentationKind': presentation?.kind,
                    'compactText': presentation?.compactText,
                    'presentationData': presentation?.data,
                  },
              },
            },
        ],
      },
  ],
  'tools': [
    for (final tool in activity.tools)
      {
        'id': tool.id.value,
        'modelId': tool.modelInvocationId.value,
        'proposalSequence': tool.proposalSequence,
        'preparedSequence': tool.preparedSequence,
        'toolId': tool.toolId.value,
        'alias': tool.alias,
        'callId': tool.providerCallId,
        'arguments': tool.canonicalArguments,
        'changes': [
          for (final change in tool.changes)
            {
              'sequence': change.sequence,
              'kind': change.kind.name,
              'decision': change.policyDecision?.name,
              'interruptionId': change.interruptionId?.value,
              'approved': change.approved,
              'progressKind': change.progress?.kind.name,
              'progressContent': change.progress?.content,
            },
        ],
        'disposition': tool.outcome?.disposition.name,
        'certainty': tool.outcome?.effectCertainty.name,
        'failureKind': tool.outcome?.failureKind?.name,
        'modelContent': tool.outcome?.modelContent,
        'hostData': tool.outcome?.hostData,
      },
  ],
};

Future<GlobalSettingsService> _globalSettings(WidgetTester tester) async {
  await _terminalTap(tester, find.byKey(const ValueKey('settings-button')));
  final settings = await tester
      .widget<GlobalSettingsDialog>(find.byType(GlobalSettingsDialog))
      .service();
  await _terminalTap(tester, find.byTooltip('Close Settings'));
  return settings;
}

void _expectNoSecrets(WidgetTester tester) {
  final rendered = tester
      .widgetList<Text>(find.byType(Text, skipOffstage: false))
      .map((widget) => widget.data ?? widget.textSpan?.toPlainText() ?? '')
      .join('\n');
  expect(rendered, isNot(contains(_encrypted)));
  expect(rendered, isNot(contains(_privateReasoning)));
  expect(find.text('Frontend unavailable.'), findsNothing);
}

Map<String, Object?> _reasoningItem() => {
  'type': 'reasoning',
  'id': 'reasoning',
  'status': 'completed',
  'summary': [
    {'type': 'summary_text', 'text': _reasoning},
  ],
  'encrypted_content': _encrypted,
  'content': [
    {'type': 'reasoning_text', 'text': _privateReasoning},
  ],
};
String _revision(String output) =>
    jsonDecode(
          output
              .split('\n')
              .singleWhere((line) => line.startsWith('Revision: '))
              .substring('Revision: '.length),
        )
        as String;
