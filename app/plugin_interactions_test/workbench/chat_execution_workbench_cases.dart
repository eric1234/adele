import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/inspection/inspection_host.dart';
import 'package:adele_desktop/ui/inspection/tool_activity_inspection_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:crypto/crypto.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';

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

void registerChatExecutionWorkbenchCases(PreparedNormalProduct prepared) {
  // One existing real-installation fixture, not another remote-strategy matrix.
  // The two decisions exercise the common approval continuation with the actual
  // stock backend/frontend and independently compiled tool/provider components.
  for (final allowCommand in [true, false]) {
    testWidgets(
      'F3g installed Chat replays prompts and browses retained Tasks and Sessions (${allowCommand ? 'Allow once' : 'Deny'})',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await NormalProductFixture.create();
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
            expect(body['instructions'], contains(agentsText));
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
            writeResponseEvent(request.response, {
              'type': 'response.created',
              'safety_buffering': false,
            });
            writeResponseEvent(request.response, {
              'type': 'response.metadata',
              'safety_buffering': safetyBuffering,
            });
            switch (outbound.length) {
              case 1:
                expect(body['input'], [userInput(_initialPrompt)]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('initial-final', _initialAnswer),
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
                  userInput(_initialPrompt),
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
                  userInput(_prompt),
                ]);
                writeResponseOutput(
                  request.response,
                  responseFunctionCall('read', 'read_file', {
                    'relativePath': sourcePath,
                  }),
                );
              case 3:
                final read = toolOutput(body, 'read');
                expect(read, contains(taskText));
                expect(read, isNot(contains('project-source-only')));
                observedRevision = _revision(read);
                patchArguments = {
                  'relativePath': sourcePath,
                  'expectedRevision': observedRevision,
                  'edits': [
                    {
                      'search': taskText.trimRight(),
                      'replace': _patchedText.trimRight(),
                    },
                  ],
                };
                writeResponseOutput(request.response, _reasoningItem());
                writeResponseEvent(request.response, {
                  'type': 'response.metadata',
                  'safety_buffering': null,
                  'metadata': {'type': 'safety_buffering', ...safetyBuffering},
                });
                writeResponseOutput(
                  request.response,
                  assistantMessage('batch-purpose', _narration),
                );
                writeResponseOutput(
                  request.response,
                  responseFunctionCall('patch', 'apply_patch', patchArguments),
                );
                writeResponseOutput(
                  request.response,
                  responseFunctionCall(
                    'command',
                    'run_command',
                    gitDiffCheckArguments,
                  ),
                );
              case 4:
                final patch = toolOutput(body, 'patch');
                patchedRevision = _revision(patch);
                expect(patchedRevision, isNot(observedRevision));
                expect(
                  patch,
                  'Patched: ${jsonEncode(sourcePath)}\nEdits applied: 1\nRevision: ${jsonEncode(patchedRevision)}',
                );
                final command = toolOutput(body, 'command');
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
                  assistantMessage('batch-purpose', _narration),
                  responseFunctionCall('patch', 'apply_patch', patchArguments),
                  responseFunctionCall(
                    'command',
                    'run_command',
                    gitDiffCheckArguments,
                  ),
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
                writeResponseOutput(
                  request.response,
                  assistantMessage('final', answer),
                );
              case 5:
                expect(body['input'], [userInput(_siblingPrompt)]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('sibling-final', _siblingAnswer),
                );
              case 6:
                expect(body['input'], [userInput(_otherPrompt)]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('other-final', _otherAnswer),
                );
              default:
                fail('Unexpected model invocation ${outbound.length}.');
            }
            writeResponseEvent(request.response, {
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
            writeResponseEvent(request.response, {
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
          (entry) => entry.installation.metadata.id.value == chatPluginId,
        );
        final connection = chatBackend.connection!;
        expect(connection.capabilityExposures, isEmpty);
        expect(
          chatBackend.installation.backendArtifactUri,
          prepared.backend(chatPluginId).uri,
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
              (entry) => entry.id.value == '$chatPluginId.presentation',
            );
        expect(presentation.id.value, '$chatPluginId.presentation');
        // Pin the generated client to this installed backend, never capability
        // default routing or in-process state substituted by the test.
        final chat = chatClient(connection);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);

        await fixture.openTask(tester);
        final environment = fixture.shell(tester).environment!;
        final worktree = Directory(
          gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
        );
        expect(worktree.path, isNot(fixture.source.path));
        await File(
          '${fixture.source.path}/$sourcePath',
        ).writeAsString(_projectText);
        await File(
          '${fixture.source.path}/AGENTS.md',
        ).writeAsString(_projectAgentsText);
        final projectBefore = await sourceSnapshot(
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
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final host = find.byType(MainContentHost);
        final session = currentSession(tester);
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
        await enterComposer(tester, partialDraft);
        expect(composerMarkdown(tester), plainMarkdown(partialDraft));
        await pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest ==
              plainMarkdown(partialDraft),
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);

        // Send must flush the final edit, not submit the previous saved draft.
        await sendChat(tester, _initialPrompt);
        await pumpUntil(
          tester,
          () => find.text(_initialAnswer).evaluate().isNotEmpty,
        );
        rethrowEndpointFailure(endpointFailures);
        final first = await chat.snapshot(session.id.value);
        expect(first.draftRequest, '');
        expect(composerMarkdown(tester), '');
        expect(first.entries.map((entry) => (entry.role, entry.content)), [
          ('user', plainMarkdown(_initialPrompt)),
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

        await sendChat(tester, _prompt);
        await pumpUntil(
          tester,
          () => fixture.status(tester).pendingApproval != null,
        );
        rethrowEndpointFailure(endpointFailures);
        final patchApproval = fixture.status(tester).pendingApproval!;
        expect(patchApproval.toolId, '$filesystemPluginId.apply-patch');
        expect(
          jsonDecode(patchApproval.canonicalArgumentsJson),
          patchArguments,
        );
        expect(outbound, hasLength(3));
        expect(fixture.runIds.values, hasLength(2));
        expect(fixture.runIds.values.toSet(), hasLength(2));
        expect(
          await File('${worktree.path}/$sourcePath').readAsString(),
          taskText,
        );
        final waiting = await chat.snapshot(session.id.value);
        expect(waiting.draftRequest, '');
        expect(waiting.entries.map((entry) => (entry.role, entry.content)), [
          ('user', plainMarkdown(_initialPrompt)),
          ('assistant', _initialAnswer),
          ('user', plainMarkdown(_prompt)),
        ]);
        expect(
          waiting.entries.take(2).map((entry) => entry.id),
          first.entries.map((entry) => entry.id),
        );
        expect(composerState(tester).editable, isFalse);
        expect(find.text(_narration), findsOneWidget);
        _expectNoSecrets(tester);

        // Both routes detach only presentation. Reopening the canonical Session
        // must expose the exact still-pending approval without another Run.
        final oldApprovalView = fixture.status(tester);
        for (final route in ['task-breadcrumb', 'project-breadcrumb']) {
          final task = fixture.shell(tester).task!;
          await breadcrumb(tester, route);
          await pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).navigationError, isNull);
          oldApprovalView.onDecision(patchApproval, true);
          await tester.pump();
          if (route == 'project-breadcrumb') {
            await tap(tester, task.title);
          }
          await openSession(tester, session.id);
          await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
          oldApprovalView.onDecision(patchApproval, true);
          oldApprovalView.onDecision(patchApproval, false);
          await tester.pump();
          expect(currentSession(tester), same(session));
          expect(fixture.shell(tester).task!.id, session.taskId);
          expect(fixture.status(tester).pendingApproval, same(patchApproval));
          expect(fixture.status(tester).isAdvancing, isFalse);
          expect(runtime.store.runsForSession(session.id), hasLength(1));
          expect(runtime.store.runRecord(fixture.runIds.values.last), isNull);
          expect(outbound, hasLength(3));
        }

        await tap(tester, 'Allow once');
        await pumpUntil(
          tester,
          () =>
              fixture.status(tester).pendingApproval?.toolId ==
              '$commandPluginId.run-command',
        );
        final commandApproval = fixture.status(tester).pendingApproval!;
        expect(commandApproval, isNot(same(patchApproval)));
        expect(
          jsonDecode(commandApproval.canonicalArgumentsJson),
          gitDiffCheckArguments,
        );
        expect(
          outbound,
          hasLength(3),
          reason: 'The entire model proposal batch resumes before inference.',
        );
        expect(
          await File('${worktree.path}/$sourcePath').readAsString(),
          _patchedText,
        );
        expect(
          (await chat.snapshot(
            session.id.value,
          )).entries.map((entry) => entry.id),
          waiting.entries.map((entry) => entry.id),
        );

        await tap(tester, allowCommand ? 'Allow once' : 'Deny');
        await continuationArrived.future.timeout(const Duration(seconds: 15));
        rethrowEndpointFailure(endpointFailures);
        expect(outbound, hasLength(4));
        expect(fixture.status(tester).isAdvancing, isTrue);
        expect((await chat.snapshot(session.id.value)).entries, hasLength(3));
        for (final route in ['project-breadcrumb', 'task-breadcrumb']) {
          final task = fixture.shell(tester).task!;
          await breadcrumb(tester, route);
          await pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).navigationError, isNull);
          if (route == 'project-breadcrumb') {
            await tap(tester, task.title);
          }
          await openSession(tester, session.id);
          await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
          expect(currentSession(tester), same(session));
          expect(fixture.status(tester).isAdvancing, isTrue);
          expect(fixture.status(tester).pendingApproval, same(commandApproval));
          expect(runtime.store.runRecord(fixture.runIds.values.last), isNull);
          expect(outbound, hasLength(4));
        }
        releaseFinal.complete();
        await pumpUntil(tester, () => find.text(answer).evaluate().isNotEmpty);
        rethrowEndpointFailure(endpointFailures);
        final canonical = await chat.snapshot(session.id.value);
        expect(canonical.draftRequest, '');
        expect(canonical.entries.map((entry) => (entry.role, entry.content)), [
          ('user', plainMarkdown(_initialPrompt)),
          ('assistant', _initialAnswer),
          ('user', plainMarkdown(_prompt)),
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
        expect(composerState(tester).editable, isTrue);
        expect(fixture.runIds.values, hasLength(2));
        expect(
          await sourceSnapshot(fixture.source, taskWorktree: worktree),
          projectBefore,
        );
        expect(
          await File('${worktree.path}/$sourcePath').readAsString(),
          _patchedText,
        );

        // The installed frontend owns grouping; retain one product smoke check,
        // not the old app-owned grouping/Inspection permutation matrix.
        await tap(tester, _narration);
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
        await enterComposer(tester, retainedDraft);
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task, same(task));
        expect(find.byType(InspectionHost), findsNothing);
        expect(sessionRow(session.id), findsOneWidget);
        expect(
          (await chat.snapshot(session.id.value)).draftRequest,
          plainMarkdown(retainedDraft),
        );

        // Duplicate Chat labels require selection by the secondary Session ID,
        // not by row order or by creating a replacement Session.
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final sibling = currentSession(tester);
        await sendChat(tester, _siblingPrompt);
        await pumpUntil(
          tester,
          () => find.text(_siblingAnswer).evaluate().isNotEmpty,
        );
        final siblingHistory = await chat.snapshot(sibling.id.value);
        final siblingActivity = runtime.lifecycle
            .runActivitiesForSession(sibling.id)
            .single;
        const siblingDraft = '  Same Task, different Session\t  ';
        await enterComposer(tester, siblingDraft);
        await breadcrumb(tester, 'project-breadcrumb');
        await pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(
          (await chat.snapshot(sibling.id.value)).draftRequest,
          plainMarkdown(siblingDraft),
        );
        await fixture.createTask(tester, 'Another retained Task');
        final otherTask = fixture.shell(tester).task!;
        final otherEnvironment = fixture.shell(tester).environment!;
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final otherSession = currentSession(tester);
        await sendChat(tester, _otherPrompt);
        await pumpUntil(
          tester,
          () => find.text(_otherAnswer).evaluate().isNotEmpty,
        );
        final otherHistory = await chat.snapshot(otherSession.id.value);
        final otherActivity = runtime.lifecycle
            .runActivitiesForSession(otherSession.id)
            .single;
        const otherDraft = '  Other Task draft\t  ';
        await enterComposer(tester, otherDraft);
        await breadcrumb(tester, 'project-breadcrumb');
        await pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(
          (await chat.snapshot(otherSession.id.value)).draftRequest,
          plainMarkdown(otherDraft),
        );
        final inventory = await git(fixture.source, [
          'worktree',
          'list',
          '--porcelain',
        ]);
        final retainedSource = await sourceSnapshot(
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
        rethrowEndpointFailure(endpointFailures);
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
        final ids = NoReopenIds();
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
        await tap(tester, 'Open Local Directory...');
        await pumpUntil(tester, () => fixture.shell(tester).project != null);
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
        await tap(tester, task.title);
        await pumpUntil(
          tester,
          () => fixture.shell(tester).task?.id == task.id,
        );
        expect(sessionRow(session.id), findsOneWidget);
        expect(sessionRow(sibling.id), findsOneWidget);
        expect(sessionRow(otherSession.id), findsNothing);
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
                  backend.installation.metadata.id.value == chatPluginId,
            )
            .connection!;
        expect(freshChatConnection, isNot(same(connection)));
        final freshChat = chatClient(freshChatConnection);
        final restoredChat = await freshChat.snapshot(session.id.value);
        expect(
          restoredChat.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          canonical.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
        await openSession(tester, session.id);
        await pumpUntil(
          tester,
          () => find.text(_narration).evaluate().isNotEmpty,
        );
        expect(currentSession(tester), same(restoredSession));
        expect(composerMarkdown(tester), plainMarkdown(retainedDraft));
        expect(
          composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          retainedDraft,
        );
        expect(restoredChat.draftRequest, plainMarkdown(retainedDraft));
        for (final text in [
          plainMarkdown(_initialPrompt),
          _initialAnswer,
          plainMarkdown(_prompt),
          answer,
        ]) {
          expect(find.text(text), findsOneWidget);
        }
        expect(
          tester.getTopLeft(find.text(plainMarkdown(_prompt))).dy,
          lessThan(tester.getTopLeft(find.text(_narration)).dy),
        );
        expect(
          tester.getTopLeft(find.text(_narration)).dy,
          lessThan(tester.getTopLeft(find.text(answer)).dy),
        );
        _expectNoSecrets(tester);

        await tap(tester, _narration);
        expect(find.byType(InspectionHost), findsOneWidget);
        await tap(tester, 'Reasoning: $_reasoning');
        expect(find.byType(InspectionHost), findsNWidgets(2));
        expect(find.text('Reasoning summary'), findsWidgets);
        _expectNoSecrets(tester);
        await tap(tester, 'Apply Patch: "$sourcePath" / 1 edit');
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
          await File('${worktree.path}/$sourcePath').readAsString(),
          _patchedText,
        );
        expect(
          await sourceSnapshot(fixture.source, taskWorktree: worktree),
          retainedSource,
        );
        expect(
          (await freshChat.snapshot(
            session.id.value,
          )).entries.map((entry) => (entry.id, entry.runId)),
          canonical.entries.map((entry) => (entry.id, entry.runId)),
        );
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task!.id, task.id);
        expect(find.byType(InspectionHost), findsNothing);
        await openSession(tester, sibling.id);
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        expect(currentSession(tester), same(fresh.store.session(sibling.id)));
        expect(composerMarkdown(tester), plainMarkdown(siblingDraft));
        expect(
          composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          siblingDraft,
        );
        expect(find.text(plainMarkdown(_initialPrompt)), findsNothing);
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
        await breadcrumb(tester, 'project-breadcrumb');
        await pumpUntil(tester, () => fixture.shell(tester).task == null);
        expect(fixture.shell(tester).environment, isNull);
        expect(find.byType(MainContentHost), findsNothing);
        expect(sessionRow(session.id), findsNothing);
        await tap(tester, otherTask.title);
        await pumpUntil(
          tester,
          () => fixture.shell(tester).task?.id == otherTask.id,
        );
        expect(sessionRow(otherSession.id), findsOneWidget);
        expect(sessionRow(session.id), findsNothing);
        expect(sessionRow(sibling.id), findsNothing);
        await openSession(tester, otherSession.id);
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        expect(
          currentSession(tester),
          same(fresh.store.session(otherSession.id)),
        );
        expect(composerMarkdown(tester), plainMarkdown(otherDraft));
        expect(
          composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          otherDraft,
        );
        expect(find.byType(InspectionHost), findsNothing);
        expect(find.text(_otherPrompt), findsOneWidget);
        expect(find.text(_otherAnswer), findsOneWidget);
        expect(find.text(_siblingAnswer), findsNothing);
        expect(find.text(plainMarkdown(_initialPrompt)), findsNothing);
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
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(fixture.shell(tester).task!.id, otherTask.id);
        await breadcrumb(tester, 'project-breadcrumb');
        await pumpUntil(tester, () => fixture.shell(tester).task == null);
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
      final fixture = await NormalProductFixture.create();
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
              expect(body['input'], [userInput(prompt)]);
              writeResponseOutput(request.response, _reasoningItem());
              writeResponseOutput(
                request.response,
                assistantMessage('purpose', narration),
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall('read', 'read_file', {
                  'relativePath': sourcePath,
                }),
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall(
                  'unresolved',
                  'run_command',
                  commandArguments,
                ),
              );
            case 2:
              // A new Run receives semantic history, never old tool replay or
              // an automatically resumed approval/model continuation.
              final input = body['input']! as List;
              expect(input, hasLength(3));
              expect(input.first, userInput(prompt));
              expect(input.last, userInput(nextPrompt));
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
              expect(readOutcome['modelContent'], contains(taskText));
              expect(
                events.where(
                  (event) => event['observation'] == 'approvalResolved',
                ),
                isEmpty,
              );
              expect(jsonEncode(input), isNot(contains(_encrypted)));
              expect(jsonEncode(input), isNot(contains(_privateReasoning)));
              writeResponseOutput(
                request.response,
                assistantMessage('fresh-answer', answer),
              );
            default:
              fail('Unexpected model invocation ${outbound.length}.');
          }
          writeResponseEvent(request.response, {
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
        final chat = chatClient(
          runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == chatPluginId,
              )
              .connection!,
        );
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final sibling = currentSession(tester);
        await chat.appendUserMessage(sibling.id.value, _siblingPrompt);
        await enterComposer(tester, siblingDraft);
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        final siblingHistory = await chat.snapshot(sibling.id.value);
        await tap(tester, 'New Chat Session');
        await sendChat(tester, prompt);
        await pumpUntil(
          tester,
          () => fixture.status(tester).pendingApproval != null,
        );
        rethrowEndpointFailure(failures);
        final session = currentSession(tester);
        final runId = fixture.runIds.values.single;
        final liveStatus = fixture.status(tester);
        final approval = liveStatus.pendingApproval!;
        expect(approval.toolId, '$commandPluginId.run-command');
        expect(find.text('Allow once'), findsOneWidget);
        expect(find.text('Deny'), findsOneWidget);
        final saved = await chat.snapshot(session.id.value);
        expect(saved.entries, hasLength(1));
        expect(saved.entries.single.role, 'user');
        expect(saved.entries.single.content, plainMarkdown(prompt));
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
        expect(prefix.tools.first.outcome!.modelContent, contains(taskText));
        expect(prefix.tools.last.outcome, isNull);
        expect(
          prefix.tools.last.changes.last.kind,
          ToolActivityKind.approvalRequested,
        );
        expect(runtime.store.runRecord(runId), isNull);
        expect(runtime.lifecycle.runActivity(runId), isNull);
        expect(await marker.exists(), isFalse);

        final exiting = tester.binding.handleRequestAppExit();
        await expectActiveWorkExitConfirmation(tester);
        await terminalTap(tester, find.text('Exit ADELE'));
        expect(await exiting, AppExitResponse.exit);
        expect(runtime.plugins.state, ApplicationPluginState.closed);
        expect(runtime.store.runRecord(runId), isNull);
        await tester.pumpWidget(const SizedBox.shrink());

        final ids = NoReopenIds();
        final reopened = fresh = NativeAdeleRuntime(ids: ids);
        await fixture.launch(
          tester,
          prepared,
          endpoint: server,
          usingRuntime: reopened,
          usingRunIds: fixture.runIds,
        );
        await tap(tester, 'Open Local Directory...');
        await pumpUntil(tester, () => fixture.shell(tester).project != null);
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
        final restoredChat = chatClient(
          reopened.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == chatPluginId,
              )
              .connection!,
        );
        await tap(tester, task.title);
        await pumpUntil(
          tester,
          () => sessionRow(session.id).evaluate().isNotEmpty,
        );
        await openSession(tester, session.id);
        await pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(currentSession(tester), same(restoredSession));
        expect(chatView(), findsOneWidget);
        expect(find.text(plainMarkdown(prompt)), findsOneWidget);
        expect(find.text(narration), findsOneWidget);
        expect(
          find.text('Historical activity; no terminal Run outcome recorded.'),
          findsOneWidget,
        );
        expect(fixture.status(tester).pendingApproval, isNull);
        expect(fixture.status(tester).isAdvancing, isFalse);
        expect(fixture.status(tester).failureMessage, isNull);
        expect(fixture.status(tester).unavailableReason, isNull);
        expect(composerState(tester).editable, isTrue);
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

        await tap(tester, narration);
        expect(find.byType(InspectionHost), findsOneWidget);
        expect(find.text('INTERRUPTED ACTIVITY'), findsOneWidget);
        expect(find.text('Reasoning: $_reasoning'), findsOneWidget);
        await tap(tester, 'Read File: "$sourcePath"');
        expect(find.byType(InspectionHost), findsNWidgets(2));
        await pumpUntil(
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
        expect(inspected.snapshot.outcome!.modelContent, contains(taskText));
        // Long compact labels can overflow the narrow Inspection column; use
        // the visible leading edge rather than the label's off-column center.
        final commandLabel = find.textContaining('Run Command:');
        await tester.ensureVisible(commandLabel);
        await tester.tapAt(
          tester.getTopLeft(commandLabel) + const Offset(8, 8),
        );
        await pumpUntil(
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

        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        expect(find.byType(InspectionHost), findsNothing);
        await openSession(tester, sibling.id);
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        expect(
          currentSession(tester),
          same(reopened.store.session(sibling.id)),
        );
        expect(find.text(_siblingPrompt), findsOneWidget);
        expect(composerMarkdown(tester), plainMarkdown(siblingDraft));
        expect(find.text(interrupted), findsNothing);
        expect(find.text(narration), findsNothing);
        expect(find.text(plainMarkdown(prompt)), findsNothing);
        expectHistory(
          await restoredChat.snapshot(sibling.id.value),
          siblingHistory,
        );
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
        );
        await openSession(tester, session.id);
        await pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(find.byType(InspectionHost), findsNothing);
        expect(find.text(_siblingPrompt), findsNothing);
        // The retired approval callback cannot acquire the fresh Session owner.
        liveStatus.onDecision(approval, true);
        liveStatus.onDecision(approval, false);
        await composerFrames(tester);
        expect(outbound, hasLength(1));
        expect(fixture.runIds.values, [runId]);
        expect(ids.calls, 0);
        expect(await marker.exists(), isFalse);
        expectHistory(await restoredChat.snapshot(session.id.value), saved);
        expect(
          _activityEvidence(recovered.activity),
          _activityEvidence(prefix),
        );

        await sendChat(tester, nextPrompt);
        await pumpUntil(
          tester,
          () =>
              find.text(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing,
        );
        rethrowEndpointFailure(failures);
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
            ('user', plainMarkdown(prompt), runId.value),
            ('user', plainMarkdown(nextPrompt), nextRunId.value),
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
