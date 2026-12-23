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
import 'package:adele_model_tool/adele_model_tool.dart'
    show modelToolContributions;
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

import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';

const _patchedText = 'const taskAnswer = "approved-task-value";\n';
const _projectText = 'const projectAnswer = "project-source-only"; \t\n';
const _projectAgentsText = 'Project-only guidance must not be used.\n';
const _initialPrompt =
    '  Read workflow.md\tand explain the approval workflow.  ';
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
        final endpointFailures = <(Object, StackTrace)>[];
        const privateMetadata = {'fixture': 'f3g-private-metadata-not-output'};
        const workflow =
            '# Task workflow\n\n1. Prepare an edit.\n2. Check the diff.\n';
        const readPurpose = 'Checking the approval notes for this Task.';
        final initialReasoning = {
          ..._reasoningItem(),
          'id': 'workflow-reasoning',
          'summary': [
            {'type': 'summary_text', 'text': 'Looking up the workflow.'},
          ],
        };
        final narration = assistantMessage('workflow-message', readPurpose)
          ..['phase'] = 'commentary';
        final workflowCall = responseFunctionCall(
          'workflow-read',
          'read_file',
          {'path': 'workflow.md'},
        );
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
            final body = await readWorkbenchModelRequest(request);
            outbound.add(body);
            expect(body.containsKey('prompt_cache_key'), isFalse);
            expect(body.containsKey('affinity'), isFalse);
            expect(body.containsKey('previous_response_id'), isFalse);
            if (outbound.length >= 4 && outbound.length <= 5) {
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
            expect(body['reasoning'], {'summary': 'auto'});
            expect(body['include'], ['reasoning.encrypted_content']);
            expect(body['instructions'], contains(agentsText));
            expect(body['instructions'], isNot(contains(_projectAgentsText)));
            final tools = (body['tools']! as List<Object?>)
                .cast<Map<String, Object?>>();
            const requiredTools = [
              'read_file',
              'apply_patch',
              'create_file',
              'delete_file',
              'run_command',
              'search_command_output',
            ];
            // Stock search is optional and independent of terminal preparation.
            expect(
              tools.map((tool) => tool['name']),
              anyOf(
                unorderedEquals(requiredTools),
                unorderedEquals([...requiredTools, 'search', 'glob']),
              ),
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
              'response': {'metadata': privateMetadata},
            });
            switch (outbound.length) {
              case 1:
                expect(body['input'], [userInput(_initialPrompt)]);
                writeResponseOutput(request.response, initialReasoning);
                writeResponseOutput(request.response, narration);
                writeResponseOutput(request.response, workflowCall);
              case 2:
                // Live continuation keeps even the provider-only items and metadata.
                final output = toolOutput(body, 'workflow-read');
                expect(output, contains(workflow));
                expect(body['input'], [
                  userInput(_initialPrompt),
                  initialReasoning,
                  narration,
                  workflowCall,
                  {
                    'type': 'function_call_output',
                    'call_id': 'workflow-read',
                    'output': output,
                  },
                ]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('initial-final', _initialAnswer),
                );
              case 3:
                // Fresh Run: keep only the portable items, including the entire
                // original tool result (not a reread or an observation record).
                expect(body['input'], [
                  userInput(_initialPrompt),
                  assistantMessage('workflow-message', readPurpose)
                    ..remove('id'),
                  Map.of(workflowCall)..remove('id'),
                  (outbound[1]['input']! as List).last,
                  assistantMessage('initial-final', _initialAnswer)
                    ..remove('id'),
                  userInput(_prompt),
                ]);
                writeResponseOutput(
                  request.response,
                  responseFunctionCall('read', 'read_file', {
                    'path': sourcePath,
                  }),
                );
              case 4:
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
                  'metadata': privateMetadata,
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
              case 5:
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
                    startsWith(
                      'Termination: exited\nExit code: 0\nCapture: complete\n'
                      'Retained command output: ',
                    ),
                  );
                  expect(
                    command,
                    contains('\nPreview: stdout empty, stderr empty'),
                  );
                  expect(command, isNot(contains('Program:')));
                  expect(command, isNot(contains('Arguments:')));
                } else {
                  expect(command, contains('rejected'));
                  expect(command, isNot(contains('Exit code:')));
                }
                expect(
                  (body['input']! as List<Object?>)
                      .cast<Map<String, Object?>>()
                      .where((item) => item['type'] == 'function_call_output')
                      .map((item) => item['call_id']),
                  ['workflow-read', 'read', 'patch', 'command'],
                );
                expect(body['input'], [
                  ...(outbound[3]['input']! as List<Object?>),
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
              case 6:
                expect(body['input'], [userInput(_siblingPrompt)]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('sibling-final', _siblingAnswer),
                );
              case 7:
                expect(body['input'], [userInput(_otherPrompt)]);
                writeResponseOutput(
                  request.response,
                  assistantMessage('other-final', _otherAnswer),
                );
              default:
                fail('Unexpected model invocation ${outbound.length}.');
            }
            writeResponseEvent(request.response, {
              'type': 'response.completed',
              'response': {
                'id': 'f3g-${outbound.length}',
                'model': workbenchModel,
                'metadata': privateMetadata,
              },
            });
          } on Object catch (error, stack) {
            endpointFailures.add((error, stack));
            if (!continuationArrived.isCompleted && outbound.length == 5) {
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

        await fixture.launch(
          tester,
          prepared,
          modelPreference: await fixture.prepareOpenAiModel(
            prepared.root,
            server,
          ),
        );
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
        expect(
          runtime.extensions
              .discover(modelToolContributions)
              .map((binding) => binding.id.value),
          contains('$searchPluginId.model-tools'),
        );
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
        final workflowFile = File('${worktree.path}/workflow.md');
        await workflowFile.writeAsString(workflow);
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

        const partialDraft = '  Read workflow.md\tand explain...  ';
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
        await pumpUntil(tester, () {
          rethrowEndpointFailure(endpointFailures);
          return chatMessageText(_initialAnswer).evaluate().isNotEmpty;
        });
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
        expect(outbound, hasLength(2));
        await workflowFile.delete();

        // Source registrations are only the oracle; the desktop Run used AOT
        // contributions and the real provider's HTTP lowering above.
        final toolContext = SessionModelToolHostContext(
          sessionId: session.id,
          environmentRuntime: runtime.lifecycle.environmentRuntime,
        );
        final shellDescription = await toolContext
            .requireHostService<AuthorizedEnvironmentShellDescriptionFacet>();
        final sourceTools = [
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
        final sentTools = (outbound.first['tools']! as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          sentTools.map((tool) => tool['name']),
          unorderedEquals(
            remoteTools.map((tool) => tool.modelDefinition.alias),
          ),
        );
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
        await pumpUntil(tester, () {
          rethrowEndpointFailure(endpointFailures);
          return fixture.status(tester).pendingApproval != null;
        });
        final patchApproval = fixture.status(tester).pendingApproval!;
        expect(patchApproval.toolId, '$filesystemPluginId.apply-patch');
        expect(
          jsonDecode(patchApproval.canonicalArgumentsJson),
          patchArguments,
        );
        expect(outbound, hasLength(4));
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
          expect(outbound, hasLength(4));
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
          hasLength(4),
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
        expect(outbound, hasLength(5));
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
          expect(outbound, hasLength(5));
        }
        releaseFinal.complete();
        await pumpUntil(
          tester,
          () => chatMessageText(answer).evaluate().isNotEmpty,
        );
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
        expect(evidence, isNot(contains(workbenchApiKey)));
        expect(evidence.contains('f3g-private-metadata-'), isFalse);
        expect(jsonEncode(outbound), isNot(contains(workbenchApiKey)));
        expect(jsonEncode(outbound), isNot(contains('f3g-private-metadata-')));
        expect(retainedActivity.tools.map((tool) => tool.alias), [
          'read_file',
          'apply_patch',
          'run_command',
        ]);
        expect(
          retainedActivity.tools.map((tool) => tool.providerCallId),
          ['read', 'patch', 'command'],
          reason: 'The prior workflow-read call is input, not new execution.',
        );
        final command = retainedActivity.tools.last;
        expect(command.canonicalArguments, gitDiffCheckArguments);
        if (allowCommand) {
          final reference = jsonEncode({
            'runId': runId.value,
            'toolInvocationId': command.id.value,
          });
          expect(
            toolOutput(outbound.last, command.providerCallId),
            contains('Retained command output: $reference\n'),
          );
        }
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
        expect(outbound, hasLength(5));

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
          () => chatMessageText(_siblingAnswer).evaluate().isNotEmpty,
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
          () => chatMessageText(_otherAnswer).evaluate().isNotEmpty,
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
        expect(outbound, hasLength(7));
        // The two approval continuations used the second Run's capture;
        // sibling Sessions made independent model selections for their Runs.
        expect(fixture.modelCaptures, [
          (session.id, fixture.runIds.values[0]),
          (session.id, fixture.runIds.values[1]),
          (sibling.id, fixture.runIds.values[2]),
          (otherSession.id, fixture.runIds.values[3]),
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
        // Empty global configuration: browsing cannot create execution authority.
        final ids = NoReopenIds();
        final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
        addTearDown(fresh.close);
        await fixture.launch(
          tester,
          prepared,
          usingRuntime: fresh,
          usingRunIds: ids,
          usingConfigurationRoots: NormalProductFixture.storageRootsIn(
            Directory('${fixture.directory.path}/empty'),
          ),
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
        for (final text in [_initialPrompt, _initialAnswer, _prompt, answer]) {
          expect(chatMessageText(text), findsOneWidget);
        }
        expect(
          tester.getTopLeft(chatMessageText(_prompt)).dy,
          lessThan(tester.getTopLeft(find.text(_narration)).dy),
        );
        expect(
          tester.getTopLeft(find.text(_narration)).dy,
          lessThan(tester.getTopLeft(chatMessageText(answer)).dy),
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
        expect(outbound, hasLength(7));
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
        expect(chatMessageText(_initialPrompt), findsNothing);
        expect(find.text(_narration), findsNothing);
        expect(chatMessageText(_siblingPrompt), findsOneWidget);
        expect(chatMessageText(_siblingAnswer), findsOneWidget);
        expect(chatMessageText(_otherAnswer), findsNothing);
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
        expect(chatMessageText(_otherPrompt), findsOneWidget);
        expect(chatMessageText(_otherAnswer), findsOneWidget);
        expect(chatMessageText(_siblingAnswer), findsNothing);
        expect(chatMessageText(_initialPrompt), findsNothing);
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
        expect(outbound, hasLength(7));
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
      const prompt =
          'Read the notes and source, then ask before running the command.';
      const workflow = 'Use a separate branch for each review.';
      const checklist = 'Check the working tree before validation.';
      const earlierNarration = 'I will also check the review checklist.';
      const privateMetadata = {'fixture': 'f3g-private-metadata-interrupted'};
      final workflowCall = responseFunctionCall('workflow', 'read_file', {
        'path': 'workflow.md',
      });
      final checklistCall = responseFunctionCall('checklist', 'read_file', {
        'path': 'checklist.md',
      });
      // Interleave narration with proposals so grouping by item type or
      // replying immediately after each call changes the wire order.
      final earlierTurn = [
        _reasoningItem()..['id'] = 'notes-reasoning',
        {...workflowCall, 'namespace': 'notes.private'},
        assistantMessage('notes-purpose', earlierNarration)
          ..['phase'] = 'commentary',
        checklistCall,
      ];
      const narration = 'Read the source and wait before running a command.';
      const nextPrompt = 'Summarize the interrupted attempt without tools.';
      const answer = 'The reads completed; the command was not started.';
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
          final body = await readWorkbenchModelRequest(request);
          outbound.add(body);
          expect(body.containsKey('previous_response_id'), isFalse);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          switch (outbound.length) {
            case 1:
              expect(body['input'], [userInput(prompt)]);
              for (final item in earlierTurn) {
                writeResponseOutput(request.response, item);
              }
            case 2:
              writeResponseOutput(request.response, _reasoningItem());
              writeResponseOutput(
                request.response,
                assistantMessage('purpose', narration),
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall('read', 'read_file', {'path': sourcePath}),
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall(
                  'unresolved',
                  'run_command',
                  commandArguments,
                ),
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall('unprocessed', 'read_file', {
                  'path': 'AGENTS.md',
                }),
              );
            case 3:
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
              'model': workbenchModel,
              'metadata': privateMetadata,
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
        final model = await fixture.prepareOpenAiModel(prepared.root, server);
        await fixture.launch(tester, prepared, modelPreference: model);
        await fixture.openTask(tester);
        final project = fixture.shell(tester).project!;
        final task = fixture.shell(tester).task!;
        final environment = fixture.shell(tester).environment!;
        final worktree = Directory(
          gitWorktreeFixturePath(project, environment),
        );
        final marker = File('${worktree.path}/$markerName');
        final workflowFile = File('${worktree.path}/workflow.md');
        final checklistFile = File('${worktree.path}/checklist.md');
        await workflowFile.writeAsString(workflow);
        await checklistFile.writeAsString(checklist);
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
        await pumpUntil(tester, () {
          rethrowEndpointFailure(failures);
          return fixture.status(tester).pendingApproval != null;
        });
        expect(outbound, hasLength(2));
        final workflowResult = toolOutput(outbound[1], 'workflow');
        final checklistResult = toolOutput(outbound[1], 'checklist');
        expect(workflowResult, contains(workflow));
        expect(checklistResult, contains(checklist));
        final replies = [
          {
            'type': 'function_call_output',
            'call_id': 'workflow',
            'output': workflowResult,
          },
          {
            'type': 'function_call_output',
            'call_id': 'checklist',
            'output': checklistResult,
          },
        ];
        expect(outbound[1]['input'], [
          userInput(prompt),
          ...earlierTurn,
          ...replies,
        ]);
        await workflowFile.delete();
        await checklistFile.delete();
        final session = currentSession(tester);
        final runId = fixture.runIds.values.single;
        final liveStatus = fixture.status(tester);
        final approval = liveStatus.pendingApproval!;
        expect(approval.toolId, '$commandPluginId.run-command');
        expect(jsonDecode(approval.canonicalArgumentsJson), commandArguments);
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
        expect(prefix.models.map((model) => model.settlement), [
          ModelSettlement.completed,
          ModelSettlement.completed,
        ]);
        expect(prefix.rejectedProposals, isEmpty);
        expect(prefix.tools.map((tool) => (tool.alias, tool.providerCallId)), [
          ('read_file', 'workflow'),
          ('read_file', 'checklist'),
          ('read_file', 'read'),
          ('run_command', 'unresolved'),
        ]);
        expect(prefix.tools[0].outcome!.modelContent, workflowResult);
        expect(prefix.tools[1].outcome!.modelContent, checklistResult);
        final sourceRead = prefix.tools[2];
        expect(sourceRead.canonicalArguments, {'path': sourcePath});
        expect(sourceRead.outcome!.hostData['path'], sourcePath);
        expect(sourceRead.outcome!.modelContent, contains(taskText));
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
          modelPreference: model,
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
        expect(chatMessageText(prompt), findsOneWidget);
        expect(find.text(earlierNarration), findsOneWidget);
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
        expect(
          find.text('Interrupted Run. No proposal decision recorded.'),
          findsOneWidget,
        );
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
        expect(inspected.snapshot.id, sourceRead.id);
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
        expect(chatMessageText(_siblingPrompt), findsOneWidget);
        expect(composerMarkdown(tester), plainMarkdown(siblingDraft));
        expect(find.text(interrupted), findsNothing);
        expect(find.text(earlierNarration), findsNothing);
        expect(find.text(narration), findsNothing);
        expect(chatMessageText(prompt), findsNothing);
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
        expect(chatMessageText(_siblingPrompt), findsNothing);
        // The retired approval callback cannot acquire the fresh Session owner.
        liveStatus.onDecision(approval, true);
        liveStatus.onDecision(approval, false);
        await composerFrames(tester);
        expect(outbound, hasLength(2));
        expect(fixture.runIds.values, [runId]);
        expect(fixture.modelCaptures, [(session.id, runId)]);
        expect(ids.calls, 0);
        expect(await marker.exists(), isFalse);
        expectHistory(await restoredChat.snapshot(session.id.value), saved);
        expect(
          _activityEvidence(recovered.activity),
          _activityEvidence(prefix),
        );

        await sendChat(tester, nextPrompt);
        await pumpUntil(tester, () {
          rethrowEndpointFailure(failures);
          return chatMessageText(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing;
        });
        final nextRunId = fixture.runIds.values.last;
        expect(fixture.runIds.values, hasLength(2));
        expect(nextRunId, isNot(runId));
        expect(fixture.modelCaptures, [
          (session.id, runId),
          (session.id, nextRunId),
        ]);
        expect(outbound, hasLength(3));
        // Only the fully resolved turn is portable. Even the successful source
        // read in the interrupted batch belongs inside the observations.
        final input = (outbound.last['input']! as List<Object?>)
            .cast<Map<String, Object?>>();
        final historical = input[input.length - 2];
        final content =
            (historical['content']! as List).single['text'] as String;
        expect(input, [
          userInput(prompt),
          Map.of(workflowCall)..remove('id'),
          assistantMessage('notes-purpose', earlierNarration)..remove('id'),
          Map.of(checklistCall)..remove('id'),
          ...replies,
          assistantMessage('history', content)..remove('id'),
          userInput(nextPrompt),
        ]);
        final requestJson = jsonEncode(outbound.last);
        for (final excluded in [
          _encrypted,
          _privateReasoning,
          _reasoning,
          'notes.private',
          'notes-purpose',
          'notes-reasoning',
          'interrupted-ui-',
          privateMetadata['fixture']!,
        ]) {
          expect(requestJson, isNot(contains(excluded)));
        }
        for (final replayed in [earlierNarration, workflow, checklist]) {
          expect(content, isNot(contains(replayed)));
        }
        _expectInterruptedObservations(content, prefix, narration);
        expect(reopened.store.runRecord(runId), isNull);
        expect(reopened.store.runsForSession(session.id).single.id, nextRunId);
        expect(
          reopened.store.runRecord(nextRunId)!.state,
          RunTerminalState.completed,
        );
        expect(reopened.lifecycle.runActivity(nextRunId)!.tools, isEmpty);
        expect(fixture.status(tester).pendingApproval, isNull);
        expect(
          _activityEvidence(reopened.lifecycle.recoveredRun(runId)!.activity),
          _activityEvidence(prefix),
        );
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

void _expectInterruptedObservations(
  String content,
  RunActivitySnapshot activity,
  String narration,
) {
  expect(content, startsWith('Historical execution observations '));
  final evidence =
      jsonDecode(content.split('Historical Run JSON:\n').last)
          as Map<String, Object?>;
  final batch = activity.models.last;
  final [_, checklist, read, command] = activity.tools;
  final approval = command.changes.last;
  final unprocessed = batch.outputs.last;
  expect(evidence['runId'], activity.runId.value);
  expect(evidence['historyStatus'], 'interrupted');
  expect(evidence['lastObservedState'], 'waiting');
  expect(evidence, containsPair('terminalStatus', null));
  expect(evidence, containsPair('failure', null));
  expect(evidence['notice'], contains('historical, not live'));
  expect(
    evidence['notice'],
    contains('recorded decisions do not authorize new work'),
  );
  expect(evidence['replayedThroughSequence'], checklist.changes.last.sequence);
  expect(
    evidence['missingObservations'],
    unorderedEquals([
      {
        'kind': 'proposalResolutionNotRecorded',
        'modelInvocationId': batch.id.value,
        'proposalSequence': unprocessed.sequence,
      },
      {
        'kind': 'approvalResolutionNotRecorded',
        'toolInvocationId': command.id.value,
        'interruptionId': approval.interruptionId!.value,
        'approvalRequestedSequence': approval.sequence,
      },
      {'kind': 'toolOutcomeNotRecorded', 'toolInvocationId': command.id.value},
    ]),
  );

  final events = (evidence['events']! as List).cast<Map<String, Object?>>();
  expect(
    events.where((event) => event['kind'] == 'assistantText').single['content'],
    narration,
  );
  expect(
    events
        .where((event) => event['kind'] == 'toolProposed')
        .map((event) => event['proposal']),
    [
      for (final tool in [read, command])
        {
          'alias': tool.alias,
          'providerCallId': tool.providerCallId,
          'arguments': tool.canonicalArguments,
        },
      {
        'alias': 'read_file',
        'providerCallId': 'unprocessed',
        'arguments': {'path': 'AGENTS.md'},
      },
    ],
  );
  expect(
    events
        .where((event) => event['observation'] == 'completed')
        .map((event) => (event['outcome'] as Map)['modelContent']),
    [null, null, read.outcome!.modelContent],
  );
  expect(
    events
        .where((event) => event['toolInvocationId'] == command.id.value)
        .map((event) => event['observation'] ?? event['kind']),
    ['toolPrepared', 'policyEvaluated', 'approvalRequested'],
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
  expect(rendered, isNot(contains(workbenchApiKey)));
  expect(rendered, isNot(contains('f3g-private-metadata-')));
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
