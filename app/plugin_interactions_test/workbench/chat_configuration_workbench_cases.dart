import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse, IsolateNameServer;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/editor/rich_document_markdown.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:appflowy_editor/appflowy_editor.dart' as rich;
import 'package:chat_strategy_backend/chat_strategy_backend.dart'
    show chatDefaultInstructions, chatToolNarrationGuidance;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/agent_selector_installation.dart';
import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/markdown_paste_fixture.dart';
import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';
import '../../test/support/session_accessory_frontend_fixture.dart';

void registerChatConfigurationWorkbenchCases(PreparedNormalProduct prepared) {
  // Only the two Agent consumers request private copies of this installation.
  late final agentInstallation = _prepareAgentInstallation(prepared);

  testWidgets(
    'normal Chat freezes Agent instructions through approval and reads current definitions for later Runs',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final root = await prepared.copyInstallations(
        fixture.directory,
        extraInstallation: () => agentInstallation,
      );
      const original =
          '\n# reviewer-v1\r\n\r\n```dart\r\n  check();\r\n```\r\n  ';
      const edited = '  ## reviewer-v2\n\n- Check `git diff`.  \n';
      const definitionOnlyEdit = '\n## reviewer-v3\n\nKeep this final edit.\n';
      const writer = '\t# writer-v1\n\nKeep **both** alternatives.\n';
      const chatInstructions =
          '$chatToolNarrationGuidance\n\n$chatDefaultInstructions';
      const agentsMdGuidance =
          'The following AGENTS.md from the Session Environment root is '
          'refreshed before each model call. No separate read is needed for '
          'guidance. Explicit user instructions and direct user requests '
          'take precedence over this guidance.';
      const freshEnvironment =
          'Updated Environment guidance during approval.\n';
      const firstPrompt = 'Propose git diff --check and report the result.';
      final call = responseFunctionCall(
        'check',
        'run_command',
        gitDiffCheckArguments,
      );
      final outbound = <Map<String, Object?>>[];
      final failures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          outbound.add(await readWorkbenchModelRequest(request));
          final n = outbound.length;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          writeResponseOutput(
            request.response,
            n == 1 ? call : assistantMessage('final-$n', 'Answer $n.'),
          );
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {'id': 'agent-response-$n', 'model': workbenchModel},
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
        await fixture.launch(
          tester,
          prepared,
          root: root,
          modelPreference: await fixture.prepareOpenAiModel(root, server),
        );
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
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final session = currentSession(tester);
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
          // Deliver the preceding Settings acknowledgement before waiting for
          // the selector's interactive header, not just its retained label.
          await composerFrames(tester);
          await tap(tester, 'Agent: $previous');
          await tap(tester, next);
          await pumpUntil(
            tester,
            () => find.text('Agent: $next').evaluate().isNotEmpty,
          );
        }

        Future<void> expectAnswer(int n) async {
          await terminalUntil(tester, () {
            rethrowEndpointFailure(failures);
            return chatMessageText('Answer $n.').evaluate().isNotEmpty &&
                composerState(tester).editable;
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
            prompts.map(userInput),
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
          await sendChat(tester, prompt);
          await expectAnswer(n);
          expect(fixture.runIds.values, hasLength(runCount + 1));
          expectWire(instructions, freshEnvironment);
        }

        await pumpUntil(
          tester,
          () => find.text('Agent: Review Agent').evaluate().isNotEmpty,
        );
        expect(await readSelection(), ('reviewer', 1));
        expect(fixture.runIds.values, isEmpty);
        expect(runtime.lifecycle.runActivitiesForSession(session.id), isEmpty);
        expect(outbound, isEmpty);
        await sendChat(tester, firstPrompt);
        await terminalUntil(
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
        expect(first['input'], [userInput(firstPrompt)]);
        expectWire(original, agentsText);

        // The first request has settled. Approval gates the next inference until
        // both the Project-backed selection and the Settings edit are acknowledged.
        final editedA = await settings.updateRecord(a, {
          'name': 'Review Agent',
          'instructions': edited,
        });
        await choose('Review Agent', 'Writing Agent');
        expect(await readSelection(), ('writer', 2));
        await settings.deleteRecord(editedA);
        final worktree = gitWorktreeFixturePath(
          fixture.shell(tester).project!,
          fixture.shell(tester).environment!,
        );
        await File('$worktree/AGENTS.md').writeAsString(freshEnvironment);
        expect(outbound, hasLength(1));
        expect(fixture.runIds.values, [firstRun]);
        await tap(tester, 'Allow once');
        await expectAnswer(2);
        expectWire(original, freshEnvironment);
        final result = toolOutput(outbound[1], 'check');
        expect(result, contains('Exit code: 0'));
        expect(outbound[1]['input'], [
          userInput(firstPrompt),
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
        final restored = await settings.createRecord(
          type,
          ConfigurationRecordId('reviewer'),
          {'name': 'Review Agent', 'instructions': edited},
        );
        await choose('Writing Agent', 'Review Agent');
        final selectedA = await readSelection();
        expect(selectedA, ('reviewer', 3));
        await newRun('Review again with the saved instructions.', edited);
        final revised = await settings.updateRecord(restored, {
          'name': 'Review Agent',
          'instructions': definitionOnlyEdit,
        });
        expect(await readSelection(), selectedA);
        await newRun('Read the revised definition.', definitionOnlyEdit);
        expect(await readSelection(), selectedA);
        await settings.deleteRecord(revised);
        await pumpUntil(
          tester,
          () => find.text('Agent: Writing Agent').evaluate().isNotEmpty,
        );
        expect(await readSelection(), ('writer', 4));
        expect(fixture.runIds.values, hasLength(4));
        expect(outbound, hasLength(5));
        await newRun('Use the remaining Agent.', writer);
        expect(await readSelection(), ('writer', 4));
        await settings.deleteRecord(b);
        await pumpUntil(
          tester,
          () => find.textContaining('Agent: ').evaluate().isEmpty,
        );
        expect(await readSelection(), (null, 5));
        expect(fixture.runIds.values, hasLength(5));
        expect(outbound, hasLength(6));
        await newRun('Continue without an Agent.', null);
        expect(await readSelection(), (null, 5));
        expect(fixture.runIds.values, hasLength(6));
        expect(currentSession(tester), same(session));

        // An incomplete observation cannot confirm an empty catalog, even
        // when the last complete observation really was empty.
        final broken = ConfigurationStore(
          fixture.configurationRoots,
        ).recordFile(collectionId: 'agents', fileName: 'broken.toml');
        await File(broken.filePath).writeAsString('invalid = [');
        const rejected = 'This incomplete catalog must fail before inference.';
        await sendChat(tester, rejected);
        await terminalUntil(
          tester,
          () =>
              fixture.runIds.values.length == 7 &&
              !fixture.status(tester).isAdvancing &&
              fixture.status(tester).failureMessage != null,
          'explicit failure for the incomplete Agent catalog',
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
        final chat = chatClient(backend(chatPluginId));
        final submitted = (await chat.snapshot(session.id.value)).entries.last;
        expect(
          (submitted.role, submitted.content, submitted.runId),
          ('user', plainMarkdown(rejected), null),
          reason:
              'Chat accepted the request but never materialized it for a Run.',
        );
        expect(await readSelection(), (null, 5));
        rethrowEndpointFailure(failures);
        expect(outbound, hasLength(7));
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
      final fixture = await NormalProductFixture.create();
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
          final body = await readWorkbenchModelRequest(request);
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
          writeResponseOutput(
            request.response,
            assistantMessage('rich-request-answer', answer),
          );
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {'id': 'rich-request-run', 'model': workbenchModel},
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
          extraInstallation: () => agentInstallation,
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
        await fixture.launch(
          tester,
          prepared,
          root: root,
          modelPreference: await fixture.prepareOpenAiModel(root, server),
        );
        Finder key(String value) => find.byKey(ValueKey(value));
        Future<void> openAgents() async {
          await terminalTap(tester, key('settings-button'));
          final reload = key('settings-reload');
          await terminalUntil(
            tester,
            () =>
                reload.evaluate().isNotEmpty &&
                tester.widget<ButtonStyleButton>(reload).onPressed != null,
            'Global Settings loaded',
          );
          await selectSettingsSection(tester, 'Agents');
          final add = key('records-add-agents');
          await terminalUntil(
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
        await terminalTap(tester, key('records-add-agents'));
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
        await composerFrames(tester);
        await composerInput(tester, agentInstructions);
        await terminalTap(tester, key('record-create-agents'));
        await terminalUntil(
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
        await terminalTap(tester, find.byTooltip('Close Settings'));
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
        await tap(tester, 'New Chat Session');
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final session = currentSession(tester);
        final accessory = find.text('Local ${session.id.value}');
        expect(accessory, findsOneWidget);
        await pumpUntil(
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
        final mountedComposer = composerOwner(tester);
        await openAgents();
        await terminalTap(tester, find.text(name));
        await terminalTap(tester, key('record-edit-agents-$agentId'));
        await tester.enterText(
          key('record-input-agents-$agentId-name'),
          renamed,
        );
        await terminalTap(tester, key('record-save-agents-$agentId'));
        await terminalUntil(
          tester,
          () =>
              key('record-input-agents-$agentId-name').evaluate().isEmpty &&
              find.text(renamed).evaluate().isNotEmpty,
          'Agent Name edit acknowledged',
        );
        await terminalTap(tester, find.byTooltip('Close Settings'));
        await expectSavedAgent(renamed);
        await pumpUntil(
          tester,
          () => find.text('Agent: $renamed').evaluate().isNotEmpty,
        );
        expect(find.text('Agent: $name'), findsNothing);
        expect(currentSession(tester), same(session));
        expect(composerOwner(tester), same(mountedComposer));
        expect(accessory, findsOneWidget);
        expect(outbound, isEmpty);
        expect(fixture.runIds.values, isEmpty);
        await expectSelection();
        final chat = chatClient(
          runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == chatPluginId,
              )
              .connection!,
        );
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(tester, () => composer().evaluate().isEmpty);
        expect(accessory, findsNothing);
        expect(find.textContaining('Agent: '), findsNothing);
        await chat.setDraftRequest(session.id.value, restored);
        await openSession(tester, session.id);
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final owner = composerOwner(tester);
        final state = composerState(tester);
        expect(accessory, findsOneWidget);
        await pumpUntil(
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
        composerNative(tester).focusNode!.requestFocus();
        final offset = code.delta!.toPlainText().indexOf('1');
        state.selection = rich.Selection.single(
          path: [2],
          startOffset: offset,
          endOffset: offset + 1,
        );
        await composerFrames(tester);
        await composerInput(tester, '2');
        expect(composerOwner(tester), same(owner));
        expect(composerState(tester), same(state));
        expect(owner.snapshot()['markdown'], edited);
        expect(code.attributes['language'], 'dart');
        expect(
          code.delta!.toPlainText(),
          '  final count = 2;\n  print(count);  ',
        );
        final savedDocument = state.document.toJson();
        await pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest == edited,
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        await breadcrumb(tester, 'task-breadcrumb');
        await pumpUntil(tester, () => composer().evaluate().isEmpty);
        expect(owner.isDisposed, isTrue);
        expect((await chat.snapshot(session.id.value)).draftRequest, edited);
        await openSession(tester, session.id);
        await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
        final reopened = composerOwner(tester);
        expect(reopened, isNot(same(owner)));
        expect(currentSession(tester), same(session));
        expect(composerMarkdown(tester), edited);
        expect(composerState(tester).editable, isTrue);
        expect(composerState(tester).document.toJson(), savedDocument);
        expect(fixture.runIds.values, isEmpty);
        expect(outbound, isEmpty);
        await tap(tester, 'Send');
        await pumpUntil(
          tester,
          () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
        );
        final runId = fixture.runIds.values.single;
        final submitted = await chat.snapshot(session.id.value);
        expect(submitted.draftRequest, '');
        expect(submitted.entries.single.content, edited);
        expect(submitted.entries.single.runId, runId.value);
        expect(reopened.isDisposed, isTrue);
        final blank = composerOwner(tester);
        expect(blank, isNot(same(reopened)));
        expect(blank.snapshot()['isBlank'], isTrue);
        expect(composerMarkdown(tester), '');
        expect(composerState(tester).editable, isFalse);
        release.complete();
        await pumpUntil(
          tester,
          () =>
              chatMessageText(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing &&
              composerState(tester).editable,
        );
        rethrowEndpointFailure(failures);
        expect(composerOwner(tester), same(blank));
        expect(composerMarkdown(tester), '');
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
        await enterComposer(
          tester,
          'The empty rich editor accepts the next draft.',
        );
        await pumpUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest ==
              'The empty rich editor accepts the next draft.',
        );
        expect(composerOwner(tester), same(blank));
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
      'normal Chat imports a ${proseFirst ? 'prose-first identifier' : 'heading-first'} Markdown prompt and sends exact model input in one Run',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await NormalProductFixture.create();
        // Paste noncanonical Markdown. The expected wire text is independent
        // of the editor snapshot and the native Markdown codec.
        final clipboard = proseFirst
            ? markdownIdentifierPrompt
                  .replaceAll('**', '__')
                  .replaceAll('\n', '\r\n')
            : markdownPasteFixture;
        final markdown = proseFirst
            ? markdownIdentifierPrompt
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
            final body = await readWorkbenchModelRequest(request);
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
            writeResponseOutput(
              request.response,
              assistantMessage('clipboard-request-answer', answer),
            );
            writeResponseEvent(request.response, {
              'type': 'response.completed',
              'response': {
                'id': 'clipboard-request-run',
                'model': workbenchModel,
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
          await fixture.launch(
            tester,
            prepared,
            modelPreference: await fixture.prepareOpenAiModel(
              prepared.root,
              server,
            ),
          );
          await fixture.openTask(tester);
          await tap(tester, 'New Chat Session');
          await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
          final session = currentSession(tester);
          final runtime = fixture.runtime;
          final chat = chatClient(
            runtime.plugins.backends
                .singleWhere(
                  (backend) =>
                      backend.installation.metadata.id.value == chatPluginId,
                )
                .connection!,
          );
          final owner = composerOwner(tester);
          final state = composerState(tester);
          expect(owner.revision, 0);
          expect(composerMarkdown(tester), '');
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          composerNative(tester).focusNode!.requestFocus();
          state.selection = rich.Selection.collapsed(rich.Position(path: [0]));
          await composerFrames(tester);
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
                  channel.codec.encodeSuccessEnvelope({'text': clipboard}),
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
            await composerFrames(tester);
            expect(reads, 1);
          } finally {
            messenger.allMessagesHandler = previous;
          }

          final blocks = state.document.root.children;
          if (proseFirst) {
            expect(blocks.map((node) => node.type), [
              rich.ParagraphBlockKeys.type,
              rich.HeadingBlockKeys.type,
              rich.ParagraphBlockKeys.type,
              RichDocumentMarkdown.codeBlockType,
            ]);
            expect(
              blocks.first.delta,
              rich.Delta()
                ..insert('Inspect ')
                ..insert('read_file', attributes: {'code': true})
                ..insert(' and ')
                ..insert('stream_transport', attributes: {'code': true})
                ..insert(' with file_name.'),
            );
            expect(blocks[1].attributes['level'], 2);
            expect(blocks.last.attributes['language'], 'sh');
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
          expect(composerOwner(tester), same(owner));
          expect(composerState(tester), same(state));
          expect(owner.revision, 1);
          expect(owner.snapshot()['isBlank'], isFalse);
          expect(owner.snapshot()['error'], isNull);
          expect(owner.readOnly, isFalse);
          expect(composerMarkdown(tester), markdown);
          await pumpUntil(
            tester,
            () async =>
                (await chat.snapshot(session.id.value)).draftRequest ==
                markdown,
          );
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          expect(fixture.runIds.values, isEmpty);
          expect(outbound, isEmpty);
          await tap(tester, 'Send');
          await pumpUntil(
            tester,
            () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
          );
          rethrowEndpointFailure(failures);
          final runId = fixture.runIds.values.single;
          final accepted = await chat.snapshot(session.id.value);
          expect(accepted.draftRequest, '');
          expect(accepted.entries.single.role, 'user');
          expect(accepted.entries.single.content, markdown);
          expect(accepted.entries.single.runId, runId.value);
          expect(owner.isDisposed, isTrue);
          expect(state.isDisposed, isTrue);
          final blank = composerOwner(tester);
          expect(blank, isNot(same(owner)));
          expect(composerState(tester), isNot(same(state)));
          expect(composerMarkdown(tester), '');
          expect(composerState(tester).editable, isFalse);
          release.complete();
          await pumpUntil(
            tester,
            () =>
                chatMessageText(answer).evaluate().isNotEmpty &&
                !fixture.status(tester).isAdvancing &&
                composerState(tester).editable,
          );
          rethrowEndpointFailure(failures);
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
          composerNative(tester).focusNode!.requestFocus();
          composerState(tester).selection = rich.Selection.collapsed(
            rich.Position(path: [0]),
          );
          await composerFrames(tester);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await composerFrames(tester);
          expect(composerOwner(tester), same(blank));
          expect(composerMarkdown(tester), '');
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
}

Future<GlobalSettingsService> _globalSettings(WidgetTester tester) async {
  await terminalTap(tester, find.byKey(const ValueKey('settings-button')));
  final settings = await tester
      .widget<GlobalSettingsDialog>(find.byType(GlobalSettingsDialog))
      .service();
  await terminalTap(tester, find.byTooltip('Close Settings'));
  return settings;
}

Future<Directory> _prepareAgentInstallation(
  PreparedNormalProduct prepared,
) async {
  final agent = await Directory(
    '${prepared.directory.path}/$agentConfigurationPluginId',
  ).create();
  await compileAotSnapshot(
    dartExecutable: prepared.sdk.dart,
    workingDirectory: prepared.repositoryRoot,
    entrypoint:
        'plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart',
    artifact: File('${agent.path}/backend.aot'),
    stage: 'chat-agent-selection',
  );
  await publishAgentSelector(agent, repositoryRoot: prepared.repositoryRoot);
  return agent;
}
