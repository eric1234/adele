@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show AppExitResponse, IsolateNameServer;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/run_id_source.dart';
import 'package:adele_desktop/editor/native_code_editor.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:adele_desktop/editor/rich_document_markdown.dart';
import 'package:adele_desktop/frontend/contribution_bridge.dart';
import 'package:adele_desktop/frontend/environment_access_bridge.dart';
import 'package:adele_desktop/frontend/main_content_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/prepared_main_content_host.dart';
import 'package:adele_desktop/plugins/temporary_chatgpt_selection.dart';
import 'package:adele_desktop/terminal/environment_terminal_owner.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/inspection/inspection_host.dart';
import 'package:adele_desktop/ui/inspection/tool_activity_inspection_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:appflowy_editor/appflowy_editor.dart' as rich;
import 'package:chat_strategy_backend/chat_strategy_backend.dart'
    show chatDefaultInstructions, chatToolNarrationGuidance;
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:code_forge/code_forge.dart';
import 'package:command_tools_contract/command_tools_contract.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:xterm2/xterm.dart';

import '../../../tools/backend_artifacts.dart';
import '../../../tools/git_pty_artifact.dart';
import '../../../tools/stock_frontend_descriptors.dart';
import '../../tool/chat_frontend_compiler.dart';
import '../../tool/local_directory_project_frontend_compiler.dart';
import '../../tool/main_content_fixture.dart';
import '../../tool/main_content_frontend_compiler.dart';
import '../../tool/openai_activity_frontend_compiler.dart';
import '../../tool/source_editor_frontend_compiler.dart';
import '../../tool/task_browser_frontend_compiler.dart';
import '../../tool/terminal_frontend_compiler.dart';
import '../../tool/tool_inspection_frontend_compiler.dart';
import '../support/agent_selector_installation.dart';
import '../support/git_worktree_fixture.dart';
import '../support/markdown_paste_fixture.dart';
import '../support/session_accessory_frontend_fixture.dart';

const _gitPluginId = 'dev.adele.plugin.git';
const _agentsMdPluginId = 'dev.adele.plugin.agents-md';
const _searchPluginId = 'dev.adele.plugin.search-tools';
const _filesystemPluginId = 'dev.adele.plugin.filesystem-tools';
const _commandPluginId = 'dev.adele.plugin.command-tools';
const _policyPluginId = 'dev.adele.plugin.conservative-tool-policy';
const _openAiPluginId = 'dev.adele.openai';
const _chatPluginId = 'dev.adele.plugin.chat-strategy';
const _localDirectoryProjectPluginId =
    'dev.adele.plugin.local-directory-project';
const _taskBrowserPluginId = 'dev.adele.plugin.task-browser';
const _terminalPluginId = 'dev.adele.plugin.terminal';
const _sourceEditorPluginId = 'dev.adele.source-editor';
const _requiredToolInspections = {
  'dev.adele.plugin.filesystem-tools.read-file':
      'dev.adele.plugin.filesystem-tools.read-file-inspection',
  'dev.adele.plugin.filesystem-tools.apply-patch':
      'dev.adele.plugin.filesystem-tools.inspection',
  'dev.adele.plugin.command-tools.run-command':
      'dev.adele.plugin.command-tools.inspection',
};
const _reasoningPresentationKind = 'openai.responses.reasoning-summary.v1';
const _reasoningInspectionId = 'dev.adele.plugin.openai.activity-presentation';
const _foldingSetting = '$_sourceEditorPluginId.enable-folding';
const _reviewPluginId = 'test.review-workspace';
const _reviewLibrary = 'package:review_workspace/main.dart';
const _reviewTitle = 'Leave the review workspace?';
const _reviewMessage =
    'Your review session is still open. Leave it now?\n'
    'Context: 0; arguments: 0; active: true; pane: .';
const _sourcePath = 'lib/task_answer.dart';
const _taskText = 'const taskAnswer = "task-worktree-only";\n';
const _patchedText = 'const taskAnswer = "approved-task-value";\n';
const _agentsText = 'Inspect source before proposing an edit and validation.\n';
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
  late _PreparedProduct prepared;
  setUpAll(() async {
    try {
      prepared = await _PreparedProduct.prepare();
    } on PluginBuildFailure catch (error) {
      fail(
        '$error\n${error.diagnostic?.stdoutText}\n${error.diagnostic?.stderrText}',
      );
    }
  });

  testWidgets(
    'normal startup accepts additional unrelated frontend contributions',
    (tester) => tester.runAsync(() async {
      final fixture = await _ProductFixture.create();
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
          _filesystemPluginId,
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
          _openAiPluginId,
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
        _expectRequiredActivityPresentations(extensions);
        expect(find.text('Open Local Directory...'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }),
  );

  testWidgets(
    'normal Source Editor retains Environment documents without Chat, a model or a Run',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      await Directory('${root.path}/$_chatPluginId').delete(recursive: true);
      final runtime = fixture.runtime;
      try {
        await fixture.launch(
          tester,
          prepared,
          root: root,
          configureModel: false,
        );
        expect(runtime.plugins.catalog!.issues, isEmpty);
        final sourceInstallation = runtime.plugins.catalog!.installations
            .singleWhere(
              (entry) => entry.metadata.id.value == _sourceEditorPluginId,
            );
        expect(sourceInstallation.backendArtifactUri, isNull);
        expect(
          sourceInstallation.frontend!.artifactUri,
          File('${root.path}/$_sourceEditorPluginId/frontend.evc').uri,
        );
        expect(
          runtime.extensions.discover(orchestrationStrategyContributions),
          isEmpty,
        );
        expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
        expect(
          runtime.extensions
              .discover(mainContentContributions)
              .map((entry) => entry.id),
          [ExtensionId('$_sourceEditorPluginId.main-content')],
        );
        final sourceCommand = CommandResolver(
          runtime.extensions,
        ).resolve(CommandId('$_sourceEditorPluginId.open-source'));
        expect(sourceCommand.label, 'Open Source...');

        Future<void> expectHiddenOpenSource() async {
          expect(sourceCommand.availability, CommandAvailability.hidden);
          await _terminalTap(
            tester,
            find.byKey(const ValueKey('command-palette-button')),
          );
          expect(find.byType(CommandPalette), findsOneWidget);
          expect(find.widgetWithText(ListTile, 'Open Source...'), findsNothing);
          expect(find.text(sourceCommand.id.value), findsNothing);
          await _terminalTap(tester, find.byTooltip('Close Command Palette'));
          expect(find.byType(CommandPalette), findsNothing);
        }

        expect(fixture.shell(tester).project, isNull);
        await expectHiddenOpenSource();
        final settingsFile = File(
          '${fixture.configurationRoots.configurationRoot}/settings.toml',
        );
        var savedFolding = false;
        Future<void> openSettings() async {
          await _terminalTap(
            tester,
            find.byKey(const ValueKey('settings-button')),
          );
          await _terminalUntil(
            tester,
            () => find
                .byKey(const ValueKey('setting-input-$_foldingSetting'))
                .evaluate()
                .isNotEmpty,
            'stock folding declaration in Global Settings',
          );
          expect(find.byType(GlobalSettingsDialog), findsOneWidget);
          expect(find.text('Global Settings'), findsOneWidget);
          expect(
            tester
                .widget<Switch>(
                  find.byKey(const ValueKey('setting-input-$_foldingSetting')),
                )
                .value,
            savedFolding,
          );
        }

        await openSettings();
        expect(fixture.shell(tester).project, isNull);
        expect(find.byType(MainContentHost), findsNothing);
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        expect(find.byType(GlobalSettingsDialog), findsNothing);
        expect(await settingsFile.exists(), isFalse);

        // Canonical Sessions need a strategy identity, not Chat or a materialized Run.
        final strategyId = OrchestrationStrategyId(
          'dev.adele.fixture.source-only',
        );
        final strategy = runtime.extensions.register(
          point: orchestrationStrategyContributions,
          id: ExtensionId('dev.adele.fixture.source-only'),
          value: OrchestrationStrategyContribution(
            strategyId: strategyId,
            materialize: (_) =>
                throw StateError('Source must not start execution.'),
          ),
        );
        addTearDown(strategy.close);
        await fixture.openTask(tester);
        await expectHiddenOpenSource();
        final project = fixture.shell(tester).project!;
        final taskA = fixture.shell(tester).task!;
        final environmentA = fixture.shell(tester).environment!;
        final worktreeA = Directory(
          gitWorktreeFixturePath(project, environmentA),
        );
        const secondPath = 'lib/source_neighbor.dart';
        const secondText = 'const neighbor = "Environment A";\n';
        await File('${worktreeA.path}/$secondPath').writeAsString(secondText);
        final sessionA = runtime.lifecycle.createSession(
          taskId: taskA.id,
          strategyId: strategyId,
        );
        final siblingA = runtime.lifecycle.createSession(
          taskId: taskA.id,
          strategyId: strategyId,
        );
        for (final session in [sessionA, siblingA]) {
          expect(
            runtime.store.requireSessionAuthority(session.id).environmentId,
            environmentA.id,
          );
        }
        // Direct lifecycle creation does not notify the already-mounted Browser.
        // Re-enter through normal navigation to obtain its current snapshot.
        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalTap(tester, find.text(taskA.title));
        await _terminalTap(tester, _sessionRow(sessionA.id));
        await _terminalUntil(
          tester,
          () => sourceCommand.availability == CommandAvailability.enabled,
          'stock Source Command in the canonical Session',
        );
        expect(runtime.store.session(sessionA.id), same(sessionA));
        await _openSourceInput(tester, _sourcePath, fromPalette: true);
        final ownerA = _sourceOwner(tester, _sourcePath);
        final nativeA = _sourceNative(tester, _sourcePath);
        expect(ownerA.snapshot()['text'], _taskText);
        expect(_composer(), findsNothing);
        expect(find.byType(RunExecutionStatus), findsNothing);

        final display = DisplaySourceFileResolver(runtime.extensions);
        Future<Map<String, Object?>> show(String path) => display.display(
          path,
          select: ExtensionId('$_sourceEditorPluginId.main-content'),
        );
        final second = await show(secondPath);
        expect(second['ok'], isTrue, reason: '$second');
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 2,
          'two native Source Documents',
        );
        final ownerSecond = _sourceOwner(tester, secondPath);
        final nativeSecond = _sourceNative(tester, secondPath);
        expect(ownerSecond, isNot(same(ownerA)));
        expect(ownerSecond.snapshot()['text'], secondText);
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.home,
          control: true,
        );
        await _sourceKey(tester, ownerA, LogicalKeyboardKey.delete);
        await _sourceKey(
          tester,
          ownerSecond,
          LogicalKeyboardKey.home,
          control: true,
        );
        await _sourceKey(tester, ownerSecond, LogicalKeyboardKey.delete);
        await _sourceAction(tester, secondPath, 'Move left');

        void retainedA() {
          expect(_sourceOwner(tester, _sourcePath), same(ownerA));
          expect(_sourceOwner(tester, secondPath), same(ownerSecond));
          expect(ownerA.isDisposed, isFalse);
          expect(ownerSecond.isDisposed, isFalse);
          expect(ownerA.snapshot()['text'], _taskText.substring(1));
          expect(ownerSecond.snapshot()['text'], secondText.substring(1));
          final natives = tester
              .widgetList<CodeForge>(find.byType(CodeForge))
              .toList();
          expect(natives.map((editor) => editor.controller), [
            same(nativeSecond.controller),
            same(nativeA.controller),
          ]);
          expect(natives.map((editor) => editor.undoController), [
            same(nativeSecond.undoController),
            same(nativeA.undoController),
          ]);
          expect(fixture.runIds.values, isEmpty);
          expect(_composer(), findsNothing);
          expect(find.byType(RunExecutionStatus), findsNothing);
        }

        retainedA();
        final mainContent = find.byType(MainContentHost);
        final mainContentElement = tester.element(mainContent);
        final mainContentState = tester.state(mainContent);
        final workbenchKey = tester.widget<MainContentHost>(mainContent).key;
        final console = tester
            .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
            .controller;
        final consoleVisible = console.visible;
        final consoleSelection = console.selectedTab;
        final mounts = [
          for (final path in [_sourcePath, secondPath])
            (
              path: path,
              paneElement: tester.element(_sourcePane(path)),
              paneState: tester.state(_sourcePane(path)),
              runtime: tester
                  .widget<$StatefulWidget$bridge>(_sourcePane(path))
                  .$runtime,
              nativeElement: tester.element(
                find.descendant(
                  of: _sourcePane(path),
                  matching: find.byType(CodeForge),
                ),
              ),
              nativeState: tester.state(
                find.descendant(
                  of: _sourcePane(path),
                  matching: find.byType(CodeForge),
                ),
              ),
            ),
        ];

        void retainedAcrossSettings() {
          retainedA();
          expect(
            runtime.registry.providersFor(modelProviderCapability),
            isEmpty,
          );
          expect(tester.element(mainContent), same(mainContentElement));
          expect(tester.state(mainContent), same(mainContentState));
          expect(tester.widget<MainContentHost>(mainContent).key, workbenchKey);
          expect(_session(tester), same(sessionA));
          expect(runtime.store.session(sessionA.id), same(sessionA));
          expect(fixture.shell(tester).project, same(project));
          expect(fixture.shell(tester).task, same(taskA));
          expect(fixture.shell(tester).environment, same(environmentA));
          expect(
            tester
                .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
                .controller,
            same(console),
          );
          expect(console.session, same(sessionA));
          expect(console.visible, consoleVisible);
          expect(console.selectedTab, same(consoleSelection));
          for (final mount in mounts) {
            final pane = _sourcePane(mount.path);
            final native = find.descendant(
              of: pane,
              matching: find.byType(CodeForge),
            );
            expect(tester.element(pane), same(mount.paneElement));
            expect(tester.state(pane), same(mount.paneState));
            expect(
              tester.widget<$StatefulWidget$bridge>(pane).$runtime,
              same(mount.runtime),
            );
            expect(tester.element(native), same(mount.nativeElement));
            expect(tester.state(native), same(mount.nativeState));
            expect(tester.widget<CodeForge>(native).enableFolding, isFalse);
          }
        }

        retainedAcrossSettings();
        await openSettings();
        final settingsElement = tester.element(
          find.byType(GlobalSettingsDialog),
        );
        final settingsState = tester.state(find.byType(GlobalSettingsDialog));
        final settingsRoute = ModalRoute.of(settingsElement)!;
        retainedAcrossSettings();
        if (Platform.isLinux) {
          await _terminalTap(
            tester,
            find.byKey(const ValueKey('setting-input-$_foldingSetting')),
          );
          await _terminalTap(
            tester,
            find.byKey(const ValueKey('setting-save-$_foldingSetting')),
          );
          await _terminalUntil(
            tester,
            () async =>
                await settingsFile.exists() &&
                (await settingsFile.readAsString()).contains(
                  '"$_foldingSetting" = true',
                ),
            'Global Settings saves folding to the injected configuration root',
          );
          expect(
            find.text('Restart ADELE to apply configuration changes.'),
            findsOneWidget,
          );
          final persisted = await PreparedSettingsSnapshot.load(
            runtime.plugins.catalog!,
            roots: fixture.configurationRoots,
          );
          expect(
            persisted.read(sourceInstallation, _foldingSetting).value,
            isTrue,
          );
          savedFolding = true;
          retainedAcrossSettings();
        }
        final savedRecord = await _seedProviderRecord(fixture);
        final savedRecordBytes = await savedRecord.readAsBytes();
        await _providerRecordDraft(tester, 'Work OpenAI draft');
        await _providerRecordEditDraft(tester);
        final recordInputs = [
          for (final key in [
            'record-input-providers-display-name',
            'record-input-providers-saved-openai-display-name',
          ])
            find.descendant(
              of: find.byKey(ValueKey(key)),
              matching: find.byType(EditableText),
            ),
        ];
        final recordDrafts = [
          for (final input in recordInputs)
            (
              input: input,
              element: tester.element(input),
              state: tester.state(input),
              controller: tester.widget<EditableText>(input).controller,
              value: tester.widget<EditableText>(input).controller.value,
            ),
        ];
        expect(recordDrafts.map((draft) => draft.controller.text), [
          'Work OpenAI draft',
          'Saved OpenAI draft',
        ]);
        retainedAcrossSettings();
        await _settingsSection(tester, 'Preferences');
        retainedAcrossSettings();
        await _settingsSection(tester, 'Providers');
        for (final draft in recordDrafts) {
          expect(tester.element(draft.input), same(draft.element));
          expect(tester.state(draft.input), same(draft.state));
          expect(
            tester.widget<EditableText>(draft.input).controller,
            same(draft.controller),
          );
          expect(draft.controller.value, draft.value);
        }
        expect(
          tester.element(find.byType(GlobalSettingsDialog)),
          same(settingsElement),
        );
        expect(
          tester.state(find.byType(GlobalSettingsDialog)),
          same(settingsState),
        );
        expect(ModalRoute.of(settingsElement), same(settingsRoute));
        expect(settingsRoute.isCurrent, isTrue);
        expect(await savedRecord.readAsBytes(), savedRecordBytes);
        expect(
          await savedRecord.parent.list().map((entry) => entry.path).toList(),
          [savedRecord.path],
        );
        retainedAcrossSettings();
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        expect(find.byType(GlobalSettingsDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(await savedRecord.readAsBytes(), savedRecordBytes);
        retainedAcrossSettings();
        final repeated = await show(_sourcePath);
        expect(repeated['ok'], isTrue, reason: '$repeated');
        await tester.pump();
        retainedA();
        await _breadcrumb(tester, 'task-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Task Browser with hidden unsaved documents',
        );
        expect(ownerA.isDisposed, isFalse);
        expect(ownerSecond.isDisposed, isFalse);
        expect(find.byType(CodeForge), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        await expectHiddenOpenSource();
        await openSettings();
        expect(find.byType(MainContentHost), findsNothing);
        expect(find.byType(CodeForge), findsNothing);
        expect(ownerA.isDisposed, isFalse);
        expect(ownerSecond.isDisposed, isFalse);
        expect(ownerA.snapshot()['text'], _taskText.substring(1));
        expect(ownerSecond.snapshot()['text'], secondText.substring(1));
        expect(fixture.shell(tester).task, same(taskA));
        expect(runtime.store.session(sessionA.id), same(sessionA));
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        expect(find.byType(GlobalSettingsDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        await _terminalTap(tester, _sessionRow(siblingA.id));
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 2,
          'same Environment documents in sibling Session',
        );
        expect(_session(tester), same(siblingA));
        retainedA();
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.keyZ,
          control: true,
        );
        expect(ownerA.snapshot()['text'], _taskText);
        expect(ownerSecond.snapshot()['text'], secondText.substring(1));
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.keyY,
          control: true,
        );
        retainedA();

        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Project Browser retains Environment A owners',
        );
        await fixture.createTask(tester, 'Source Environment B');
        final taskB = fixture.shell(tester).task!;
        final environmentB = fixture.shell(tester).environment!;
        final worktreeB = Directory(
          gitWorktreeFixturePath(project, environmentB),
        );
        expect(environmentB.id, isNot(environmentA.id));
        expect(worktreeB.path, isNot(worktreeA.path));
        const textB = 'const taskAnswer = "Environment B only";\n';
        await File('${worktreeB.path}/$_sourcePath').writeAsString(textB);
        final sessionB = runtime.lifecycle.createSession(
          taskId: taskB.id,
          strategyId: strategyId,
        );
        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalTap(tester, find.text(taskB.title));
        await _terminalTap(tester, _sessionRow(sessionB.id));
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isNotEmpty,
          'Environment B workspace',
        );
        expect(find.byType(CodeForge), findsNothing);
        final openedB = await show(_sourcePath);
        expect(openedB['ok'], isTrue, reason: '$openedB');
        expect(openedB['id'], isNot(repeated['id']));
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'independent same-path Environment B document',
        );
        final ownerB = _sourceOwner(tester, _sourcePath);
        expect(ownerB, isNot(same(ownerA)));
        expect(ownerB.snapshot()['text'], textB);
        expect(_sourceNative(tester, _sourcePath).enableFolding, isFalse);
        await _sourceKey(
          tester,
          ownerB,
          LogicalKeyboardKey.home,
          control: true,
        );
        await _sourceKey(tester, ownerB, LogicalKeyboardKey.delete);
        expect(ownerB.snapshot()['text'], textB.substring(1));
        expect(ownerA.snapshot()['text'], _taskText.substring(1));

        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Browser before returning to A',
        );
        await _terminalTap(tester, find.text(taskA.title));
        await _terminalTap(tester, _sessionRow(sessionA.id));
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 2,
          'Environment A documents after visiting B',
        );
        retainedA();
        await _sourceKey(
          tester,
          ownerSecond,
          LogicalKeyboardKey.keyZ,
          control: true,
        );
        expect(ownerSecond.snapshot()['text'], secondText);
        await _sourceKey(
          tester,
          ownerSecond,
          LogicalKeyboardKey.keyY,
          control: true,
        );
        retainedA();
        await _sourceAction(tester, _sourcePath, 'Save');
        await _terminalUntil(
          tester,
          () async =>
              await File('${worktreeA.path}/$_sourcePath').readAsString() ==
              _taskText.substring(1),
          'Save updates original Environment A worktree',
        );
        expect(
          await File('${fixture.source.path}/$_sourcePath').readAsString(),
          _taskText,
        );
        expect(
          await File('${worktreeB.path}/$_sourcePath').readAsString(),
          textB,
        );
        expect(
          await File('${worktreeA.path}/$secondPath').readAsString(),
          secondText,
        );
        expect(ownerB.snapshot()['text'], textB.substring(1));

        // A fresh local edit keeps the previous opaque provider revision. An
        // external writer wins; Save must not silently overwrite or retry it.
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.home,
          control: true,
        );
        await _sourceKey(tester, ownerA, LogicalKeyboardKey.delete);
        const external = 'const taskAnswer = "external writer wins";\n';
        await File('${worktreeA.path}/$_sourcePath').writeAsString(external);
        await _sourceAction(tester, _sourcePath, 'Save');
        await _terminalUntil(
          tester,
          () => find.text('Save conflict').evaluate().isNotEmpty,
          'stale revision conflict',
        );
        expect(find.textContaining('revision_conflict:'), findsOneWidget);
        expect(ownerA.snapshot()['text'], _taskText.substring(2));
        expect(
          await File('${worktreeA.path}/$_sourcePath').readAsString(),
          external,
        );
        expect(
          await File('${worktreeB.path}/$_sourcePath').readAsString(),
          textB,
        );
        expect(await _git(fixture.source, ['diff', '--binary', 'HEAD']), '');

        await _sourceAction(tester, _sourcePath, 'Close');
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes to $_sourcePath and close this Source Document? '
          'Reopen the path to read the current file.',
        );
        await _terminalTap(tester, find.widgetWithText(TextButton, 'Cancel'));
        expect(_sourceOwner(tester, _sourcePath), same(ownerA));
        expect(ownerA.isDisposed, isFalse);
        expect(ownerA.snapshot()['text'], _taskText.substring(2));
        await _sourceAction(tester, _sourcePath, 'Close');
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes to $_sourcePath and close this Source Document? '
          'Reopen the path to read the current file.',
        );
        await _terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await _terminalUntil(
          tester,
          () => ownerA.isDisposed,
          'Discard releases only the closed Source owner',
        );
        expect(ownerSecond.isDisposed, isFalse);
        expect(ownerB.isDisposed, isFalse);
        expect(
          await File('${worktreeA.path}/$_sourcePath').readAsString(),
          external,
        );
        await _sourceAction(tester, secondPath, 'Close');
        await _terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().isEmpty,
          'all Environment A panes closed',
        );
        expect(ownerSecond.isDisposed, isTrue);
        expect(
          find.widgetWithText(TextButton, 'Open Source...'),
          findsOneWidget,
        );
        await _openSourceInput(tester, _sourcePath);
        final reopened = _sourceOwner(tester, _sourcePath);
        expect(reopened, isNot(same(ownerA)));
        expect(reopened.snapshot()['text'], external);
        expect(_sourceNative(tester, _sourcePath).enableFolding, isFalse);
        await _sourceAction(tester, _sourcePath, 'Close');
        await _terminalUntil(
          tester,
          () => reopened.isDisposed,
          'clean close after explicit reopen',
        );
        expect(find.byType(AlertDialog), findsNothing);

        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Browser before closing B',
        );
        await _terminalTap(tester, find.text(taskB.title));
        await _terminalTap(tester, _sessionRow(sessionB.id));
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'retained B document',
        );
        expect(_sourceOwner(tester, _sourcePath), same(ownerB));
        expect(ownerB.snapshot()['text'], textB.substring(1));
        await _sourceAction(tester, _sourcePath, 'Close');
        await _terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await _terminalUntil(
          tester,
          () => ownerB.isDisposed,
          'B discarded independently',
        );
        // No document or pane runtime remains in either Environment. The
        // contribution action must still be able to create a fresh document.
        expect(find.byType(CodeForge), findsNothing);
        await _openSourceInput(tester, _sourcePath);
        final freshB = _sourceOwner(tester, _sourcePath);
        expect(freshB, isNot(same(ownerB)));
        expect(freshB.snapshot()['text'], textB);
        await _sourceAction(tester, _sourcePath, 'Close');
        await _terminalUntil(
          tester,
          () => freshB.isDisposed,
          'fresh document closes after all-closed action reuse',
        );
        for (final session in [sessionA, siblingA, sessionB]) {
          expect(runtime.store.runsForSession(session.id), isEmpty);
          expect(
            runtime.lifecycle.runActivitiesForSession(session.id),
            isEmpty,
          );
        }
        expect(fixture.runIds.values, isEmpty);
        expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
        expect(find.text('Frontend unavailable.'), findsNothing);
        expect(tester.takeException(), isNull);
        expect(
          await tester.binding.handleRequestAppExit(),
          AppExitResponse.exit,
        );
      } finally {
        // Failed assertions must not leave an unsaved-document dialog blocking
        // the fixture's ordinary teardown. Forced disposal also drains backends.
        await tester.pumpWidget(const SizedBox.shrink());
        await runtime.close();
      }
    }),
  );

  testWidgets(
    'normal Source Editor and generic Review exit Cancel retain hidden documents and the active Run',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      await prepared.installReview(root);
      final release = Completer<void>();
      final outbound = <Map<String, Object?>>[];
      final errors = <(Object, StackTrace)>[];
      const prompt =
          'Keep this Run alive while a hidden Source Document cancels exit.';
      const answer = 'The original Run survived the cancelled exit.';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, Object?>;
          outbound.add(body);
          expect(body['input'], [_userInput(prompt)]);
          await release.future;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          _output(request.response, _message('source-exit-answer', answer));
          _sse(request.response, {
            'type': 'response.completed',
            'response': {'id': 'source-exit-run', 'model': 'gpt-6-astra'},
          });
        } on Object catch (error, stack) {
          errors.add((error, stack));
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
        await fixture.openTask(tester);
        final task = fixture.shell(tester).task!;
        final environmentA = fixture.shell(tester).environment!;
        final worktreeA = Directory(
          gitWorktreeFixturePath(fixture.shell(tester).project!, environmentA),
        );
        await _tap(tester, 'New Chat Session');
        await _send(tester, prompt);
        await _terminalUntil(
          tester,
          () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
          'gated local Run before Source editing',
        );
        final session = _session(tester);
        final review = runtime.plugins.catalog!.installations.singleWhere(
          (entry) => entry.metadata.id.value == _reviewPluginId,
        );
        expect(review.backendArtifactUri, isNull);
        final descriptor = review.frontend!.presentations
            .whereType<PreparedMainContentPresentation>()
            .single;
        expect(descriptor.retainedData, isFalse);
        expect(descriptor.nativeCodeEditor, isFalse);
        expect(descriptor.environmentTextFiles, isFalse);
        await _reviewProbe(tester, session, environmentA.id);
        final runId = fixture.runIds.values.single;
        final connection = runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == _chatPluginId,
            )
            .connection!;
        final chat = _chatClient(connection);
        final opened = await DisplaySourceFileResolver(runtime.extensions)
            .display(
              _sourcePath,
              select: ExtensionId('$_sourceEditorPluginId.main-content'),
            );
        expect(opened['ok'], isTrue, reason: '$opened');
        await _terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'Source beside running Chat',
        );
        final owner = _sourceOwner(tester, _sourcePath);
        final native = _sourceNative(tester, _sourcePath);
        await _sourceKey(tester, owner, LogicalKeyboardKey.home, control: true);
        await _sourceKey(tester, owner, LogicalKeyboardKey.delete);
        expect(owner.snapshot()['text'], _taskText.substring(1));
        await _breadcrumb(tester, 'task-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Browser hides dirty Source and advancing Chat',
        );
        expect(find.byType(CodeForge), findsNothing);
        expect(find.byType(RunExecutionStatus), findsNothing);
        expect(owner.isDisposed, isFalse);

        final settingsFile = File(
          '${fixture.configurationRoots.configurationRoot}/settings.toml',
        );
        final settings = find.byType(GlobalSettingsDialog);
        final search = find.byKey(
          const ValueKey('settings-search'),
          skipOffstage: false,
        );
        final folding = find.byKey(
          const ValueKey('setting-input-$_foldingSetting'),
          skipOffstage: false,
        );
        Future<void> openSettings() async {
          await _terminalTap(
            tester,
            find.byKey(const ValueKey('settings-button')),
          );
          await _terminalUntil(
            tester,
            () => folding.evaluate().isNotEmpty,
            'Settings loads the real Source folding declaration',
          );
          expect(tester.widget<Switch>(folding).value, isFalse);
        }

        await openSettings();
        await tester.enterText(search, 'folding');
        await _terminalTap(tester, folding);
        final settingsElement = tester.element(settings);
        final settingsState = tester.state(settings);
        final settingsRoute = ModalRoute.of(settingsElement)!;
        final searchInput = find.descendant(
          of: search,
          matching: find.byType(EditableText, skipOffstage: false),
          skipOffstage: false,
        );
        final searchElement = tester.element(searchInput);
        final searchState = tester.state<EditableTextState>(searchInput);
        final searchController = tester
            .widget<EditableText>(searchInput)
            .controller;
        final searchValue = searchController.value;
        final foldingElement = tester.element(folding);
        final savedRecord = await _seedProviderRecord(fixture);
        final savedRecordBytes = await savedRecord.readAsBytes();
        await _providerRecordDraft(tester, 'Work OpenAI draft');
        await _providerRecordEditDraft(tester);
        final recordInputs = [
          for (final key in [
            'record-input-providers-display-name',
            'record-input-providers-saved-openai-display-name',
          ])
            find.descendant(
              of: find.byKey(ValueKey(key), skipOffstage: false),
              matching: find.byType(EditableText, skipOffstage: false),
              skipOffstage: false,
            ),
        ];
        final recordDrafts = [
          for (final input in recordInputs)
            (
              input: input,
              element: tester.element(input),
              state: tester.state(input),
              controller: tester.widget<EditableText>(input).controller,
              value: tester.widget<EditableText>(input).controller.value,
            ),
        ];
        expect(recordDrafts.map((draft) => draft.controller.text), [
          'Work OpenAI draft',
          'Saved OpenAI draft',
        ]);
        const settingsWorkerName = 'dev.adele.global-settings-owner';
        final settingsWorker = IsolateNameServer.lookupPortByName(
          settingsWorkerName,
        );
        expect(settingsWorker, isNotNull);

        Future<void> expectUnchangedSettings() async {
          expect(await settingsFile.exists(), isFalse);
          expect(await savedRecord.readAsBytes(), savedRecordBytes);
          expect(
            await savedRecord.parent.list().map((entry) => entry.path).toList(),
            [savedRecord.path],
          );
        }

        await expectUnchangedSettings();

        void expectRetainedSettings() {
          expect(settingsElement.mounted, isTrue);
          expect(settingsState.mounted, isTrue);
          expect(tester.element(settings), same(settingsElement));
          expect(tester.state(settings), same(settingsState));
          expect(ModalRoute.of(settingsElement), same(settingsRoute));
          expect(settingsRoute.isActive, isTrue);
          expect(tester.element(searchInput), same(searchElement));
          expect(tester.state(searchInput), same(searchState));
          expect(
            tester.widget<EditableText>(searchInput).controller,
            same(searchController),
          );
          expect(searchController.value, searchValue);
          expect(tester.element(folding), same(foldingElement));
          expect(tester.widget<Switch>(folding).value, isTrue);
          expect(
            find.byKey(const ValueKey('record-create-providers')),
            findsOneWidget,
          );
          for (final draft in recordDrafts) {
            expect(tester.element(draft.input), same(draft.element));
            expect(tester.state(draft.input), same(draft.state));
            expect(
              tester.widget<EditableText>(draft.input).controller,
              same(draft.controller),
            );
            expect(draft.controller.value, draft.value);
          }
          expect(
            IsolateNameServer.lookupPortByName(settingsWorkerName),
            settingsWorker,
          );
        }

        final exiting = tester.binding.handleRequestAppExit();
        await _terminalUntil(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
          'exit inspects hidden unsaved Source',
        );
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes in 1 Source Document(s) and exit?\n$_sourcePath (${environmentA.id.value})',
        );
        expect(find.text('Exit with active work?'), findsNothing);
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isFalse);
        expect(connection.isClosed, isFalse);
        expect(runtime.store.runRecord(runId), isNull);
        await _terminalTap(
          tester,
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(TextButton, 'Cancel'),
          ),
        );
        expect(
          await exiting.timeout(const Duration(seconds: 15)),
          AppExitResponse.cancel,
        );
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isTrue);
        await expectUnchangedSettings();
        expect(runtime.plugins.state, ApplicationPluginState.ready);
        expect(connection.isClosed, isFalse);
        expect(owner.isDisposed, isFalse);
        expect(owner.snapshot()['text'], _taskText.substring(1));
        expect(runtime.store.session(session.id), same(session));
        expect(runtime.store.runRecord(runId), isNull);
        expect(
          (await chat.snapshot(session.id.value)).entries.single.runId,
          runId.value,
        );
        expect(outbound, hasLength(1));
        expect(fixture.runIds.values, [runId]);
        expect(fixture.shell(tester).sessionPresented, isFalse);

        // Source acceptance is advice only: a later, unrelated participant can
        // still cancel without destroying Source data or revoking the app.
        final reviewCancelledExit = tester.binding.handleRequestAppExit();
        await _terminalUntil(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
          'Source advice before Review exit participation',
        );
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes in 1 Source Document(s) and exit?\n$_sourcePath (${environmentA.id.value})',
        );
        await _terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await _terminalUntil(
          tester,
          () => find.text(_reviewTitle).evaluate().isNotEmpty,
          'Review-owned confirmation after accepted Source advice',
        );
        _expectReviewConfirmation();
        expect(find.text('Exit with active work?'), findsNothing);
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isFalse);
        await _terminalTap(
          tester,
          find.widgetWithText(TextButton, 'Keep reviewing'),
        );
        expect(await reviewCancelledExit, AppExitResponse.cancel);
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isTrue);
        await expectUnchangedSettings();
        expect(runtime.plugins.state, ApplicationPluginState.ready);
        expect(connection.isClosed, isFalse);
        expect(owner.isDisposed, isFalse);
        expect(owner.snapshot()['text'], _taskText.substring(1));
        expect(runtime.store.runRecord(runId), isNull);

        // Cancellation leaves the original Settings editors usable, not restored
        // from persisted values in a replacement dialog.
        final newName = find.byKey(
          const ValueKey('record-input-providers-display-name'),
        );
        await tester.enterText(newName, 'Still editable after exit Cancel');
        await tester.enterText(newName, 'Work OpenAI draft');
        final existingName = find.byKey(
          const ValueKey('record-input-providers-saved-openai-display-name'),
        );
        await tester.enterText(
          existingName,
          'Still editable after exit Cancel',
        );
        await tester.enterText(existingName, 'Saved OpenAI draft');
        await _settingsSection(tester, 'Preferences');
        await tester.enterText(search, 'Source');
        await _terminalTap(tester, folding);
        expect(tester.widget<Switch>(folding).value, isFalse);
        await tester.enterText(search, 'folding');
        await _terminalTap(tester, folding);
        await _settingsSection(tester, 'Providers');
        expectRetainedSettings();
        await expectUnchangedSettings();
        await _terminalTap(tester, find.byTooltip('Close Settings'));
        expect(settingsElement.mounted, isFalse);

        await _terminalTap(tester, _sessionRow(session.id));
        await _terminalUntil(
          tester,
          () =>
              find.byType(CodeForge).evaluate().length == 1 &&
              _composer().evaluate().isNotEmpty,
          'usable app returns to original owners after cancelled exit',
        );
        expect(_session(tester), same(session));
        expect(_sourceOwner(tester, _sourcePath), same(owner));
        expect(
          _sourceNative(tester, _sourcePath).controller,
          same(native.controller),
        );
        expect(
          _sourceNative(tester, _sourcePath).undoController,
          same(native.undoController),
        );
        expect(fixture.status(tester).isAdvancing, isTrue);
        await _reviewProbe(tester, session, environmentA.id);
        await _sourceKey(tester, owner, LogicalKeyboardKey.keyZ, control: true);
        expect(owner.snapshot()['text'], _taskText);
        await _sourceKey(tester, owner, LogicalKeyboardKey.keyY, control: true);
        expect(owner.snapshot()['text'], _taskText.substring(1));
        release.complete();
        await _terminalUntil(
          tester,
          () =>
              find.text(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing,
          'same accepted Run completes after cancelled exit',
        );
        _rethrowEndpointFailure(errors);
        expect(
          runtime.store.runRecord(runId)!.state,
          RunTerminalState.completed,
        );
        expect(fixture.runIds.values, [runId]);
        expect(outbound, hasLength(1));
        const draft = 'Chat remains editable after cancelling exit.';
        await _enterComposer(tester, draft);
        await _terminalUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest == draft,
          'Chat draft service remains usable',
        );
        await _sourceAction(tester, _sourcePath, 'Save');
        await _terminalUntil(
          tester,
          () async =>
              await File('${worktreeA.path}/$_sourcePath').readAsString() ==
              _taskText.substring(1),
          'Source Save remains usable after cancelling exit',
        );
        expect(
          await File('${fixture.source.path}/$_sourcePath').readAsString(),
          _taskText,
        );
        await _sourceAction(tester, _sourcePath, 'Close');
        await _terminalUntil(
          tester,
          () => owner.isDisposed,
          'saved Source closes without confirmation',
        );
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
        await openSettings();
        await tester.enterText(search, 'folding');
        await _terminalTap(tester, folding);
        await _providerRecordDraft(tester, 'Work OpenAI draft');
        expect(
          tester.widget<TextField>(newName).controller,
          isNot(same(recordDrafts.first.controller)),
        );
        await _providerRecordEditDraft(tester);
        final acceptedRecordController = tester
            .widget<TextField>(existingName)
            .controller!;
        final acceptedSettingsElement = tester.element(settings);
        final acceptedSettingsState = tester.state(settings);
        final acceptedSettingsRoute = ModalRoute.of(acceptedSettingsElement)!;
        final acceptedExit = tester.binding.handleRequestAppExit();
        await _terminalUntil(
          tester,
          () => find.text(_reviewTitle).evaluate().isNotEmpty,
          'Review confirmation remains retryable',
        );
        _expectReviewConfirmation();
        expect(tester.element(settings), same(acceptedSettingsElement));
        expect(tester.state(settings), same(acceptedSettingsState));
        expect(acceptedSettingsRoute.isActive, isTrue);
        expect(acceptedSettingsRoute.isCurrent, isFalse);
        expect(tester.widget<Switch>(folding).value, isTrue);
        expect(
          tester.widget<TextField>(existingName).controller,
          same(acceptedRecordController),
        );
        expect(acceptedRecordController.text, 'Saved OpenAI draft');
        await expectUnchangedSettings();
        await _terminalTap(
          tester,
          find.widgetWithText(TextButton, 'Leave review'),
        );
        expect(await acceptedExit, AppExitResponse.exit);
        await tester.pump();
        expect(settings, findsNothing);
        expect(acceptedSettingsElement.mounted, isFalse);
        expect(acceptedSettingsState.mounted, isFalse);
        expect(acceptedSettingsRoute.isActive, isFalse);
        expect(IsolateNameServer.lookupPortByName(settingsWorkerName), isNull);
        await expectUnchangedSettings();
        expect(connection.isClosed, isTrue);
        await tester.pumpWidget(const SizedBox.shrink());

        // Restore the same canonical Session without any Environment provider.
        // Identity-only initialization/view/probe must not materialize it.
        await Directory('${root.path}/$_gitPluginId').delete(recursive: true);
        final ids = _NoReopenIds();
        final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
        addTearDown(fresh.close);
        try {
          await fixture.launch(
            tester,
            prepared,
            root: root,
            usingRuntime: fresh,
            usingRunIds: ids,
            configureModel: false,
          );
          expect(
            fresh.registry.providersFor(environmentProviderCapability),
            isEmpty,
          );
          await _tap(tester, 'Open Local Directory...');
          await _pumpUntil(tester, () => fixture.shell(tester).project != null);
          final restored = fresh.store.session(session.id)!;
          expect(
            fresh.store.requireSessionAuthority(restored.id).environmentId,
            environmentA.id,
          );
          await _terminalTap(tester, find.text(task.title));
          await _terminalTap(tester, _sessionRow(restored.id));
          await _reviewProbe(tester, restored, environmentA.id);
          expect(
            fresh.lifecycle.environmentRuntime.currentMaterialization(
              environmentA.id,
            ),
            isNull,
          );
          expect(find.byType(CodeForge), findsNothing);
          expect(ids.calls, 0);
          expect(fresh.store.runsForSession(restored.id).single.id, runId);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await fresh.close();
        }
      } finally {
        if (!release.isCompleted) release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await runtime.close();
      }
    }),
  );

  for (final cleanupFailure in [false, true]) {
    testWidgets(
      cleanupFailure
          ? 'normal navigation completes after a contributed pane cleanup failure'
          : 'normal catalog editor panes preserve the stock Chat draft and active Run',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1800, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await _ProductFixture.create();
        final root = await prepared.copyInstallations(fixture.directory);
        await installMainContentFixture(
          installationRoot: root,
          artifact: await prepared.mainContentFixture(),
        );
        final resources = MainContentFixtureResources();
        addTearDown(resources.dispose);
        final cleanupError = StateError('fixture editor A release failed');
        final cleanupStack = StackTrace.fromString(
          'fixture editor A release stack',
        );
        final released = <String>[];
        final accesses = <bool Function()>[];
        var failRelease = false;
        final mainContentHost = cleanupFailure
            ? PreparedMainContentHost(
                createBinding:
                    ({
                      required installation,
                      required descriptor,
                      required session,
                      required paneId,
                    }) {
                      final binding = resources.host.createBinding!(
                        installation: installation,
                        descriptor: descriptor,
                        session: session,
                        paneId: paneId,
                      );
                      if (binding == null) return null;
                      return PreparedMainContentPaneBinding(
                        ready: binding.ready,
                        requestFocus: binding.requestFocus,
                        createBridge: (isActive) {
                          accesses.add(isActive);
                          return binding.createBridge(isActive);
                        },
                        release: () {
                          released.add(paneId);
                          binding.release?.call();
                          if (failRelease && paneId == 'editor-a') {
                            failRelease = false;
                            Error.throwWithStackTrace(
                              cleanupError,
                              cleanupStack,
                            );
                          }
                        },
                      );
                    },
              )
            : resources.host;
        final releaseResponse = Completer<void>();
        final outbound = <Map<String, Object?>>[];
        final endpointFailures = <(Object, StackTrace)>[];
        const draft = '  Retain this exact draft\twhile editor panes change.  ';
        const answer = 'The original Chat Run completed without replacement.';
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
              (body['input']! as List).where((item) => item['role'] == 'user'),
              [_userInput(draft)],
            );
            await releaseResponse.future;
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            _output(request.response, _message('main-content-answer', answer));
            _sse(request.response, {
              'type': 'response.completed',
              'response': {'id': 'main-content-run', 'model': 'gpt-6-astra'},
            });
          } on Object catch (error, stack) {
            endpointFailures.add((error, stack));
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
            root: root,
            endpoint: server,
            mainContentHost: mainContentHost,
          );
          final runtime = fixture.runtime;
          expect(runtime.plugins.catalog!.issues, isEmpty);
          final installation = runtime.plugins.catalog!.installations
              .singleWhere(
                (entry) =>
                    entry.metadata.id.value == mainContentFixturePluginId,
              );
          expect(installation.backendArtifactUri, isNull);
          await _terminalUntil(
            tester,
            () => runtime.extensions
                .discover(mainContentContributions)
                .any(
                  (entry) =>
                      entry.id == mainContentFixtureDescriptor.extensionId,
                ),
            'synthetic catalog contribution activation',
          );
          expect(
            runtime.extensions
                .discover(mainContentContributions)
                .map((entry) => entry.id),
            unorderedEquals([
              ExtensionId('$_chatPluginId.presentation'),
              ExtensionId('$_sourceEditorPluginId.main-content'),
              mainContentFixtureDescriptor.extensionId,
            ]),
          );
          expect(resources.editors, isEmpty);
          await fixture.openTask(tester);
          await _terminalTap(tester, find.text('New Chat Session'));
          await _terminalUntil(
            tester,
            () =>
                _composer().evaluate().isNotEmpty &&
                find.byType(CodeForge).evaluate().length == 1,
            'stock Chat and initialized prepared editor A',
          );
          final session = _session(tester);
          final chat = _chatClient(
            runtime.plugins.backends
                .singleWhere(
                  (backend) =>
                      backend.installation.metadata.id.value == _chatPluginId,
                )
                .connection!,
          );
          final chatView = _chatView();
          final chatElement = tester.element(chatView);
          final chatWidget = tester.widget<$StatefulWidget$bridge>(chatView);
          final chatState = tester.state(chatView);
          final chatRuntime = chatWidget.$runtime;
          var composerOwner = _composerOwner(tester);
          var composerState = _composerState(tester);
          final editorA = resources.editor(session.id, 'editor-a')!;
          final nativeA = tester.widget<CodeForge>(find.byType(CodeForge));
          final editorElementA = tester.element(find.byType(CodeForge));

          void retainedChat() {
            expect(_session(tester), same(session));
            expect(runtime.store.session(session.id), same(session));
            expect(tester.element(chatView), same(chatElement));
            expect(tester.widget(chatView), same(chatWidget));
            expect(tester.state(chatView), same(chatState));
            expect(
              tester.widget<$StatefulWidget$bridge>(chatView).$runtime,
              same(chatRuntime),
            );
            expect(_composerOwner(tester), same(composerOwner));
            expect(_composerState(tester), same(composerState));
            expect(composerOwner.isDisposed, isFalse);
            expect(resources.editor(session.id, 'editor-a'), same(editorA));
            expect(editorA.isDisposed, isFalse);
            final a = find.byWidgetPredicate(
              (widget) =>
                  widget is CodeForge &&
                  identical(widget.controller, nativeA.controller),
            );
            expect(tester.element(a), same(editorElementA));
          }

          Future<void> action(String label) async {
            await _terminalTap(tester, find.widgetWithText(TextButton, label));
            retainedChat();
          }

          Future<void> edit(String label) async {
            await action(label);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.home);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await tester.pump();
            // Ordinary native editing, not an interpreted text-mutation backdoor.
            await tester.sendKeyEvent(LogicalKeyboardKey.delete);
            await tester.pump();
          }

          await _enterComposer(tester, draft);
          await _terminalUntil(
            tester,
            () async =>
                (await chat.snapshot(session.id.value)).draftRequest ==
                _plainMarkdown(draft),
            'exact backend draft save',
          );
          await action('Open B');
          await _terminalUntil(
            tester,
            () => find.byType(CodeForge).evaluate().length == 2,
            'prepared editor B',
          );
          final editorB = resources.editor(session.id, 'editor-b')!;
          expect(editorB, isNot(same(editorA)));
          final nativeB = tester
              .widgetList<CodeForge>(find.byType(CodeForge))
              .singleWhere(
                (widget) => !identical(widget.controller, nativeA.controller),
              );
          final editorElementB = tester.element(
            find.byWidgetPredicate(
              (widget) =>
                  widget is CodeForge &&
                  identical(widget.controller, nativeB.controller),
            ),
          );
          await action('Rename B');
          expect(find.text('Renamed B'), findsOneWidget);
          await action('Reverse editors');
          expect(
            tester.getTopLeft(find.text('Renamed B')).dx,
            lessThan(tester.getTopLeft(find.text('Editor A')).dx),
          );
          await edit('Focus A');
          expect(editorB.snapshot()['text'], mainContentFixtureTextB);
          await edit('Focus B');
          expect(
            editorA.snapshot()['text'],
            mainContentFixtureTextA.substring(1),
          );
          expect(
            editorB.snapshot()['text'],
            mainContentFixtureTextB.substring(1),
          );
          expect(
            tester.element(
              find.byWidgetPredicate(
                (widget) =>
                    widget is CodeForge &&
                    identical(widget.controller, nativeB.controller),
              ),
            ),
            same(editorElementB),
          );
          // Existing B is focused, not replaced or retitled.
          await action('Open B');
          expect(resources.editor(session.id, 'editor-b'), same(editorB));
          expect(find.text('Renamed B'), findsOneWidget);
          await action('Focus A');
          await action('Remove B');
          expect(editorB.isDisposed, isTrue);
          expect(resources.editor(session.id, 'editor-b'), isNull);
          retainedChat();
          expect(_composerMarkdown(tester), _plainMarkdown(draft));
          expect(
            (await chat.snapshot(session.id.value)).draftRequest,
            _plainMarkdown(draft),
          );
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          expect(fixture.runIds.values, isEmpty);
          expect(outbound, isEmpty);

          await _terminalTap(tester, find.widgetWithText(TextButton, 'Send'));
          await _terminalUntil(
            tester,
            () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
            'original gated Responses invocation',
          );
          final runId = fixture.runIds.values.single;
          final submitted = await chat.snapshot(session.id.value);
          expect(submitted.entries.single.content, _plainMarkdown(draft));
          expect(submitted.entries.single.runId, runId.value);
          expect(runtime.store.runRecord(runId), isNull);
          expect(composerOwner.isDisposed, isTrue);
          expect(_composerOwner(tester), isNot(same(composerOwner)));
          expect(_composerState(tester), isNot(same(composerState)));
          composerOwner = _composerOwner(tester);
          composerState = _composerState(tester);
          await action('Open B');
          await _terminalUntil(
            tester,
            () => find.byType(CodeForge).evaluate().length == 2,
            'fresh B during active Run',
          );
          final reopenedB = resources.editor(session.id, 'editor-b')!;
          expect(reopenedB, isNot(same(editorB)));
          expect(reopenedB.snapshot()['text'], mainContentFixtureTextB);
          await action('Rename B');
          await action('Reverse editors');
          await edit('Focus B');
          await action('Focus A');
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(editorA.snapshot()['text'], mainContentFixtureTextA);
          expect(
            reopenedB.snapshot()['text'],
            mainContentFixtureTextB.substring(1),
          );
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await action('Remove B');
          retainedChat();
          final stillRunning = await chat.snapshot(session.id.value);
          expect(stillRunning.entries.single.id, submitted.entries.single.id);
          expect(stillRunning.entries.single.runId, runId.value);
          expect(runtime.store.runRecord(runId), isNull);
          expect(fixture.runIds.values, [runId]);
          expect(fixture.status(tester).isAdvancing, isTrue);
          expect(fixture.status(tester).failureMessage, isNull);
          expect(outbound, hasLength(1));
          expect(_composerMarkdown(tester), '');
          expect((await chat.snapshot(session.id.value)).draftRequest, '');
          expect(
            editorA.snapshot()['text'],
            mainContentFixtureTextA.substring(1),
          );

          if (cleanupFailure) {
            await action('Open B');
            await _terminalUntil(
              tester,
              () => find.byType(CodeForge).evaluate().length == 2,
              'second pane before failing departure',
            );
            final departingB = resources.editor(session.id, 'editor-b')!;
            final oldAccesses = accesses.toList();
            final releasedBefore = released.length;
            final oldRename = tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Rename B'))
                .onPressed!;
            final diagnostics = <FlutterErrorDetails>[];
            final originalOnError = FlutterError.onError;
            FlutterError.onError = (details) {
              if (identical(details.exception, cleanupError)) {
                diagnostics.add(details);
              } else {
                originalOnError?.call(details);
              }
            };
            try {
              failRelease = true;
              await _terminalTap(
                tester,
                find.byKey(const ValueKey('task-breadcrumb')),
              );
              await _terminalUntil(
                tester,
                () =>
                    find.byType(MainContentHost).evaluate().isEmpty &&
                    find.text('New Chat Session').evaluate().isNotEmpty,
                'usable Task Browser after accepted departure cleanup fails',
              );
            } finally {
              FlutterError.onError = originalOnError;
            }
            final shell = tester.widget<AdeleShell>(find.byType(AdeleShell));
            expect(shell.sessionPresented, isFalse);
            expect(shell.sessionContent, isNull);
            expect(shell.inspection, isNull);
            expect(shell.console, isNull);
            expect(
              find.text(
                'Left the Session, but some presentation resources could not be released.',
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining('Save pending changes and try again'),
              findsNothing,
            );
            expect(diagnostics, hasLength(1));
            expect(diagnostics.single.exception, same(cleanupError));
            expect(
              diagnostics.single.stack.toString(),
              cleanupStack.toString(),
            );
            expect(released.sublist(releasedBefore), ['editor-a', 'editor-b']);
            expect(oldAccesses.every((isActive) => !isActive()), isTrue);
            expect(editorA.isDisposed, isTrue);
            expect(departingB.isDisposed, isTrue);
            expect(resources.editors, isEmpty);
            expect(runtime.store.session(session.id), same(session));
            expect(runtime.store.runRecord(runId), isNull);
            expect(fixture.runIds.values, [runId]);
            expect(outbound, hasLength(1));

            // A deliberate return obtains fresh views of the original running owner.
            await _terminalTap(tester, find.text('Open'));
            await _terminalUntil(
              tester,
              () =>
                  _composer().evaluate().isNotEmpty &&
                  find.byType(CodeForge).evaluate().length == 1,
              'fresh Chat and editor access on return',
            );
            expect(_session(tester), same(session));
            expect(tester.state(_chatView()), isNot(same(chatState)));
            expect(
              resources.editor(session.id, 'editor-a'),
              isNot(same(editorA)),
            );
            expect(fixture.status(tester).isAdvancing, isTrue);
            expect(oldAccesses.every((isActive) => !isActive()), isTrue);
            await _terminalTap(
              tester,
              find.widgetWithText(TextButton, 'Open B'),
            );
            await _terminalUntil(
              tester,
              () => find.byType(CodeForge).evaluate().length == 2,
              'fresh second editor on return',
            );
            expect(oldRename, returnsNormally);
            expect(find.text('Editor B'), findsOneWidget);
            expect(find.text('Renamed B'), findsNothing);
            expect(released.length, releasedBefore + 2);
            expect(fixture.runIds.values, [runId]);
            expect(outbound, hasLength(1));
          }

          releaseResponse.complete();
          await _terminalUntil(
            tester,
            () =>
                find.text(answer).evaluate().isNotEmpty &&
                !fixture.status(tester).isAdvancing,
            'original Chat Run completion',
          );
          _rethrowEndpointFailure(endpointFailures);
          if (!cleanupFailure) retainedChat();
          expect(
            runtime.store.runRecord(runId)!.state,
            RunTerminalState.completed,
          );
          expect(fixture.runIds.values, [runId]);
          expect(outbound, hasLength(1));
          final snapshot = await chat.snapshot(session.id.value);
          expect(snapshot.entries.map((entry) => (entry.role, entry.content)), [
            ('user', _plainMarkdown(draft)),
            ('assistant', answer),
          ]);
          expect(snapshot.entries.first.runId, runId.value);
          expect(find.text('Frontend unavailable.'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          failRelease = false;
          // Finish real backend I/O before Flutter's automatic fake-async disposal.
          // Also unblock the model if a preceding assertion failed while gated.
          if (!releaseResponse.isCompleted) releaseResponse.complete();
          await tester.binding.handleRequestAppExit().timeout(
            const Duration(seconds: 30),
          );
          await tester.pumpWidget(const SizedBox.shrink());
        }
        expect(resources.editors, isEmpty);
      }),
    );
  }

  testWidgets(
    'normal application concurrently runs separate Sessions and retains hidden approvals and output',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      Map<String, Object?> arguments(String label) => {
        'program': prepared.dartaotruntime,
        'arguments': [
          prepared.commandProcess.path,
          '${processServer.port}',
          'concurrent',
          label,
        ],
        'workingDirectory': '',
        'timeoutSeconds': 180,
      };
      const prompts = {
        'A':
            'Session A: run my two controlled commands with separate approvals.',
        'B': 'Session B: run my controlled command independently of Session A.',
      };
      const answers = {
        'A': 'Session A completed both commands in its own worktree.',
        'B': 'Session B completed its command in its separate worktree.',
      };
      final outbound = <String, List<Map<String, Object?>>>{'A': [], 'B': []};
      final endpointFailures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, Object?>;
          final input = (body['input']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final users = input.where((item) => item['role'] == 'user').toList();
          expect(users, hasLength(1));
          // Route by this Session's own conversation and tool replay. Neither
          // interleaving nor a global request count selects the response.
          final prompt =
              ((users.single['content']! as List).single as Map)['text'];
          final label = prompts.entries
              .singleWhere((entry) => _plainMarkdown(entry.value) == prompt)
              .key;
          final other = label == 'A' ? 'B' : 'A';
          expect(users.single, _userInput(prompts[label]!));
          expect(
            body['instructions'],
            contains('CONCURRENT_${label}_INSTRUCTIONS'),
          );
          expect(
            body['instructions'],
            isNot(contains('CONCURRENT_${other}_INSTRUCTIONS')),
          );
          expect(jsonEncode(input), isNot(contains('CONCURRENT_${other}1_')));
          outbound[label]!.add(body);
          final results = input
              .where((item) => item['type'] == 'function_call_output')
              .map((item) => item['call_id'])
              .toSet();
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          final first = '${label}1';
          if (!results.contains(first)) {
            expect(results, isEmpty);
            _output(
              request.response,
              _call(first, 'run_command', arguments(first)),
            );
          } else {
            expect(
              _toolOutput(body, first),
              contains('CONCURRENT_${first}_END'),
            );
            expect(_toolOutput(body, first), contains('Exit code: 0'));
            if (label == 'A' && !results.contains('A2')) {
              expect(results, {'A1'});
              _output(
                request.response,
                _call('A2', 'run_command', arguments('A2')),
              );
            } else {
              expect(results, label == 'A' ? {'A1', 'A2'} : {'B1'});
              if (label == 'A') {
                expect(_toolOutput(body, 'A2'), contains('CONCURRENT_A2_END'));
              }
              _output(
                request.response,
                _message('$label-final', answers[label]!),
              );
            }
          }
          _sse(request.response, {
            'type': 'response.completed',
            'response': {
              'id': '$label-${results.length}',
              'model': 'gpt-6-astra',
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(tester, prepared, endpoint: server);
      expect(find.byType(MainContentHost), findsNothing);
      // Registered after launch so failed assertions unblock owned Run drainage
      // before application/backend teardown. Socket EOF also releases an as-yet
      // unobserved child whose PID has not reached the first handshake.
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      for (final id in [_chatPluginId, _commandPluginId, _gitPluginId]) {
        final backend = runtime.plugins.backends.singleWhere(
          (backend) => backend.installation.metadata.id.value == id,
        );
        expect(backend.state, InstalledBackendState.active);
        expect(
          backend.installation.backendArtifactUri,
          prepared.backend(id).uri,
        );
      }
      final chat = _chatClient(
        runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == _chatPluginId,
            )
            .connection!,
      );
      final commandConnection = runtime.plugins.backends
          .singleWhere(
            (backend) =>
                backend.installation.metadata.id.value == _commandPluginId,
          )
          .connection!;
      final command = CommandOutputServiceClient(
        commandConnection.channelFor(
          commandConnection.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      final inspection = find.byType(ToolActivityInspectionHost).first;
      final consoleHost = find.byType(WorkbenchConsole);

      Future<void> browse() async {
        await _breadcrumb(tester, 'project-breadcrumb');
        await _terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'leave the active Session without draining execution',
        );
        expect(fixture.shell(tester).navigationError, isNull);
        expect(fixture.shell(tester).inspection, isNull);
        expect(find.byType(InspectionHost), findsNothing);
        expect(consoleHost, findsNothing);
      }

      Future<void> open(Task task, Session session) async {
        await _terminalTap(tester, find.text(task.title));
        await _terminalTap(tester, _sessionRow(session.id));
        await _terminalUntil(
          tester,
          () => _composer().evaluate().isNotEmpty,
          'fresh Chat presentation for ${session.id.value}',
        );
        expect(_session(tester), same(session));
        expect(
          tester.widget<WorkbenchConsole>(consoleHost).controller.session,
          same(session),
        );
        expect(fixture.shell(tester).inspection, isNull);
      }

      Future<_PresentedCapture> inspect(
        Session session,
        RunId runId,
        int index,
      ) async {
        final compact = find.descendant(
          of: _chatView(),
          matching: find.textContaining('Run Command:'),
        );
        await _terminalUntil(
          tester,
          () => compact.evaluate().length > index,
          'reattached Chat command activity',
        );
        await _terminalTap(
          tester,
          find
              .ancestor(
                of: compact.at(index),
                matching: find.byType(TextButton),
              )
              .first,
        );
        await _terminalUntil(
          tester,
          () => inspection.evaluate().isNotEmpty,
          'stock Command Inspection',
        );
        final source = tester
            .widget<ToolActivityInspectionHost>(inspection)
            .source;
        expect(source.sessionId, session.id);
        expect(source.runId, runId);
        return _PresentedCapture(
          command,
          session.id.value,
          runId.value,
          source.snapshot.id.value,
        );
      }

      Future<void> expand() => _terminalTap(
        tester,
        find.descendant(of: inspection, matching: find.text('Show more')),
      );

      await fixture.openTask(tester);
      final project = fixture.shell(tester).project!;
      final taskA = fixture.shell(tester).task!;
      final environmentA = fixture.shell(tester).environment!;
      final worktreeA = await Directory(
        gitWorktreeFixturePath(project, environmentA),
      ).resolveSymbolicLinks();
      await File(
        '$worktreeA/AGENTS.md',
      ).writeAsString('CONCURRENT_A_INSTRUCTIONS\n');
      await _tap(tester, 'New Chat Session');
      await _send(tester, prompts['A']!);
      await _terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'A first approval',
      );
      final sessionA = _session(tester);
      expect(sessionA, same(runtime.store.session(sessionA.id)));
      final runA = fixture.runIds.values.single;
      final statusA = fixture.status(tester);
      final approvalA1 = statusA.pendingApproval!;
      expect(jsonDecode(approvalA1.canonicalArgumentsJson), arguments('A1'));
      final captureA1 = await inspect(sessionA, runA, 0);
      expect((await captureA1.state()).state, 'absent');
      await _terminalTap(tester, find.text('Allow once'));
      await _terminalUntil(
        tester,
        () => children.length == 1,
        'A command started',
      );
      final childA1 = children.single;
      await childA1.stage('connected');
      expect(childA1.workingDirectory, worktreeA);
      childA1.release('produce');
      await childA1.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_A1_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_START');
      final console = tester.widget<WorkbenchConsole>(consoleHost).controller;
      final tabA1 = console.selectedTab!;
      expect(console.eligibleTabs, [tabA1]);
      expect(console.session, same(sessionA));
      expect(_session(tester), same(sessionA));
      await browse();
      expect(console.session, isNull);
      expect(find.textContaining('1 running'), findsWidgets);
      expect(await childA1.isAlive(), isTrue);
      expect((await captureA1.state()).state, 'capturing');

      // A is still blocked in a real process, not an approval or fabricated
      // controller state, while B establishes a different Environment and runs.
      await fixture.createTask(tester, 'Concurrent Task B');
      final taskB = fixture.shell(tester).task!;
      final environmentB = fixture.shell(tester).environment!;
      final worktreeB = await Directory(
        gitWorktreeFixturePath(project, environmentB),
      ).resolveSymbolicLinks();
      expect(worktreeB, isNot(worktreeA));
      expect(environmentB.id, isNot(environmentA.id));
      await File(
        '$worktreeB/AGENTS.md',
      ).writeAsString('CONCURRENT_B_INSTRUCTIONS\n');
      await _tap(tester, 'New Chat Session');
      await _send(tester, prompts['B']!);
      await _terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'B independent approval',
      );
      final sessionB = _session(tester);
      expect(sessionB, same(runtime.store.session(sessionB.id)));
      expect(console.session, same(sessionB));
      expect(fixture.shell(tester).inspection, isNull);
      final runB = fixture.runIds.values.last;
      final statusB = fixture.status(tester);
      expect(sessionB.id, isNot(sessionA.id));
      expect(runB, isNot(runA));
      expect(runtime.lifecycle.databaseForSession(sessionA.id), isNotNull);
      expect(
        runtime.lifecycle.databaseForSession(sessionB.id),
        same(runtime.lifecycle.databaseForSession(sessionA.id)),
      );
      expect(console.eligibleTabs, isEmpty);
      expect(
        jsonDecode(statusB.pendingApproval!.canonicalArgumentsJson),
        arguments('B1'),
      );
      final captureB1 = await inspect(sessionB, runB, 0);
      await _terminalTap(tester, find.text('Allow once'));
      await _terminalUntil(
        tester,
        () => children.length == 2,
        'B command started while A lives',
      );
      final childB1 = children.last;
      await childB1.stage('connected');
      expect(childB1.workingDirectory, worktreeB);
      expect(childB1.pid, isNot(childA1.pid));
      childB1.release('produce');
      await childB1.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_B1_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_START');
      final tabB1 = console.selectedTab!;
      expect(console.eligibleTabs, [tabB1]);
      childB1.release('progress');
      await childB1.stage('progress');
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_PROGRESS');
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        isNot(contains('CONCURRENT_A')),
      );
      childA1.release('progress');
      await childA1.stage('progress');
      await _terminalUntil(
        tester,
        () async => (await captureA1.tail()).contains('CONCURRENT_A1_PROGRESS'),
        'hidden A continues capture',
      );
      expect(_session(tester), same(sessionB));
      expect(console.session, same(sessionB));
      expect(
        tester.widget<ToolActivityInspectionHost>(inspection).source.sessionId,
        sessionB.id,
      );
      for (final (capture, child, environment) in [
        (captureA1, childA1, environmentA),
        (captureB1, childB1, environmentB),
      ]) {
        final state = await capture.state();
        expect(state.state, 'capturing');
        expect(state.environmentId, environment.id.value);
        expect(state.totalCodeUnits, greaterThan(0));
        expect(await child.isAlive(), isTrue);
        expect(runtime.store.runRecord(RunId(capture.runId)), isNull);
      }
      expect(outbound['A'], hasLength(1));
      expect(outbound['B'], hasLength(1));
      expect(fixture.runIds.values, [runA, runB]);
      await expectLater(
        command.getState(sessionB.id.value, runA.value, captureA1.invocationId),
        throwsA(
          isA<CommandOutputFailure>().having(
            (error) => error.code,
            'code',
            'association_mismatch',
          ),
        ),
      );

      await browse();
      expect(find.textContaining('1 running'), findsNWidgets(2));
      await open(taskA, sessionA);
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_PROGRESS');
      expect(console.selectedTab, same(tabA1));
      expect(console.eligibleTabs, [tabA1]);
      final reattachedA1 = await inspect(sessionA, runA, 0);
      expect(reattachedA1.invocationId, captureA1.invocationId);
      await _projectionText(tester, inspection, 'CONCURRENT_A1_PROGRESS');
      expect(fixture.status(tester).isAdvancing, isTrue);
      expect(children, hasLength(2));
      expect(await childA1.isAlive(), isTrue);
      expect(await childB1.isAlive(), isTrue);
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        isNot(contains('CONCURRENT_B')),
      );
      await browse();
      await open(taskB, sessionB);
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_PROGRESS');
      expect(console.selectedTab, same(tabB1));

      childA1.release('exit');
      await _terminalUntil(
        tester,
        () async =>
            (await captureA1.state()).state == 'complete' &&
            outbound['A']!.length == 2,
        'hidden A finishes its first command and proposes another',
      );
      childA1.exited = true;
      expect(fixture.status(tester).pendingApproval, isNot(same(approvalA1)));
      expect(fixture.status(tester).isAdvancing, isTrue);
      expect(
        children,
        hasLength(2),
        reason: 'The second A command has not been approved.',
      );
      // B makes independent model/tool/output progress and completes while A is
      // hidden waiting for its next approval. Its composer remains usable.
      childB1.release('exit');
      await _terminalUntil(
        tester,
        () => find.text(answers['B']!).evaluate().isNotEmpty,
        'B finishes while A awaits approval',
      );
      childB1.exited = true;
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_END');
      expect(_composerState(tester).editable, isTrue);
      const draftB = 'B remains usable while A needs attention.';
      await _enterComposer(tester, draftB);
      await browse();
      expect(find.textContaining('1 waiting'), findsOneWidget);
      await _terminalTap(tester, find.text(taskA.title));
      expect(
        find.descendant(
          of: _sessionRow(sessionA.id),
          matching: find.textContaining('Waiting for approval'),
        ),
        findsOneWidget,
      );
      await _terminalTap(tester, _sessionRow(sessionA.id));
      await _terminalUntil(
        tester,
        () =>
            find.byType(RunExecutionStatus).evaluate().isNotEmpty &&
            fixture.status(tester).pendingApproval != null,
        'reattached exact second A approval',
      );
      final approvalA2 = fixture.status(tester).pendingApproval!;
      expect(approvalA2, isNot(same(approvalA1)));
      expect(jsonDecode(approvalA2.canonicalArgumentsJson), arguments('A2'));
      expect(runtime.store.runRecord(runA), isNull);
      expect(
        (await chat.snapshot(
          sessionA.id.value,
        )).entries.map((entry) => (entry.role, entry.content, entry.runId)),
        [('user', _plainMarkdown(prompts['A']!), runA.value)],
      );
      // Old A and foreign B view callbacks have no current presentation authority.
      statusA.onDecision(approvalA1, true);
      statusA.onDecision(approvalA2, true);
      statusB.onDecision(approvalA2, true);
      await tester.pump();
      expect(fixture.status(tester).pendingApproval, same(approvalA2));
      expect(fixture.status(tester).isAdvancing, isFalse);
      expect(children, hasLength(2));
      final captureA2 = await inspect(sessionA, runA, 1);
      expect(captureA2.invocationId, isNot(captureA1.invocationId));
      expect((await captureA2.state()).state, 'absent');
      await _terminalTap(tester, find.text('Allow once'));
      await _terminalUntil(
        tester,
        () => children.length == 3,
        'only the exact second A command admitted',
      );
      final childA2 = children.last;
      await childA2.stage('connected');
      expect(childA2.workingDirectory, worktreeA);
      childA2.release('produce');
      await childA2.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_A2_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_A2_START');
      expect(console.eligibleTabs, hasLength(2));
      final tabA2 = console.selectedTab!;
      childA2.release('progress');
      await childA2.stage('progress');
      await browse();
      await open(taskB, sessionB);
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_END');
      expect(console.selectedTab, same(tabB1));
      expect(console.eligibleTabs, [tabB1]);
      expect(_composerMarkdown(tester), draftB);
      expect(
        _composerState(
          tester,
        ).document.root.children.single.delta!.toPlainText(),
        draftB,
      );
      childA2.release('exit');
      await _terminalUntil(
        tester,
        () async =>
            (await chat.snapshot(sessionA.id.value)).entries.last.content ==
            answers['A'],
        'hidden A persists canonical final answer',
      );
      childA2.exited = true;
      expect(_session(tester), same(sessionB));
      expect(console.session, same(sessionB));
      expect(fixture.shell(tester).inspection, isNull);
      expect(find.byType(InspectionHost), findsNothing);
      expect(find.text(answers['A']!), findsNothing);
      expect(find.text(answers['B']!), findsOneWidget);
      _rethrowEndpointFailure(endpointFailures);
      expect(outbound['A'], hasLength(3));
      expect(outbound['B'], hasLength(2));
      expect(fixture.runIds.values, [runA, runB]);
      expect(children, hasLength(3));

      for (final (session, runId, label, toolCount) in [
        (sessionA, runA, 'A', 2),
        (sessionB, runB, 'B', 1),
      ]) {
        final canonical = await chat.snapshot(session.id.value);
        expect(
          canonical.entries.map(
            (entry) => (entry.role, entry.content, entry.runId),
          ),
          [
            ('user', _plainMarkdown(prompts[label]!), runId.value),
            ('assistant', answers[label], null),
          ],
        );
        final activity = runtime.lifecycle.runActivity(runId)!;
        expect(activity.sessionId, session.id);
        expect(activity.state, RunState.completed);
        expect(activity.tools, hasLength(toolCount));
        expect(activity.models, hasLength(toolCount + 1));
        expect(
          activity.tools.map((tool) => tool.providerCallId),
          label == 'A' ? ['A1', 'A2'] : ['B1'],
        );
        for (final tool in activity.tools) {
          expect(
            tool.changes.where(
              (change) => change.kind == ToolActivityKind.approvalRequested,
            ),
            hasLength(1),
          );
          expect(
            tool.changes
                .where(
                  (change) => change.kind == ToolActivityKind.approvalResolved,
                )
                .map((change) => change.approved),
            [true],
          );
          expect(
            tool.changes.where(
              (change) => change.kind == ToolActivityKind.executionStarted,
            ),
            hasLength(1),
          );
          expect(tool.outcome!.hostData['exitCode'], 0);
        }
        expect(runtime.store.runsForSession(session.id).single.id, runId);
      }
      for (final (capture, label, worktree, otherWorktree) in [
        (captureA1, 'A1', worktreeA, worktreeB),
        (captureA2, 'A2', worktreeA, worktreeB),
        (captureB1, 'B1', worktreeB, worktreeA),
      ]) {
        final state = await capture.state();
        expect(
          (state.state, state.exitCode, state.failure),
          ('complete', 0, null),
        );
        final output = await capture.tail();
        for (final stage in ['START', 'PROGRESS', 'STDERR', 'END']) {
          expect(output, contains('CONCURRENT_${label}_$stage'));
        }
        for (final other in ['A1', 'A2', 'B1']) {
          if (other != label) {
            expect(output, isNot(contains('CONCURRENT_${other}_')));
          }
        }
        expect(await File('$worktree/concurrent-$label.txt').exists(), isTrue);
        expect(
          await File('$otherWorktree/concurrent-$label.txt').exists(),
          isFalse,
        );
        expect(
          await File('${fixture.source.path}/concurrent-$label.txt').exists(),
          isFalse,
        );
      }
      expect(
        await File('${fixture.source.path}/AGENTS.md').readAsString(),
        _agentsText,
      );
      expect(await _git(fixture.source, ['diff', '--binary', 'HEAD']), '');
      await browse();
      expect(find.textContaining('1 waiting'), findsNothing);
      await open(taskA, sessionA);
      await _terminalUntil(
        tester,
        () => find.text(answers['A']!).evaluate().isNotEmpty,
        'reopened hidden completion',
      );
      expect(find.text(answers['B']!), findsNothing);
      await _projectionText(tester, consoleHost, 'CONCURRENT_A2_END');
      expect(console.selectedTab, same(tabA2));
      final historicalA1 = await inspect(sessionA, runA, 0);
      expect(historicalA1.invocationId, captureA1.invocationId);
      await _projectionText(tester, inspection, 'CONCURRENT_A1_END');
      await expand();
      expect(console.selectedTab, same(tabA1));
      expect(console.eligibleTabs, hasLength(2));
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_END');
      expect(fixture.status(tester).pendingApproval, isNull);
      expect(fixture.status(tester).failureMessage, isNull);
      expect(_composerState(tester).editable, isTrue);
      expect(fixture.runIds.values, [runA, runB]);
      await _terminalReaped(
        tester,
        children.map((child) => child.pid!).toList(),
      );
      expect(tester.takeException(), isNull);
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(console.isClosed, isTrue);
      expect(console.session, same(sessionA));
      expect(commandConnection.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'S2b normal Chat approves raw shell execution, searches capture, preserves direct argv and denies shell',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final interpreter = await File('/bin/sh').resolveSymbolicLinks();
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      final childCommand =
          '${_shellQuote(prepared.dartaotruntime)} '
          '${_shellQuote(prepared.commandProcess.path)} '
          '${processServer.port} concurrent';
      const quotedOutput = r'S2B quoted $HOME ; | > && "text"';
      final shellCommand =
          '  : > "shell started.txt"\n'
          '$childCommand S2B &&\n'
          r'''printf '%s\n' 'S2B quoted $HOME ; | > && "text"' > 'shell result.txt' &&
printf '%s\n' 's2b piped value' | tr '[:lower:]' '[:upper:]' >> 'shell result.txt' &&
cat 'shell result.txt'
printf '%s\n' 'S2B_SHELL_STDERR' >&2
printf '%s\n' 'S2B_SHELL_DONE'
'''
          '  \n';
      final shellProposal = <String, Object?>{
        'shellCommand': shellCommand,
        'workingDirectory': 'lib//./',
      };
      final shellArguments = <String, Object?>{
        'shellCommand': shellCommand,
        'workingDirectory': 'lib',
        'timeoutSeconds': 120,
      };
      const directText = r'S2B_DIRECT $HOME ; | > && "literal"';
      const directProposal = <String, Object?>{
        'program': '/usr/bin/printf',
        'arguments': ['%s\n', directText],
        'workingDirectory': '.',
        'timeoutSeconds': 5,
      };
      final directArguments = <String, Object?>{
        ...directProposal,
        'workingDirectory': '',
      };
      final deniedArguments = <String, Object?>{
        'shellCommand': ': > "denied shell.txt"\n$childCommand DENIED\n',
        'workingDirectory': 'lib',
        'timeoutSeconds': 5,
      };
      const answer =
          'Shell and direct commands completed; the last shell was denied.';
      final outbound = <Map<String, Object?>>[];
      final endpointFailures = <(Object, StackTrace)>[];
      late Map<String, Object?> captureReference;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          expect(request.method, 'POST');
          expect(request.uri.path, '/backend-api/codex/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join())
                  as Map<String, Object?>;
          outbound.add(body);
          final tools = (body['tools']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final command = tools.singleWhere(
            (tool) => tool['name'] == 'run_command',
          );
          expect(command['description'], contains(interpreter));
          expect(command['description'], contains('posix'));
          expect(command['strict'], isFalse);
          final schema = command['parameters']! as Map<String, Object?>;
          expect(schema['type'], 'object');
          expect(schema['additionalProperties'], isFalse);
          expect(schema.containsKey('oneOf'), isFalse);
          expect(schema.containsKey('anyOf'), isFalse);
          expect(schema['required'] ?? const [], isNot(contains('program')));
          final properties = schema['properties']! as Map<String, Object?>;
          expect(
            properties.keys,
            unorderedEquals([
              'program',
              'arguments',
              'shellCommand',
              'workingDirectory',
              'timeoutSeconds',
            ]),
          );
          final shellSchema =
              properties['shellCommand']! as Map<String, Object?>;
          expect(shellSchema['type'], 'string');
          expect(shellSchema['maxLength'], 16384);
          expect((properties['program']! as Map)['type'], 'string');
          expect((properties['arguments']! as Map)['type'], 'array');
          expect(
            tools.where((tool) => tool['name'] == 'search_command_output'),
            hasLength(1),
          );
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          switch (outbound.length) {
            case 1:
              _output(
                request.response,
                _call('shell', 'run_command', shellProposal),
              );
            case 2:
              final output = _toolOutput(body, 'shell');
              expect(output, contains('Exit code: 0'));
              expect(output, contains('Termination: exited'));
              expect(output, contains('S2B_SHELL_DONE'));
              expect(output, contains('S2B_SHELL_STDERR'));
              final referenceLine = const LineSplitter()
                  .convert(output)
                  .singleWhere(
                    (line) => line.startsWith('Retained command output: '),
                  );
              captureReference =
                  jsonDecode(
                        referenceLine.substring(
                          'Retained command output: '.length,
                        ),
                      )
                      as Map<String, Object?>;
              _output(
                request.response,
                _call('search-shell', 'search_command_output', {
                  ...captureReference,
                  'pattern': '^S2B quoted',
                  'before': 0,
                  'after': 0,
                }),
              );
            case 3:
              final search =
                  jsonDecode(_toolOutput(body, 'search-shell')) as Map;
              expect(search['captureState'], 'complete');
              expect(search['matchCount'], 1);
              expect(search['exhaustive'], isTrue);
              expect(search['reachedEnd'], isTrue);
              final line = (search['lines'] as List).single as Map;
              expect(line['stream'], 'stdout');
              expect(line['text'], quotedOutput);
              expect(line['isMatch'], isTrue);
              _output(
                request.response,
                _call('direct', 'run_command', directProposal),
              );
            case 4:
              final output = _toolOutput(body, 'direct');
              expect(output, contains('Program: "/usr/bin/printf"'));
              expect(output, contains('Exit code: 0'));
              expect(output, contains(directText));
              _output(
                request.response,
                _call('denied-shell', 'run_command', deniedArguments),
              );
            case 5:
              final rejected = _toolOutput(body, 'denied-shell');
              expect(rejected, contains('rejected'));
              expect(rejected, isNot(contains('Exit code:')));
              expect(rejected, isNot(contains('Retained command output:')));
              _output(request.response, _message('s2b-final', answer));
            default:
              fail('Unexpected shell model invocation ${outbound.length}.');
          }
          _sse(request.response, {
            'type': 'response.completed',
            'response': {
              'id': 's2b-${outbound.length}',
              'model': 'gpt-6-astra',
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(
        tester,
        prepared,
        dartaotruntimeExecutable: await fixture.isolatedRuntime(prepared),
        endpoint: server,
      );
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      final commandBackend = runtime.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == _commandPluginId,
      );
      expect(commandBackend.state, InstalledBackendState.active);
      final command = CommandOutputServiceClient(
        commandBackend.connection!.channelFor(
          commandBackend.connection!.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      await fixture.openTask(tester);
      final environment = fixture.shell(tester).environment!;
      final worktree = Directory(
        gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
      );
      expect(worktree.path, isNot(fixture.source.path));
      expect(
        runtime.lifecycle.environmentRuntime
            .currentMaterialization(environment.id)!
            .provider,
        isA<GeneratedEnvironmentProvider>(),
      );
      final sourceBefore = await _sourceSnapshot(
        fixture.source,
        taskWorktree: worktree,
      );
      await _tap(tester, 'New Chat Session');
      await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
      final session = _session(tester);
      expect(
        runtime.store.requireSessionAuthority(session.id).environmentId,
        environment.id,
      );
      await _send(
        tester,
        'Run the shell, search its output, run direct argv, and deny the last shell.',
      );
      await _terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'ordinary shell approval',
      );
      _rethrowEndpointFailure(endpointFailures);
      final shellApproval = fixture.status(tester).pendingApproval!;
      expect(shellApproval.toolId, '$_commandPluginId.run-command');
      expect(shellApproval.toolAlias, 'run_command');
      expect(jsonDecode(shellApproval.canonicalArgumentsJson), shellArguments);
      expect(shellApproval.effects, {ToolEffect.processExecution});
      expect(shellApproval.uncertainty, EffectUncertainty.uncertain);
      expect(shellApproval.targets, [
        'adele-environment:/${environment.id.value}/',
      ]);
      expect(shellApproval.summary, contains(interpreter));
      expect(shellApproval.summary, contains('posix'));
      expect(shellApproval.summary, contains(r'\n'));
      expect(shellApproval.summary, isNot(contains('\n')));
      expect(shellApproval.hasUnsafeAuthorityText, isFalse);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Allow once'),
            )
            .onPressed,
        isNotNull,
      );
      final approvalView = find.byType(RunExecutionStatus);
      await _terminalTap(
        tester,
        find.descendant(of: approvalView, matching: find.text('Details')),
      );
      expect(
        find.descendant(
          of: approvalView,
          matching: find.text(shellApproval.canonicalArgumentsJson),
        ),
        findsOneWidget,
      );
      await _terminalTap(
        tester,
        find.descendant(of: approvalView, matching: find.text('Details')),
      );
      final compact = find
          .ancestor(
            of: find
                .descendant(
                  of: _chatView(),
                  matching: find.textContaining('Run Command (shell):'),
                )
                .last,
            matching: find.byType(TextButton),
          )
          .first;
      await _terminalTap(tester, compact);
      final inspection = find.byType(ToolActivityInspectionHost);
      await _terminalUntil(
        tester,
        () => inspection.evaluate().isNotEmpty,
        'stock shell Inspection',
      );
      final activitySource = tester
          .widget<ToolActivityInspectionHost>(inspection)
          .source;
      final runId = fixture.runIds.values.single;
      final capture = _PresentedCapture(
        command,
        session.id.value,
        runId.value,
        activitySource.snapshot.id.value,
      );
      expect(activitySource.snapshot.canonicalArguments, shellArguments);
      expect(
        activitySource.snapshot.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.executionStarted)),
      );
      expect((await capture.state()).state, 'absent');
      await _terminalUntil(
        tester,
        () => find
            .text('No output capture has been admitted.')
            .evaluate()
            .isNotEmpty,
        'stock shell reader observes absent capture',
      );
      expect(children, isEmpty);
      expect(
        await File('${worktree.path}/lib/shell started.txt').exists(),
        isFalse,
      );
      expect(
        await File('${worktree.path}/lib/shell result.txt').exists(),
        isFalse,
      );
      expect(outbound, hasLength(1));

      await _terminalTap(tester, find.text('Allow once'));
      await _terminalUntil(
        tester,
        () => children.length == 1,
        'approved shell process',
      );
      final child = children.single;
      await child.stage('connected');
      expect(
        child.workingDirectory,
        await Directory('${worktree.path}/lib').resolveSymbolicLinks(),
      );
      expect(
        await File('${worktree.path}/lib/shell started.txt').exists(),
        isTrue,
      );
      expect((await capture.state()).state, 'capturing');
      child.release('produce');
      await child.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_S2B_START');
      child.release('progress');
      await child.stage('progress');
      await _projectionText(tester, inspection, 'CONCURRENT_S2B_PROGRESS');
      expect(await child.isAlive(), isTrue);
      child.release('exit');
      await _terminalUntil(
        tester,
        () =>
            fixture.status(tester).pendingApproval != null &&
            !identical(fixture.status(tester).pendingApproval, shellApproval),
        'direct argv approval after retained shell search',
      );
      _rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(3));
      expect(await child.isAlive(), isFalse);
      child.exited = true;
      expect(captureReference, {
        'runId': runId.value,
        'toolInvocationId': capture.invocationId,
      });
      expect(
        await File('${worktree.path}/lib/shell result.txt').readAsString(),
        '$quotedOutput\nS2B PIPED VALUE\n',
      );
      final shellCapture = await capture.state();
      expect(shellCapture.state, 'complete');
      expect(shellCapture.termination, 'exited');
      expect(shellCapture.exitCode, 0);
      expect(shellCapture.program, interpreter);
      expect(shellCapture.workingDirectory, 'lib');
      expect(shellCapture.environmentId, environment.id.value);
      expect(shellCapture.timeoutSeconds, 120);
      final metadata = jsonDecode(shellCapture.argumentsJson!) as Map;
      expect(metadata['executionForm'], 'shell');
      expect(metadata['shellCommand'], shellCommand);
      final profile = metadata['shellProfile'] as Map;
      expect(profile['interpreter'], interpreter);
      expect(profile['dialect'], 'posix');
      expect(profile['profileId'], startsWith('git-shell-v1:'));
      expect(await capture.tail(), contains(quotedOutput));
      await _projectionText(tester, inspection, 'S2B_SHELL_DONE');
      await _terminalTap(tester, find.byTooltip('Dismiss Inspection').first);

      final directApproval = fixture.status(tester).pendingApproval!;
      expect(
        jsonDecode(directApproval.canonicalArgumentsJson),
        directArguments,
      );
      expect(directApproval.effects, {ToolEffect.processExecution});
      await _terminalTap(tester, find.text('Allow once'));
      await _terminalUntil(
        tester,
        () =>
            fixture.status(tester).pendingApproval != null &&
            !identical(fixture.status(tester).pendingApproval, directApproval),
        'denied shell approval',
      );
      _rethrowEndpointFailure(endpointFailures);
      expect(
        jsonDecode(
          fixture.status(tester).pendingApproval!.canonicalArgumentsJson,
        ),
        deniedArguments,
      );
      expect(outbound, hasLength(4));
      expect(children, hasLength(1));
      expect(
        await File('${worktree.path}/lib/denied shell.txt').exists(),
        isFalse,
      );
      await _terminalTap(tester, find.text('Deny'));
      await _terminalUntil(
        tester,
        () => find.text(answer).evaluate().isNotEmpty,
        'shell Run settlement',
      );
      _rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(5));
      expect(fixture.status(tester).failureMessage, isNull);
      expect(fixture.status(tester).pendingApproval, isNull);
      expect(children, hasLength(1));
      expect(
        await File('${worktree.path}/lib/denied shell.txt').exists(),
        isFalse,
      );
      expect(
        await _sourceSnapshot(fixture.source, taskWorktree: worktree),
        sourceBefore,
      );

      final activity = runtime.lifecycle.runActivity(runId)!;
      expect(activity.state, RunState.completed);
      expect(activity.tools.map((tool) => tool.providerCallId), [
        'shell',
        'search-shell',
        'direct',
        'denied-shell',
      ]);
      final shell = activity.tools[0];
      expect(shell.canonicalArguments, shellArguments);
      expect(shell.outcome!.effectCertainty, EffectCertainty.knownOccurred);
      expect(shell.outcome!.hostData['executionForm'], 'shell');
      expect(shell.outcome!.hostData['shellCommand'], shellCommand);
      expect(shell.outcome!.hostData['shellProfile'], profile);
      expect(shell.outcome!.hostData.containsKey('program'), isFalse);
      expect(shell.outcome!.hostData.containsKey('arguments'), isFalse);
      expect(shell.outcome!.hostData['captureState'], 'complete');
      expect(shell.outcome!.hostData['stdout'], contains(quotedOutput));
      expect(shell.outcome!.hostData['stderr'], contains('S2B_SHELL_STDERR'));
      final search = activity.tools[1];
      expect(search.effects!.effects, {ToolEffect.resourceInspection});
      expect(search.effects!.uncertainty, EffectUncertainty.none);
      expect(
        search.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.approvalRequested)),
      );
      final direct = activity.tools[2];
      expect(direct.canonicalArguments, directArguments);
      expect(direct.outcome!.hostData['stdout'], '$directText\n');
      expect(direct.outcome!.hostData['exitCode'], 0);
      for (final approved in [shell, direct]) {
        final decision = approved.changes.singleWhere(
          (change) => change.kind == ToolActivityKind.approvalResolved,
        );
        final execution = approved.changes.singleWhere(
          (change) => change.kind == ToolActivityKind.executionStarted,
        );
        expect(decision.approved, isTrue);
        expect(execution.sequence, greaterThan(decision.sequence));
      }
      final directCapture = await command.getState(
        session.id.value,
        runId.value,
        direct.id.value,
      );
      expect(directCapture.state, 'complete');
      expect(directCapture.program, '/usr/bin/printf');
      expect(
        jsonDecode(directCapture.argumentsJson!),
        directArguments['arguments'],
      );
      final denied = activity.tools[3];
      expect(denied.outcome!.disposition, ToolOutcomeDisposition.userRejected);
      expect(denied.outcome!.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(
        denied.changes
            .singleWhere(
              (change) => change.kind == ToolActivityKind.approvalResolved,
            )
            .approved,
        isFalse,
      );
      expect(
        denied.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.executionStarted)),
      );
      expect(
        (await command.getState(
          session.id.value,
          runId.value,
          denied.id.value,
        )).state,
        'absent',
      );
      expect((await capture.state()).version, shellCapture.version);
      expect(fixture.runIds.values, hasLength(1));
      expect(tester.takeException(), isNull);
      // Native/backend shutdown needs real async work, not fake-async teardown.
      expect(
        await tester.binding.handleRequestAppExit().timeout(
          const Duration(seconds: 30),
        ),
        AppExitResponse.exit,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'T3b normal Chat keeps stock output tabs warm and restores cold Session history',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      final helper = await prepared.installTerminal(root);
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      final arguments = <String, Object?>{
        'program': prepared.dartaotruntime,
        'arguments': [
          prepared.commandProcess.path,
          '${processServer.port}',
          'presentation',
        ],
        'workingDirectory': '',
        'timeoutSeconds': 180,
      };
      final outbound = <Map<String, Object?>>[];
      final endpointFailures = <(Object, StackTrace)>[];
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
          if (outbound.length <= 2) {
            if (outbound.length == 2) {
              expect(
                _toolOutput(body, 'presentation-1'),
                contains('Exit code: 23'),
              );
            }
            _output(
              request.response,
              _call(
                'presentation-${outbound.length}',
                'run_command',
                arguments,
              ),
            );
          } else {
            expect(outbound, hasLength(3));
            expect(
              _toolOutput(body, 'presentation-2'),
              contains('Exit code: 23'),
            );
            _output(
              request.response,
              _message(
                'presentation-final',
                'Both commands exited with code 23.',
              ),
            );
          }
          _sse(request.response, {
            'type': 'response.completed',
            'response': {
              'id': 't3b-${outbound.length}',
              'model': 'gpt-6-astra',
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(
        tester,
        prepared,
        root: root,
        dartaotruntimeExecutable: await fixture.isolatedRuntime(prepared),
        endpoint: server,
        startupArguments: {
          _gitPluginId: ['--pty-helper=${helper.path}'],
        },
      );
      // Kill only fixture children on failed assertions, before application exit
      // drains an accepted Run. Observation must never be its cancellation route.
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      final commandBackend = runtime.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == _commandPluginId,
      );
      expect(commandBackend.state, InstalledBackendState.active);
      final command = CommandOutputServiceClient(
        commandBackend.connection!.channelFor(
          commandBackend.connection!.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      await fixture.openTask(tester);
      final project = fixture.shell(tester).project!;
      final task = fixture.shell(tester).task!;
      final environment = fixture.shell(tester).environment!;
      final worktree = gitWorktreeFixturePath(project, environment);
      expect(
        runtime.lifecycle.environmentRuntime
            .currentMaterialization(environment.id)!
            .provider,
        isA<GeneratedEnvironmentProvider>(),
      );
      await _tap(tester, 'New Chat Session');
      await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
      final session = _session(tester);
      final console = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(console.eligibleTabs, isEmpty);
      await _send(
        tester,
        'Run the same controlled command twice and report both exit codes.',
      );
      final captures = <_PresentedCapture>[];
      final completed = <CommandCaptureState>[];
      final outputTabs = <ConsoleTab>[];
      final outputEngines = <Terminal>[];
      final outputMounts = <TerminalViewState>[];
      late ConsoleTab shellTab;
      Object? previousApproval;

      Future<void> selectTab(ConsoleTab tab) => _terminalTap(
        tester,
        find.descendant(
          of: find.byKey(ObjectKey(tab)),
          matching: find.byType(TextButton),
        ),
      );

      for (var index = 0; index < 2; index++) {
        await _terminalUntil(
          tester,
          () =>
              fixture.status(tester).pendingApproval != null &&
              !identical(
                fixture.status(tester).pendingApproval,
                previousApproval,
              ),
          'ordinary command approval',
        );
        previousApproval = fixture.status(tester).pendingApproval;
        expect(
          jsonDecode(
            fixture.status(tester).pendingApproval!.canonicalArgumentsJson,
          ),
          arguments,
        );
        _rethrowEndpointFailure(endpointFailures);
        final compactText = find
            .descendant(
              of: _chatView(),
              matching: find.textContaining('Run Command:'),
            )
            .last;
        final compact = find
            .ancestor(of: compactText, matching: find.byType(TextButton))
            .first;
        await _terminalTap(tester, compact);
        await _terminalUntil(
          tester,
          () => find.byType(ToolActivityInspectionHost).evaluate().isNotEmpty,
          'stock rich Command Inspection',
        );
        final inspection = find.byType(ToolActivityInspectionHost).first;
        final source = tester
            .widget<ToolActivityInspectionHost>(inspection)
            .source;
        final capture = _PresentedCapture(
          command,
          session.id.value,
          fixture.runIds.values.single.value,
          source.snapshot.id.value,
        );
        captures.add(capture);
        expect(source.sessionId, session.id);
        expect(source.runId.value, capture.runId);
        expect(source.snapshot.canonicalArguments, arguments);
        expect(
          find.descendant(
            of: inspection,
            matching: find.byWidgetPredicate(
              (widget) => widget is $StatefulWidget$bridge,
            ),
          ),
          findsWidgets,
        );
        expect((await capture.state()).state, 'absent');
        await _terminalUntil(
          tester,
          () => find
              .descendant(
                of: inspection,
                matching: find.text('No output capture has been admitted.'),
              )
              .evaluate()
              .isNotEmpty,
          'stock pre-admission watch is subscribed',
        );
        expect(
          find.descendant(of: inspection, matching: find.text('Show more')),
          findsNothing,
        );
        expect(children, hasLength(index));
        expect(console.eligibleTabs, hasLength(index == 0 ? 0 : 2));
        await _terminalTap(tester, find.text('Allow once'));
        await _terminalUntil(
          tester,
          () => children.length == index + 1,
          'one admitted foreground process',
        );
        final child = children[index];
        await child.stage('connected');
        expect(
          child.workingDirectory,
          await Directory(worktree).resolveSymbolicLinks(),
        );
        child.release('produce');
        await child.stage('started');
        await _projectionText(tester, inspection, 'T3B_PART');
        final preview = _projectionEngine(tester, inspection);
        expect(_terminalBuffer(preview), contains('T3B_BEGIN'));
        expect(_terminalBuffer(preview), contains('T3B_CR\nT3B_PART'));
        expect(_terminalBuffer(preview), isNot(contains('obsolete status')));
        final red = [
          for (var line = 0; line < preview.buffer.height; line++)
            preview.buffer.lines[line],
        ].singleWhere((line) => line.getText().trimRight() == 'T3B_RED');
        expect(red.getForeground(0) & CellColor.valueMask, 1);
        expect((await capture.state()).state, 'capturing');
        expect(await Directory('/proc/${child.pid}').exists(), isTrue);
        await _terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        final consoleHost = find.byType(WorkbenchConsole);
        await _projectionText(tester, consoleHost, 'T3B_PART');
        final tab = console.selectedTab!;
        final initialEngine = _projectionEngine(tester, consoleHost);
        final initialMount = tester.state<TerminalViewState>(
          _projectionView(consoleHost),
        );
        expect(console.eligibleTabs, hasLength(index == 0 ? 1 : 3));
        expect(_projectionEngine(tester, consoleHost), isNot(same(preview)));
        for (final parent in [inspection, consoleHost]) {
          expect(
            tester.widget<TerminalView>(_projectionView(parent)).readOnly,
            isTrue,
          );
          _expectOutputPainted(tester, parent, 'T3B_PART');
        }
        await _terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        expect(console.selectedTab, same(tab));
        expect(_projectionEngine(tester, consoleHost), same(initialEngine));
        expect(
          tester.state<TerminalViewState>(_projectionView(consoleHost)),
          same(initialMount),
        );
        expect(console.eligibleTabs, hasLength(index == 0 ? 1 : 3));
        expect(children, hasLength(index + 1));
        expect(fixture.runIds.values, hasLength(1));
        child.release('middle');
        await child.stage('middle');
        await _projectionText(tester, consoleHost, 'T3B_BULK_END');
        await _projectionText(tester, inspection, 'T3B_BULK_END');
        expect(_projectionEngine(tester, consoleHost).maxLines, 200);
        expect(
          _terminalBuffer(_projectionEngine(tester, consoleHost)),
          isNot(contains('T3B_BEGIN')),
        );
        expect(
          _terminalBuffer(_projectionEngine(tester, consoleHost)),
          isNot(contains('T3B_MIDDLE')),
        );

        if (index == 0) {
          // Actual native scroll freezes this reader before later output arrives;
          // the independently mounted Inspection must continue following.
          await tester.drag(_projectionView(consoleHost), const Offset(0, 180));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await _terminalUntil(
            tester,
            () => find
                .descendant(
                  of: consoleHost,
                  matching: find.text('Reading history'),
                )
                .evaluate()
                .isNotEmpty,
            'scroll-away pauses follow',
          );
          final frozen = _terminalBuffer(
            _projectionEngine(tester, consoleHost),
          );
          child.release('late');
          await child.stage('late');
          await _projectionText(tester, inspection, 'T3B_LATE_PART');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            frozen,
          );
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position:
                  tester.getTopLeft(_projectionView(consoleHost)) +
                  const Offset(50, 30),
              scrollDelta: const Offset(0, 20000),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_LATE_PART');
          expect((await capture.state()).state, 'capturing');
          await _terminalTap(
            tester,
            find.descendant(of: consoleHost, matching: find.text('Beginning')),
          );
          await _projectionText(tester, consoleHost, 'T3B_BEGIN');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            contains('T3B_PART-continued'),
          );
          await _terminalTap(
            tester,
            find.descendant(of: consoleHost, matching: find.text('Middle')),
          );
          await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
          await tester.drag(_projectionView(consoleHost), const Offset(0, -72));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final historicalScroll = tester
              .widget<TerminalView>(_projectionView(consoleHost))
              .scrollController!
              .offset;
          expect(historicalScroll, greaterThan(0));

          final historicalBuffer = _terminalBuffer(
            _projectionEngine(tester, consoleHost),
          );
          final collapsedEngine = _projectionEngine(tester, consoleHost);
          final collapsedMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          final collapsedResident = console.residentPresentations.single;
          await _terminalTap(tester, find.byTooltip('Hide console'));
          expect(_projectionView(consoleHost), findsNothing);
          expect(console.residentPresentations, isEmpty);
          expect(collapsedResident.access.isActive, isFalse);
          expect(collapsedMount.mounted, isFalse);
          child.release('hidden');
          await child.stage('hidden');
          await _projectionText(tester, inspection, 'T3B_HIDDEN');
          await _terminalTap(tester, find.byTooltip('Show console'));
          await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
          expect(
            _projectionEngine(tester, consoleHost),
            isNot(same(collapsedEngine)),
          );
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            historicalBuffer,
          );
          expect(
            tester
                .widget<TerminalView>(_projectionView(consoleHost))
                .scrollController!
                .offset,
            closeTo(historicalScroll, 1),
          );
          await _terminalTap(
            tester,
            find.descendant(
              of: consoleHost,
              matching: find.byTooltip('Follow output'),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_HIDDEN');
          final beforeTerminal = _projectionEngine(tester, consoleHost);

          // The interactive stock Terminal remains a different resource and mode.
          await _newTerminal(tester);
          await _terminalUntil(
            tester,
            () =>
                runtime.terminals.forEnvironment(environment.id).length == 1 &&
                _projectionView(consoleHost).evaluate().isNotEmpty,
            'interactive Terminal coexists',
          );
          final shell = runtime.terminals.forEnvironment(environment.id).single;
          shellTab = console.selectedTab!;
          expect(
            tester.widget<TerminalView>(_projectionView(consoleHost)).readOnly,
            isFalse,
          );
          await _terminalCommandIn(
            tester,
            consoleHost,
            r'''stty -echo; PS1=; printf '\nT3B_SHELL_READY\n' ''',
          );
          await _projectionText(tester, consoleHost, 'T3B_SHELL_READY');
          expect(console.eligibleTabs, hasLength(2));
          await _terminalTap(
            tester,
            find.descendant(
              of: find.byKey(ObjectKey(tab)),
              matching: find.byType(TextButton),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_HIDDEN');
          expect(_projectionEngine(tester, consoleHost), same(beforeTerminal));
          expect(shell.state, EnvironmentTerminalState.running);
          await _terminalTap(
            tester,
            find.descendant(
              of: find.byKey(ObjectKey(tab)),
              matching: find.byType(IconButton),
            ),
          );
          await _terminalUntil(
            tester,
            () => console.eligibleTabs.length == 1,
            'close output without confirmation',
          );
          expect(find.byType(AlertDialog), findsNothing);
          await _terminalTap(
            tester,
            find.byTooltip('Dismiss Inspection').first,
          );
          expect(find.byType(ToolActivityInspectionHost), findsNothing);
          child.release('closed');
          await child.stage('closed');
          await _terminalUntil(
            tester,
            () async => (await capture.tail()).contains('T3B_AFTER_CLOSE'),
            'capture commits with neither Command reader mounted',
          );
          expect((await capture.state()).state, 'capturing');
          expect(await Directory('/proc/${child.pid}').exists(), isTrue);
          await _terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
          await _terminalTap(
            tester,
            find.descendant(of: inspection, matching: find.text('Show more')),
          );
          await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
          expect(console.eligibleTabs, hasLength(2));
          expect(console.selectedTab, isNot(same(tab)));
          expect(runtime.terminals.forEnvironment(environment.id), [
            same(shell),
          ]);
        } else {
          final firstTab = outputTabs.single;
          final firstEngine = outputEngines.single;
          final firstMount = outputMounts.single;
          final secondEngine = _projectionEngine(tester, consoleHost);
          final secondMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          final secondResident = console.residentPresentations.singleWhere(
            (resident) => identical(resident.tab, tab),
          );
          final selectedEpoch = secondResident.access.interaction!;
          expect(console.residentPresentations, hasLength(2));
          expect(firstMount.mounted, isTrue);
          expect(secondEngine, isNot(same(firstEngine)));
          expect(
            _terminalBuffer(secondEngine),
            isNot(contains('T3B_LATE_PART')),
          );
          final firstBuffer = _terminalBuffer(firstEngine);
          await _terminalTap(
            tester,
            find.byTooltip('Dismiss Inspection').first,
          );
          expect(find.byType(ToolActivityInspectionHost), findsNothing);
          expect((await capture.state()).state, 'capturing');
          await selectTab(firstTab);
          expect(_projectionEngine(tester, consoleHost), same(firstEngine));
          expect(
            tester.state<TerminalViewState>(_projectionView(consoleHost)),
            same(firstMount),
          );
          expect(secondMount.mounted, isTrue);
          expect(secondResident.access.isActive, isTrue);
          expect(secondResident.access.interaction, isNull);
          expect(selectedEpoch.isActive, isFalse);

          // Only the hidden console reader can advance this exact emulator: the
          // Inspection is gone and the real process is still waiting for exit.
          child.release('late');
          await child.stage('late');
          await _terminalUntil(
            tester,
            () async =>
                (await capture.tail()).contains('T3B_LATE_PART') &&
                _terminalBuffer(secondEngine).contains('T3B_LATE_PART'),
            'hidden resident consumes a later committed partial line',
          );
          expect(console.selectedTab, same(firstTab));
          expect(_terminalBuffer(firstEngine), firstBuffer);
          expect(await child.isAlive(), isTrue);
          await _terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_LATE_PART');
          for (var opening = 0; opening < 2; opening++) {
            await _terminalTap(
              tester,
              find.descendant(of: inspection, matching: find.text('Show more')),
            );
            expect(console.selectedTab, same(tab));
            expect(console.eligibleTabs, hasLength(3));
            expect(console.residentPresentations, hasLength(2));
            expect(
              console.residentPresentations.singleWhere(
                (resident) => identical(resident.tab, tab),
              ),
              same(secondResident),
            );
            expect(_projectionEngine(tester, consoleHost), same(secondEngine));
            expect(
              tester.state<TerminalViewState>(_projectionView(consoleHost)),
              same(secondMount),
            );
            expect(
              find.descendant(
                of: consoleHost,
                matching: find.text('Replaying output...'),
              ),
              findsNothing,
            );
            _expectOutputPainted(tester, consoleHost, 'T3B_LATE_PART');
          }
          expect(selectedEpoch.isActive, isFalse);
          expect(secondResident.access.interaction!.isActive, isTrue);

          // A selected-only interactive Terminal consumes a slot too, without
          // evicting either of the two opted-in output residents at this bound.
          await selectTab(shellTab);
          await _projectionText(tester, consoleHost, 'T3B_SHELL_READY');
          final shellMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          expect(console.residentPresentations, hasLength(3));
          expect(
            tester.widget<TerminalView>(_projectionView(consoleHost)).readOnly,
            isFalse,
          );
          expect(firstMount.mounted, isTrue);
          expect(secondMount.mounted, isTrue);
          secondMount.widget.terminal.textInput(
            "printf '\\nT3B_FORBIDDEN_HIDDEN_INPUT\\n'\n",
          );
          await _terminalCommandIn(
            tester,
            consoleHost,
            r'''printf '\nT3B_SELECTED_INPUT\n' ''',
          );
          await _projectionText(tester, consoleHost, 'T3B_SELECTED_INPUT');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            isNot(contains('T3B_FORBIDDEN_HIDDEN_INPUT')),
          );
          expect(
            _terminalBuffer(secondEngine),
            isNot(contains('T3B_SELECTED_INPUT')),
          );
          child.release('hidden');
          await child.stage('hidden');
          await _terminalUntil(
            tester,
            () async =>
                (await capture.tail()).contains('T3B_HIDDEN') &&
                _terminalBuffer(secondEngine).contains('T3B_HIDDEN'),
            'output reader advances while interactive Terminal is selected',
          );
          expect(console.selectedTab, same(shellTab));
          await _terminalTap(
            tester,
            find.descendant(of: inspection, matching: find.text('Show more')),
          );
          expect(shellMount.mounted, isFalse);
          expect(console.residentPresentations, hasLength(2));
          expect(_projectionEngine(tester, consoleHost), same(secondEngine));
          expect(
            tester.state<TerminalViewState>(_projectionView(consoleHost)),
            same(secondMount),
          );
          child.release('closed');
          await child.stage('closed');
          await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
          expect(console.selectedTab, same(tab));
          expect((await capture.state()).state, 'capturing');
          await _terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
          expect(
            captures.last.invocationId,
            isNot(captures.first.invocationId),
          );
          expect(await children.first.isAlive(), isFalse);
        }
        final retainedTab = console.selectedTab;
        child.release('exit');
        final state = await capture.client
            .watch(capture.sessionId, capture.runId, capture.invocationId)
            .firstWhere((state) => state.state == 'complete')
            .timeout(const Duration(seconds: 15));
        completed.add(state);
        child.exited = true;
        expect(state.exitCode, 23);
        expect(state.termination, 'exited');
        expect(state.failure, isNull);
        await _terminalUntil(
          tester,
          () => find
              .descendant(of: inspection, matching: find.text('Exit code: 23'))
              .evaluate()
              .isNotEmpty,
          'completed nonzero Inspection',
        );
        await _terminalUntil(
          tester,
          () => find
              .descendant(
                of: consoleHost,
                matching: find.textContaining(
                  'Capture: complete | Process: exited | Exit: 23',
                ),
              )
              .evaluate()
              .isNotEmpty,
          'completed nonzero console capture',
        );
        expect(console.eligibleTabs, contains(same(retainedTab)));
        expect(console.selectedTab, same(retainedTab));
        await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
        outputTabs.add(retainedTab!);
        outputEngines.add(_projectionEngine(tester, consoleHost));
        outputMounts.add(
          tester.state<TerminalViewState>(_projectionView(consoleHost)),
        );
        expect(children, hasLength(index + 1));
        await _terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
      }
      await _terminalUntil(
        tester,
        () => find
            .text('Both commands exited with code 23.')
            .evaluate()
            .isNotEmpty,
        'ordinary Chat continuation',
      );
      _rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(3));
      expect(children, hasLength(2));
      expect(children[0].pid, isNot(children[1].pid));
      expect(fixture.runIds.values, hasLength(1));
      final runId = fixture.runIds.values.single;
      final retained = runtime.lifecycle.runActivity(runId)!;
      expect(retained.state, RunState.completed);
      expect(retained.tools.map((tool) => tool.canonicalArguments), [
        arguments,
        arguments,
      ]);
      expect(
        retained.tools.map((tool) => tool.id.value),
        captures.map((capture) => capture.invocationId),
      );
      for (final tool in retained.tools) {
        expect(
          tool.changes.where(
            (change) => change.kind == ToolActivityKind.progress,
          ),
          isEmpty,
        );
        expect(tool.outcome!.hostData['stdoutTruncated'], isTrue);
        expect(tool.outcome!.hostData['stdout'], isNot(contains('T3B_MIDDLE')));
      }
      final consoleHost = find.byType(WorkbenchConsole);
      await _terminalTap(
        tester,
        find.descendant(of: consoleHost, matching: find.text('Middle')),
      );
      await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
      final historicalEngine = _projectionEngine(tester, consoleHost);
      final historicalBuffer = _terminalBuffer(historicalEngine);
      final residents = console.residentPresentations;
      expect(residents, hasLength(2));
      await _breadcrumb(tester, 'project-breadcrumb');
      await _terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'Session departure releases the entire resident working set',
      );
      expect(consoleHost, findsNothing);
      expect(console.residentPresentations, isEmpty);
      expect(residents.every((resident) => !resident.access.isActive), isTrue);
      expect(outputMounts.every((mount) => !mount.mounted), isTrue);
      expect(outputTabs.every((tab) => tab.isActive), isTrue);
      expect(
        runtime.terminals.forEnvironment(environment.id).single.state,
        EnvironmentTerminalState.running,
      );
      await _terminalTap(tester, find.text(task.title));
      await _terminalTap(tester, _sessionRow(session.id));
      await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
      expect(_session(tester), same(session));
      expect(console.selectedTab, same(outputTabs.last));
      expect(console.eligibleTabs, hasLength(3));
      expect(console.residentPresentations, hasLength(1));
      expect(
        _projectionEngine(tester, consoleHost),
        isNot(same(historicalEngine)),
      );
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        historicalBuffer,
      );
      await selectTab(outputTabs.first);
      await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
      expect(console.residentPresentations, hasLength(2));
      expect(
        _projectionEngine(tester, consoleHost),
        isNot(same(outputEngines.first)),
      );
      expect(residents.every((resident) => !resident.access.isActive), isTrue);
      expect(fixture.runIds.values, [runId]);
      expect(children, hasLength(2));
      final inventory = await _git(fixture.source, [
        'worktree',
        'list',
        '--porcelain',
      ]);
      final marker = await File('$worktree/.git').readAsBytes();
      final exiting = tester.binding.handleRequestAppExit();
      await _expectActiveWorkExitConfirmation(tester);
      await _terminalTap(tester, find.text('Exit ADELE'));
      expect(await exiting, AppExitResponse.exit);
      expect(console.residentPresentations, isEmpty);
      expect(commandBackend.connection!.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());

      // Fresh host, Project, backend and EVC. Git is not installed at all; history
      // must not restore an Environment or obtain process/execution authority.
      final freshRootParent = await Directory(
        '${fixture.directory.path}/fresh',
      ).create();
      final freshRoot = await prepared.copyInstallations(freshRootParent);
      await Directory(
        '${freshRoot.path}/$_gitPluginId',
      ).delete(recursive: true);
      final ids = _NoReopenIds();
      final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
      addTearDown(fresh.close);
      await fixture.launch(
        tester,
        prepared,
        root: freshRoot,
        usingRuntime: fresh,
        usingRunIds: ids,
      );
      expect(
        fresh.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      expect(fresh.registry.providersFor(modelProviderCapability), isEmpty);
      expect(
        fresh.plugins.backends.any(
          (backend) => backend.installation.metadata.id.value == _gitPluginId,
        ),
        isFalse,
      );
      await _tap(tester, 'Open Local Directory...');
      await _pumpUntil(tester, () => fixture.shell(tester).project != null);
      expect(fixture.shell(tester).project!.id, project.id);
      expect(fixture.shell(tester).project, isNot(same(project)));
      await _tap(tester, task.title);
      await _openSession(tester, session.id);
      await _terminalUntil(
        tester,
        () =>
            find
                .descendant(
                  of: _chatView(),
                  matching: find.textContaining('Run Command:'),
                )
                .evaluate()
                .length ==
            2,
        'historical Chat compact occurrences',
      );
      final freshConsole = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(freshConsole.eligibleTabs, isEmpty);
      final replacement = fresh.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == _commandPluginId,
      );
      expect(replacement.connection, isNot(same(commandBackend.connection)));
      for (var index = 0; index < 2; index++) {
        await _terminalTap(
          tester,
          find
              .ancestor(
                of: find
                    .descendant(
                      of: _chatView(),
                      matching: find.textContaining('Run Command:'),
                    )
                    .at(index),
                matching: find.byType(TextButton),
              )
              .first,
        );
        final inspection = find.byType(ToolActivityInspectionHost).first;
        await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
        expect(
          tester
              .widget<ToolActivityInspectionHost>(inspection)
              .source
              .snapshot
              .id
              .value,
          captures[index].invocationId,
        );
        await _terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        await _projectionText(
          tester,
          find.byType(WorkbenchConsole),
          'T3B_AFTER_CLOSE',
        );
        expect(freshConsole.eligibleTabs, hasLength(index + 1));
        await _terminalTap(
          tester,
          find.descendant(
            of: find.byType(WorkbenchConsole),
            matching: find.text('Beginning'),
          ),
        );
        await _projectionText(
          tester,
          find.byType(WorkbenchConsole),
          'T3B_PID=${children[index].pid}',
        );
        expect(
          _terminalBuffer(
            _projectionEngine(tester, find.byType(WorkbenchConsole)),
          ),
          isNot(contains('T3B_PID=${children[1 - index].pid}')),
        );
        final freshCapture = _PresentedCapture(
          CommandOutputServiceClient(
            replacement.connection!.channelFor(
              replacement.connection!.defaultConfigurationContext,
              commandOutputServiceId,
            ),
          ),
          session.id.value,
          runId.value,
          captures[index].invocationId,
        );
        final state = await freshCapture.state();
        expect(
          (
            state.state,
            state.version,
            state.highWater,
            state.totalCodeUnits,
            state.exitCode,
          ),
          (
            'complete',
            completed[index].version,
            completed[index].highWater,
            completed[index].totalCodeUnits,
            23,
          ),
        );
        await _terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
      }
      expect(ids.calls, 0);
      expect(outbound, hasLength(3));
      expect(children, hasLength(2));
      expect(
        fresh.lifecycle.environmentRuntime.currentMaterialization(
          environment.id,
        ),
        isNull,
      );
      expect(fresh.terminals.forEnvironment(environment.id), isEmpty);
      expect(
        await _git(fixture.source, ['worktree', 'list', '--porcelain']),
        inventory,
      );
      expect(await File('$worktree/.git').readAsBytes(), marker);
      expect(tester.takeException(), isNull);
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'T2 installed Terminal palette and + menu keep real shells across tabs and Session navigation',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1400, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await _ProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      final helper = await prepared.installTerminal(root);
      await prepared.installReview(root, stalledExit: true);
      final launcher = await fixture.isolatedRuntime(prepared);
      final home = Directory('${fixture.directory.path}/home');
      await fixture.launch(
        tester,
        prepared,
        root: root,
        dartaotruntimeExecutable: launcher,
        exitPreflightThreshold: const Duration(milliseconds: 100),
        startupArguments: {
          _gitPluginId: ['--pty-helper=${helper.path}'],
        },
      );
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      final installed = runtime.plugins.catalog!.installations.singleWhere(
        (entry) => entry.metadata.id.value == _terminalPluginId,
      );
      expect(installed.backendArtifactUri, isNull);
      expect(
        installed.frontend!.artifactUri,
        File('${root.path}/$_terminalPluginId/frontend.evc').uri,
      );
      final commands = CommandResolver(runtime.extensions);
      final commandId = CommandId('$_terminalPluginId.new-terminal');
      await _terminalUntil(
        tester,
        () =>
            runtime.extensions
                .discover(consoleContributions)
                .any(
                  (entry) => entry.id.value == '$_terminalPluginId.console',
                ) &&
            commands.discover().any((entry) => entry.id == commandId),
        'prepared stock console and Command registrations',
      );
      final newTerminal = commands.resolve(commandId);
      expect(
        newTerminal.binding.id,
        ExtensionId('$_terminalPluginId.command.new-terminal'),
      );
      expect(newTerminal.label, 'New Terminal');

      Future<void> expectHiddenNewTerminal() async {
        expect(newTerminal.availability, CommandAvailability.hidden);
        await _terminalTap(
          tester,
          find.byKey(const ValueKey('command-palette-button')),
        );
        expect(find.byType(CommandPalette), findsOneWidget);
        expect(find.widgetWithText(ListTile, 'New Terminal'), findsNothing);
        expect(find.text(commandId.value), findsNothing);
        await _terminalTap(tester, find.byTooltip('Close Command Palette'));
        expect(find.byType(CommandPalette), findsNothing);
      }

      expect(
        runtime.extensions
            .discover(consoleContributions)
            .map((entry) => entry.id.value),
        contains('$_terminalPluginId.console'),
      );
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
      expect(find.byType(WorkbenchConsole), findsNothing);
      expect(fixture.shell(tester).project, isNull);
      await expectHiddenNewTerminal();
      await fixture.openTask(tester);
      final task = fixture.shell(tester).task!;
      final environment = fixture.shell(tester).environment!;
      final worktree = await Directory(
        gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
      ).resolveSymbolicLinks();
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      expect(find.byType(WorkbenchConsole), findsNothing);
      await expectHiddenNewTerminal();
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      await _tap(tester, 'New Chat Session');
      await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
      final session = _session(tester);
      expect(runtime.store.session(session.id), same(session));
      expect(
        runtime.store.requireSessionAuthority(session.id).environmentId,
        environment.id,
      );
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      final console = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(console.session, same(session));
      expect(console.eligibleTabs, isEmpty);
      expect(console.actions.single.label, 'New Terminal');
      expect(newTerminal.availability, CommandAvailability.enabled);

      await _terminalTap(tester, find.byTooltip('Hide console'));
      expect(console.visible, isFalse);
      expect(console.actions, isEmpty);
      await _terminalTap(
        tester,
        find.byKey(const ValueKey('command-palette-button')),
      );
      expect(find.byType(CommandPalette), findsOneWidget);
      final paletteAction = find.widgetWithText(ListTile, 'New Terminal');
      expect(tester.widget<ListTile>(paletteAction).enabled, isTrue);
      expect(find.text(commandId.value), findsOneWidget);
      expect(console.visible, isFalse);
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      await _terminalTap(tester, paletteAction);
      await _terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 1 &&
            find.byType(TerminalView).evaluate().isNotEmpty,
        'palette reveals console and creates the first stock Terminal',
      );
      final first = runtime.terminals.forEnvironment(environment.id).single;
      final firstEngine = _terminalEngine(tester);
      final firstTab = console.eligibleTabs.single;
      expect(find.byType(CommandPalette), findsNothing);
      expect(console.visible, isTrue);
      expect(console.selectedTab, same(firstTab));
      expect(firstTab.metadata.title, 'Terminal 1');
      expect(first.environmentId, environment.id);
      expect(
        first.request.launchKind,
        EnvironmentTerminalLaunchKind.defaultShell,
      );
      expect(first.request.program, isNull);
      expect(first.request.arguments, isEmpty);
      expect(first.request.relativeWorkingDirectory, '');
      expect(_terminalTab('Terminal 1'), findsOneWidget);
      final materialization = runtime.lifecycle.environmentRuntime
          .currentMaterialization(environment.id)!;
      expect(materialization.provider, isA<GeneratedEnvironmentProvider>());
      expect(materialization.validateBinding, returnsNormally);

      // Separate one-shot FIFOs prevent a previous writer's EOF from consuming
      // the next handshake before the next hidden output request is sent.
      await _terminalCommand(
        tester,
        'stty -echo; PS1=; T2_VALUE=first; mkfifo t2-title-1 t2-title-2 t2-exit; '
        r'''(for gate in 1 2; do IFS= read -r n < "t2-title-$gate"; printf '\033]0;First title %s\007\nHIDDEN_FIRST=%s\n' "$n" "$n"; done) & '''
        r'''printf '\nFIRST_PID=%s\nFIRST_CWD=%s\nFIRST_HOME=%s\nFIRST_SHELL=%s\nFIRST_READY\n' "$$" "$PWD" "$HOME" "$SHELL"''',
      );
      await _terminalText(tester, firstEngine, 'FIRST_READY');
      expect(_terminalBuffer(firstEngine), contains('FIRST_CWD=$worktree\n'));
      expect(
        _terminalBuffer(firstEngine),
        contains('FIRST_HOME=${home.path}\n'),
      );
      expect(_terminalBuffer(firstEngine), contains('FIRST_SHELL=/bin/sh\n'));
      final firstPid = _terminalPid(firstEngine, 'FIRST');
      final firstHelperPid = await _terminalParentPid(firstPid);
      expect(
        await _terminalParentPid(firstHelperPid),
        runtime.plugins.host!.processId,
      );
      expect(
        (await File('/proc/$firstPid/cmdline').readAsString()).split('\u0000'),
        ['/bin/sh', '-i', ''],
      );
      // Native keyboard input, not direct owner.write or emulator injection.
      for (final (key, character) in [
        (LogicalKeyboardKey.keyP, 'p'),
        (LogicalKeyboardKey.keyW, 'w'),
        (LogicalKeyboardKey.keyD, 'd'),
      ]) {
        await tester.sendKeyEvent(key, character: character);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _terminalText(tester, firstEngine, worktree);

      final oldColumns = firstEngine.viewWidth;
      await tester.binding.setSurfaceSize(const Size(1100, 1000));
      await tester.pump();
      expect(firstEngine.viewWidth, lessThan(oldColumns));
      final size = '${firstEngine.viewHeight} ${firstEngine.viewWidth}';
      // Ask the actual PTY for geometry; shell-specific SIGWINCH trap timing
      // while waiting for interactive input is not part of the contract.
      await _terminalCommand(
        tester,
        r'''printf '\nSTTY=%s\n' "$(stty size)"''',
      );
      await _terminalText(tester, firstEngine, 'STTY=$size');

      await _newTerminal(tester);
      await _terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 2 &&
            find.byType(TerminalView).evaluate().isNotEmpty &&
            !identical(_terminalEngine(tester), firstEngine),
        'independent second shell',
      );
      final second = runtime.terminals.forEnvironment(environment.id).last;
      final secondEngine = _terminalEngine(tester);
      expect(second, isNot(same(first)));
      expect(second.surface, isNot(same(first.surface)));
      expect(second.environmentId, environment.id);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      expect(console.eligibleTabs, hasLength(2));
      expect(console.eligibleTabs.first, same(firstTab));
      expect(console.selectedTab, same(console.eligibleTabs.last));
      expect(console.selectedTab!.metadata.title, 'Terminal 2');
      expect(_terminalTab('Terminal 1'), findsOneWidget);
      expect(_terminalTab('Terminal 2'), findsOneWidget);
      await _terminalCommand(
        tester,
        r'''stty -echo; PS1=; printf '\nSECOND_INHERITED=%s\n' "${T2_VALUE-unset}"; T2_VALUE=second; printf 'SECOND_PID=%s\nSECOND_CWD=%s\nSECOND_READY\n' "$$" "$PWD"''',
      );
      await _terminalText(tester, secondEngine, 'SECOND_READY');
      expect(_terminalBuffer(secondEngine), contains('SECOND_CWD=$worktree\n'));
      expect(
        _terminalBuffer(secondEngine),
        contains('SECOND_INHERITED=unset\n'),
      );
      expect(_terminalBuffer(secondEngine), isNot(contains('FIRST_READY')));
      expect(_terminalBuffer(firstEngine), isNot(contains('SECOND_READY')));
      final secondPid = _terminalPid(secondEngine, 'SECOND');
      final secondHelperPid = await _terminalParentPid(secondPid);
      expect(secondPid, isNot(firstPid));
      expect(
        await _terminalParentPid(secondHelperPid),
        runtime.plugins.host!.processId,
      );
      expect(firstEngine.listeners, isEmpty);
      final cancelledExit = _requestExitWithStalledCheck(tester);
      await _expectIncompleteExitConfirmation(tester);
      expect(find.text('Exit with active work?'), findsNothing);
      await _terminalTap(tester, find.text('Keep Working'));
      expect(await cancelledExit, AppExitResponse.cancel);
      expect(runtime.store.session(session.id), same(session));
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      expect(_terminalEngine(tester), same(secondEngine));
      expect(first.shellCompleted, isFalse);
      expect(second.shellCompleted, isFalse);
      expect(newTerminal.binding.validate, returnsNormally);
      await File(
        '$worktree/t2-title-1',
      ).writeAsString('1\n').timeout(const Duration(seconds: 15));
      await _terminalText(tester, firstEngine, 'HIDDEN_FIRST=1');
      await _terminalUntil(
        tester,
        () => _terminalTab('First title 1').evaluate().isNotEmpty,
        'hidden tab title follows OSC',
      );
      expect(_terminalEngine(tester), same(secondEngine));

      await _terminalTap(tester, find.byTooltip('Hide console'));
      expect(find.byType(TerminalView), findsNothing);
      await File(
        '$worktree/t2-title-2',
      ).writeAsString('2\n').timeout(const Duration(seconds: 15));
      await _terminalText(tester, firstEngine, 'HIDDEN_FIRST=2');
      expect(first.title, 'First title 2');
      await _terminalTap(tester, find.byTooltip('Show console'));
      await _terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'show retained console',
      );
      expect(_terminalEngine(tester), same(secondEngine));
      expect(_terminalTab('First title 2'), findsOneWidget);

      await _breadcrumb(tester, 'task-breadcrumb');
      await _terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'Task Browser navigation',
      );
      expect(find.byType(TerminalView), findsNothing);
      expect(find.byType(WorkbenchConsole), findsNothing);
      await expectHiddenNewTerminal();
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await _terminalTap(tester, _sessionRow(session.id));
      await _terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'same Session console',
      );
      expect(_session(tester), same(session));
      expect(_terminalEngine(tester), same(secondEngine));
      await _breadcrumb(tester, 'task-breadcrumb');
      await _terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'browse sibling Session',
      );
      await _terminalTap(tester, find.text('New Chat Session'));
      await _terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'same Environment sibling Session console',
      );
      final sibling = _session(tester);
      expect(sibling.id, isNot(session.id));
      expect(_terminalTab('First title 2'), findsOneWidget);
      expect(_terminalTab('Terminal 2'), findsOneWidget);
      await _terminalTap(tester, _terminalTab('First title 2'));
      expect(_terminalEngine(tester), same(firstEngine));

      await _breadcrumb(tester, 'project-breadcrumb');
      await _terminalUntil(
        tester,
        () => fixture.shell(tester).task == null,
        'Project browser',
      );
      await fixture.createTask(tester, 'Other Terminal Environment');
      final otherEnvironment = fixture.shell(tester).environment!;
      await _tap(tester, 'New Chat Session');
      await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
      final otherSession = _session(tester);
      expect(find.byType(TerminalView), findsNothing);
      expect(console.eligibleTabs, isEmpty);
      expect(_terminalTab('First title 2'), findsNothing);
      expect(_terminalTab('Terminal 2'), findsNothing);
      expect(runtime.terminals.forEnvironment(otherEnvironment.id), isEmpty);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await _breadcrumb(tester, 'project-breadcrumb');
      await _terminalUntil(
        tester,
        () => fixture.shell(tester).task == null,
        'return to original Task',
      );
      await _terminalTap(tester, find.text(task.title));
      await _terminalUntil(
        tester,
        () => _sessionRow(session.id).evaluate().isNotEmpty,
        'original Session row',
      );
      await _terminalTap(tester, _sessionRow(session.id));
      await _terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'original Environment console',
      );
      expect(_terminalEngine(tester), same(secondEngine));
      expect(
        runtime.lifecycle.environmentRuntime.currentMaterialization(
          environment.id,
        ),
        same(materialization),
      );
      await _terminalTap(tester, _terminalTab('First title 2'));
      expect(_terminalEngine(tester), same(firstEngine));
      await _terminalCommand(
        tester,
        r'''printf '\nFIRST_STILL=%s:%s\n' "$$" "$T2_VALUE"''',
      );
      await _terminalText(tester, firstEngine, 'FIRST_STILL=$firstPid:first');
      expect(_terminalBuffer(firstEngine), contains('HIDDEN_FIRST=2\n'));
      await _terminalTap(tester, _terminalTab('Terminal 2'));
      expect(_terminalEngine(tester), same(secondEngine));

      await _terminalTap(tester, find.byTooltip('Close Terminal 2'));
      await _terminalUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'live shell close confirmation',
      );
      await _terminalTap(tester, find.text('Cancel'));
      expect(second.state, EnvironmentTerminalState.running);
      expect(await Directory('/proc/$secondPid').exists(), isTrue);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await _terminalCommand(
        tester,
        r'''printf '\nSECOND_STILL=%s:%s\n' "$$" "$T2_VALUE"''',
      );
      await _terminalText(
        tester,
        secondEngine,
        'SECOND_STILL=$secondPid:second',
      );
      await _terminalTap(tester, find.byTooltip('Close Terminal 2'));
      await _terminalUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'confirmed shell close',
      );
      await _terminalTap(tester, find.text('Close'));
      await _terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 1 &&
            second.cleanupSettled,
        'only confirmed shell removed',
      );
      expect(second.surface.isDisposed, isTrue);
      expect(second.cleanupError, isNull);
      expect(first.state, EnvironmentTerminalState.running);
      await _terminalReaped(tester, [secondPid, secondHelperPid]);

      await _terminalCommand(
        tester,
        r'''printf '\nEXIT_ARMED\n'; IFS= read -r finish < t2-exit; exit 23''',
      );
      await _terminalText(tester, firstEngine, 'EXIT_ARMED');

      // No mounted Console observes this exit. The retained stock policy must
      // remove the tab and owner from actual shell completion, not view disposal.
      await _breadcrumb(tester, 'task-breadcrumb');
      await _terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'hide console before actual shell exit',
      );
      expect(find.byType(TerminalView), findsNothing);
      await File(
        '$worktree/t2-exit',
      ).writeAsString('exit\n').timeout(const Duration(seconds: 15));
      await _terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).isEmpty &&
            first.cleanupSettled,
        'hidden shell exit automatically removes tab',
      );
      expect(
        first.completion!.termination,
        EnvironmentTerminalTermination.exited,
      );
      expect(first.completion!.exitCode, 23);
      expect(first.surface.isDisposed, isTrue);
      expect(first.cleanupError, isNull);
      await _terminalReaped(tester, [firstPid, firstHelperPid]);
      await _terminalTap(tester, _sessionRow(session.id));
      await _terminalUntil(
        tester,
        () => _composer().evaluate().isNotEmpty,
        'reopen without automatic shell replacement',
      );
      expect(find.byType(TerminalView), findsNothing);
      expect(_terminalTab('First title 2'), findsNothing);
      expect(_terminalTab('Terminal 2'), findsNothing);
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      expect(console.eligibleTabs, isEmpty);
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
      expect(fixture.runIds.values, isEmpty);
      for (final retained in [session, sibling, otherSession]) {
        expect(runtime.store.runsForSession(retained.id), isEmpty);
      }
      expect(tester.takeException(), isNull);
      // /proc reaping is fixture evidence, not canonical shell-exit evidence.
      // The force-closed second shell still contributes conservative exit risk.
      expect(second.cleanupSucceeded, isTrue);
      expect(second.shellCompleted, isFalse);
      expect(second.hasExitRisk, isTrue);
      expect(first.cleanupSucceeded, isTrue);
      expect(first.shellCompleted, isTrue);
      expect(first.hasExitRisk, isFalse);
      expect(runtime.terminals.hasActiveWork, isTrue);
      final exiting = _requestExitWithStalledCheck(tester);
      await _expectIncompleteExitConfirmation(tester);
      await _terminalTap(tester, find.text('Exit Anyway'));
      await _expectActiveWorkExitConfirmation(tester);
      await _terminalTap(tester, find.text('Exit ADELE'));
      expect(
        await exiting.timeout(const Duration(seconds: 15)),
        AppExitResponse.exit,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(seconds: 90)),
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
        final fixture = await _ProductFixture.create();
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
            expect(body['instructions'], contains(_agentsText));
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
        final chat = _chatClient(connection);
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
        expect(patchApproval.toolId, '$_filesystemPluginId.apply-patch');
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
          await _openSession(tester, session.id);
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
              '$_commandPluginId.run-command',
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
          await _openSession(tester, session.id);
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
        final inventory = await _git(fixture.source, [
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
        final ids = _NoReopenIds();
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
        final freshChat = _chatClient(freshChatConnection);
        final restoredChat = await freshChat.snapshot(session.id.value);
        expect(
          restoredChat.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
          canonical.entries.map(
            (entry) => (entry.id, entry.role, entry.content, entry.runId),
          ),
        );
        await _openSession(tester, session.id);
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
          await _git(fixture.source, ['worktree', 'list', '--porcelain']),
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
        await _openSession(tester, sibling.id);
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
        await _openSession(tester, otherSession.id);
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
      final fixture = await _ProductFixture.create();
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
        final chat = _chatClient(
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
        expect(approval.toolId, '$_commandPluginId.run-command');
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

        final ids = _NoReopenIds();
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
        final restoredChat = _chatClient(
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
        await _openSession(tester, session.id);
        await _pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(_session(tester), same(restoredSession));
        expect(_chatView(), findsOneWidget);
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
        await _openSession(tester, sibling.id);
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
        await _openSession(tester, session.id);
        await _pumpUntil(
          tester,
          () => find.text(interrupted).evaluate().isNotEmpty,
        );
        expect(find.byType(InspectionHost), findsNothing);
        expect(find.text(_siblingPrompt), findsNothing);
        // The retired approval callback cannot acquire the fresh Session owner.
        liveStatus.onDecision(approval, true);
        liveStatus.onDecision(approval, false);
        await _composerFrames(tester);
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
      final fixture = await _ProductFixture.create();
      final root = await prepared.copyInstallations(
        fixture.directory,
        withAgent: true,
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
        expectWire(original, _agentsText);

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
        final chat = _chatClient(backend(_chatPluginId));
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
      final fixture = await _ProductFixture.create();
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
          withAgent: true,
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
          await _settingsSection(tester, 'Agents');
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
        await _composerFrames(tester);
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
        final chat = _chatClient(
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
        await _openSession(tester, session.id);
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
        await _composerFrames(tester);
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
        await _openSession(tester, session.id);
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
        final fixture = await _ProductFixture.create();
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
          final chat = _chatClient(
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
          await _composerFrames(tester);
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
            await _composerFrames(tester);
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
          await _composerFrames(tester);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await _composerFrames(tester);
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
        final fixture = await _ProductFixture.create();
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
        final chat = _chatClient(connection);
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
        await _openSession(tester, session.id);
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
        final fixture = await _ProductFixture.create();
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
            await prepared.installReview(root, stalledExit: true);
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
          final chat = _chatClient(connection);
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
              tester.element(_chatView()).visitAncestorElements((element) {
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
            var exiting = _requestExitWithStalledCheck(tester).then((result) {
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
                exiting = _requestExitWithStalledCheck(tester).then((value) {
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
              await _openSession(tester, session.id);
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
              final retry = _requestExitWithStalledCheck(tester);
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

  for (final component in ['backend', 'frontend']) {
    for (final corruption in ['missing', 'corrupt']) {
      testWidgets(
        'F3g Chat $component $corruption is independent without native fallback',
        (tester) => tester.runAsync(() async {
          final fixture = await _ProductFixture.create();
          final root = await prepared.copyInstallations(fixture.directory);
          final damaged = File(
            '${root.path}/$_chatPluginId/${component == 'backend' ? 'backend.aot' : 'frontend.evc'}',
          );
          if (corruption == 'missing') {
            await damaged.delete();
          } else {
            await damaged.writeAsBytes([0, 1, 2, 3]);
          }
          await fixture.launch(tester, prepared, root: root);
          final runtime = fixture.runtime;
          final catalog = runtime.plugins.catalog!;
          expect(catalog.installations, hasLength(11));
          expect(catalog.issues, hasLength(corruption == 'missing' ? 1 : 0));
          expect(runtime.plugins.state, ApplicationPluginState.ready);
          expect(runtime.plugins.failure, isNull);
          final healthy = runtime.plugins.backends.where(
            (entry) => entry.installation.metadata.id.value != _chatPluginId,
          );
          expect(healthy, hasLength(8));
          for (final backend in healthy) {
            expect(
              backend.state,
              InstalledBackendState.active,
              reason: backend.installation.metadata.id.value,
            );
            expect(backend.connection!.isClosed, isFalse);
          }
          expect(
            runtime.extensions.discover(inferenceContextSources),
            hasLength(1),
          );
          expect(
            runtime.extensions.discover(modelToolContributions),
            hasLength(4),
          );
          _expectRequiredActivityPresentations(runtime.extensions);
          expect(
            runtime.extensions.discover(projectSelectorContributions),
            hasLength(1),
          );
          await fixture.openTask(tester);
          final task = fixture.shell(tester).task!;
          expect(
            runtime.lifecycle.environmentRuntime.currentMaterialization(
              fixture.shell(tester).environment!.id,
            ),
            isNotNull,
          );
          if (component == 'backend') {
            expect(
              runtime.extensions.discover(orchestrationStrategyContributions),
              isEmpty,
            );
            expect(
              runtime.extensions.discover(mainContentContributions),
              hasLength(2),
            );
            final backends = runtime.plugins.backends.where(
              (entry) => entry.installation.metadata.id.value == _chatPluginId,
            );
            if (corruption == 'corrupt') {
              expect(backends.single.state, InstalledBackendState.failed);
            } else {
              expect(backends, isEmpty);
            }
            expect(
              () => runtime.lifecycle.createSession(
                taskId: task.id,
                strategyId: chatStrategyId,
              ),
              throwsA(isA<OrchestrationStrategyUnavailable>()),
            );
            expect(find.text('New Chat Session'), findsNothing);
            expect(runtime.store.sessionsForTask(task.id), isEmpty);
            expect(find.byType(MainContentHost), findsNothing);
            expect(find.text('Send'), findsNothing);
          } else {
            final backend = runtime.plugins.backends.singleWhere(
              (entry) => entry.installation.metadata.id.value == _chatPluginId,
            );
            expect(backend.state, InstalledBackendState.active);
            expect(
              runtime.extensions.discover(orchestrationStrategyContributions),
              hasLength(1),
            );
            final chat = _chatClient(backend.connection!);
            // Creation is a backend strategy operation, not renderer selection.
            await _tap(tester, 'New Chat Session');
            await _pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isNotEmpty,
            );
            final session = _session(tester);
            expect(runtime.store.sessionsForTask(task.id), [same(session)]);
            await chat.configureSession(
              session.id.value,
              'Backend remains independent.',
            );
            const programmatic =
                r'Backend survives frontend failure with read_file, read\_file and stream_transport.';
            final entry = await chat.appendUserMessage(
              session.id.value,
              programmatic,
            );
            final snapshot = await chat.snapshot(session.id.value);
            expect(snapshot.entries.single.id, entry.id);
            expect(entry.content, programmatic);
            expect(snapshot.entries.single.content, programmatic);
            expect(snapshot.instructions, 'Backend remains independent.');
            expect(_composer(), findsNothing);
            // Main Content validates bytecode on activation. Both absence and
            // corruption leave no Chat registration, without a native fallback.
            expect(
              runtime.extensions.discover(mainContentContributions),
              hasLength(1),
            );
            expect(
              find.text('No Main Content is available for this Session.'),
              findsOneWidget,
            );
            await _breadcrumb(tester, 'task-breadcrumb');
            await _pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isEmpty,
            );
            await _openSession(tester, session.id);
            await _pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isNotEmpty,
            );
            expect(_session(tester), same(session));
            expect(runtime.store.sessionsForTask(task.id), [same(session)]);
            expect(runtime.store.runsForSession(session.id), isEmpty);
            expect(find.text('Send'), findsNothing);
          }
          expect(fixture.runIds.values, isEmpty);
          expect(find.text('Ask ADELE...'), findsNothing);
          expect(tester.takeException(), isNull);
          expect(
            await tester.binding.handleRequestAppExit(),
            AppExitResponse.exit,
          );
          expect(
            runtime.extensions.discover(orchestrationStrategyContributions),
            isEmpty,
          );
          expect(
            runtime.extensions.discover(mainContentContributions),
            isEmpty,
          );
          await tester.pumpWidget(const SizedBox.shrink());
        }),
        timeout: const Timeout(Duration(seconds: 45)),
      );
    }
  }

  for (final availability in [
    'Chat frontend absent with backend and editor contribution',
    'Chat backend unavailable',
    'no Main Content contributions',
  ]) {
    testWidgets(
      'actual Task Browser opens retained canonical Session: $availability',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await _ProductFixture.create();
        final resources = MainContentFixtureResources();
        addTearDown(resources.dispose);
        try {
          await fixture.launch(tester, prepared);
          await fixture.openTask(tester);
          await _tap(tester, 'New Chat Session');
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          final original = _session(tester);
          final task = fixture.shell(tester).task!;
          final environment = fixture.shell(tester).environment!;
          expect(fixture.runIds.values, isEmpty);
          await tester.binding.handleRequestAppExit();
          await tester.pumpWidget(const SizedBox.shrink());

          final root = await prepared.copyInstallations(fixture.directory);
          final backendUnavailable = availability == 'Chat backend unavailable';
          final hasEditors =
              availability ==
              'Chat frontend absent with backend and editor contribution';
          if (availability == 'no Main Content contributions') {
            await Directory(
              '${root.path}/$_sourceEditorPluginId',
            ).delete(recursive: true);
          }
          await File(
            '${root.path}/$_chatPluginId/${backendUnavailable ? 'backend.aot' : 'frontend.evc'}',
          ).delete();
          if (hasEditors) {
            await installMainContentFixture(
              installationRoot: root,
              artifact: await prepared.mainContentFixture(),
            );
          }
          final ids = _NoReopenIds();
          final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
          addTearDown(fresh.close);
          await fixture.launch(
            tester,
            prepared,
            root: root,
            usingRuntime: fresh,
            usingRunIds: ids,
            mainContentHost: resources.host,
          );
          await _tap(tester, 'Open Local Directory...');
          await _pumpUntil(tester, () => fixture.shell(tester).project != null);
          final restored = fresh.store.session(original.id)!;
          final authority = fresh.store.requireSessionAuthority(restored.id);
          expect(restored, isNot(same(original)));
          expect(restored.taskId, task.id);
          expect(restored.strategyId, original.strategyId);
          expect(authority.environmentId, environment.id);
          expect(
            fresh.lifecycle.environmentRuntime.currentMaterialization(
              environment.id,
            ),
            isNull,
          );
          await _tap(tester, task.title);
          await _pumpUntil(
            tester,
            () => _sessionRow(restored.id).evaluate().isNotEmpty,
          );
          expect(
            tester.widget<ListTile>(_sessionRow(restored.id)).onTap,
            isNotNull,
          );
          expect(
            find.text('New Chat Session'),
            backendUnavailable ? findsNothing : findsOneWidget,
          );
          if (backendUnavailable) {
            expect(
              () => fresh.lifecycle.createSession(
                taskId: task.id,
                strategyId: restored.strategyId,
              ),
              throwsA(isA<OrchestrationStrategyUnavailable>()),
            );
          }
          await _terminalTap(tester, _sessionRow(restored.id));
          await _terminalUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isNotEmpty,
            'retained canonical workspace opening',
          );
          expect(_session(tester), same(restored));
          expect(fixture.shell(tester).sessionPresented, isTrue);
          expect(fixture.shell(tester).navigationError, isNull);
          expect(fresh.store.sessionsForTask(task.id), [same(restored)]);
          expect(
            fresh.store.requireSessionAuthority(restored.id),
            same(authority),
          );
          if (hasEditors) {
            await _terminalUntil(
              tester,
              () => find.byType(CodeForge).evaluate().length == 1,
              'independent editor with absent Chat frontend',
            );
            expect(resources.editor(restored.id, 'editor-a'), isNotNull);
            expect(
              fresh.extensions.discover(mainContentContributions),
              hasLength(2),
            );
          } else if (backendUnavailable) {
            await _pumpUntil(
              tester,
              () => find.text('Frontend unavailable.').evaluate().isNotEmpty,
            );
            expect(
              fresh.extensions.discover(mainContentContributions),
              hasLength(2),
            );
          } else {
            expect(
              fresh.extensions.discover(mainContentContributions),
              isEmpty,
            );
            expect(
              find.text('No Main Content is available for this Session.'),
              findsOneWidget,
            );
          }
          expect(_composer(), findsNothing);
          expect(find.byType(RunExecutionStatus), findsNothing);
          expect(fresh.store.runsForSession(restored.id), isEmpty);
          expect(fresh.lifecycle.runActivitiesForSession(restored.id), isEmpty);
          expect(
            fresh.lifecycle.environmentRuntime.currentMaterialization(
              environment.id,
            ),
            isNull,
          );
          expect(ids.calls, 0);
          expect(fixture.runIds.values, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          // Real backend cleanup must finish before fake-async auto-disposal.
          await tester.binding.handleRequestAppExit().timeout(
            const Duration(seconds: 30),
          );
          await tester.pumpWidget(const SizedBox.shrink());
        }
      }),
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }

  // Preserve the focused installed-tool startup regression while using the same
  // prepared AOT artifacts, rather than reintroducing semantic fallbacks.
  for (final pluginId in [
    _searchPluginId,
    _filesystemPluginId,
    _commandPluginId,
  ]) {
    test(
      '$pluginId failure preserves installed Chat and sibling backends',
      () async {
        final runtime = AdeleRuntime();
        final configuration = await Directory.systemTemp.createTemp(
          'installed-tool-configuration-',
        );
        final storage = _UnusedCredentialStorage();
        final credentials = CredentialService(storage);
        GlobalSettingsService? settings;
        RecordCredentialService? associations;
        addTearDown(() async {
          await runtime.close();
          await associations?.close();
          await settings?.close();
          await credentials.close();
          await configuration.delete(recursive: true);
        });
        runtime.plugins.configureSettingsLoader(
          (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
        );
        runtime.plugins.configureRecordsLoader((catalog, installation) async {
          settings ??= GlobalSettingsService(
            catalog: catalog.settings,
            records: catalog.records,
            roots: PlatformStorageRoots(
              operatingSystem: Platform.operatingSystem,
              configurationRoot: '${configuration.path}/config',
              localStateRoot: '${configuration.path}/state',
              localDataRoot: '${configuration.path}/data',
              cacheRoot: '${configuration.path}/cache',
            ),
          );
          associations ??= RecordCredentialService(
            settings: settings!,
            credentials: credentials,
          );
          return settings!.loadStartupRecords(catalog, installation);
        });
        runtime.plugins.configureCredentialAssociations(() => associations!);
        await prepared.start(
          runtime,
          startupArguments: {
            pluginId: ['unexpected-test-argument'],
          },
        );
        expect(runtime.plugins.state, ApplicationPluginState.ready);
        expect(runtime.plugins.backends, hasLength(9));
        for (final backend in runtime.plugins.backends) {
          expect(
            backend.state,
            backend.installation.metadata.id.value == pluginId
                ? InstalledBackendState.failed
                : InstalledBackendState.active,
          );
        }
        expect(
          runtime.extensions
              .discover(orchestrationStrategyContributions)
              .single
              .value
              .strategyId,
          chatStrategyId,
        );
        expect(
          runtime.extensions
              .discover(modelToolContributions)
              .map((entry) => entry.id.value),
          unorderedEquals([
            for (final id in [
              _searchPluginId,
              _filesystemPluginId,
              _commandPluginId,
            ])
              if (id != pluginId) '$id.model-tools',
            if (pluginId != _commandPluginId) '$_commandPluginId.output-search',
          ]),
        );
        expect(
          runtime.extensions.discover(inferenceContextSources),
          hasLength(1),
        );
        expect(
          runtime.registry.providersFor(environmentProviderCapability),
          hasLength(1),
        );
        expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
        expect(storage.calls, 0);
      },
    );
  }
}

final class _UnusedCredentialStorage extends Fake
    implements CredentialStorageAdapter {
  var calls = 0;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls++;
    throw StateError('The empty startup fixture must not access credentials.');
  }
}

final class _PresentationProcess {
  _PresentationProcess(this.socket)
    : lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );

  final Socket socket;
  final StreamIterator<String> lines;
  int? pid;
  bool exited = false;
  late String workingDirectory;

  Future<void> stage(String stage) async {
    expect(await lines.moveNext().timeout(const Duration(seconds: 15)), isTrue);
    final parts = lines.current.split(':');
    expect(parts.first, stage);
    pid = int.parse(parts[1]);
    workingDirectory = parts.skip(2).join(':');
  }

  void release(String stage) => socket.writeln(stage);
  Future<bool> isAlive() => Directory('/proc/$pid').exists();
}

final class _PresentedCapture {
  const _PresentedCapture(
    this.client,
    this.sessionId,
    this.runId,
    this.invocationId,
  );
  final CommandOutputServiceClient client;
  final String sessionId;
  final String runId;
  final String invocationId;

  Future<CommandCaptureState> state() => client
      .getState(sessionId, runId, invocationId)
      .timeout(const Duration(seconds: 15));

  Future<String> tail() async {
    final page = await client
        .readBefore(
          sessionId,
          runId,
          invocationId,
          null,
          commandOutputPageChunks,
          commandOutputPageCodeUnits,
        )
        .timeout(const Duration(seconds: 15));
    return page.chunks.map((chunk) => chunk.text).join();
  }
}

Finder _projectionView(Finder parent) =>
    find.descendant(of: parent, matching: find.byType(TerminalView));

void _expectOutputPainted(WidgetTester tester, Finder parent, String text) {
  final view = _projectionView(parent);
  final buffer = tester.widget<TerminalView>(view).terminal.buffer;
  final row = List.generate(
    buffer.height,
    (index) => index,
  ).singleWhere((index) => buffer.lines[index].getText().contains(text));
  final render = tester.state<TerminalViewState>(view).renderTerminal;
  final top = render.getOffset(CellOffset(0, row)).dy;
  expect(top, greaterThanOrEqualTo(-0.01));
  expect(top + render.lineHeight, lessThanOrEqualTo(render.size.height + 0.01));
}

Terminal _projectionEngine(WidgetTester tester, Finder parent) =>
    tester
            .widget<TerminalView>(_projectionView(parent))
            .terminal
            .buffer
            .terminal
        as Terminal;

Future<void> _projectionText(
  WidgetTester tester,
  Finder parent,
  String text,
) async {
  try {
    await _terminalUntil(tester, () {
      final views = _projectionView(parent).evaluate();
      return views.length == 1 &&
          find
              .descendant(
                of: parent,
                matching: find.text('Replaying output...'),
              )
              .evaluate()
              .isEmpty &&
          _terminalBuffer(_projectionEngine(tester, parent)).contains(text);
    }, 'native projection contains $text');
  } on TestFailure {
    final labels = tester
        .widgetList<Text>(
          find.descendant(of: parent, matching: find.byType(Text)),
        )
        .map((widget) => widget.data)
        .whereType<String>()
        .join('\n');
    final views = _projectionView(parent).evaluate();
    final buffer = views.length == 1
        ? _terminalBuffer(_projectionEngine(tester, parent))
        : 'No unique projection';
    fail('Missing $text. Reader state:\n$labels\nEmulator:\n$buffer');
  }
}

Future<void> _expectSourceConfirmation(
  WidgetTester tester,
  String message,
) async {
  final dialog = find.byType(AlertDialog);
  await _terminalUntil(
    tester,
    () => dialog.evaluate().isNotEmpty,
    'Source-supplied confirmation',
  );
  expect(dialog, findsOneWidget);
  for (final text in ['Discard unsaved changes?', message]) {
    expect(
      find.descendant(of: dialog, matching: find.text(text)),
      findsOneWidget,
    );
  }
  for (final label in ['Discard', 'Cancel']) {
    expect(
      find.descendant(
        of: dialog,
        matching: find.widgetWithText(TextButton, label),
      ),
      findsOneWidget,
    );
  }
}

void _expectReviewConfirmation() {
  final dialog = find.byType(AlertDialog);
  expect(dialog, findsOneWidget);
  for (final text in [_reviewTitle, _reviewMessage]) {
    expect(
      find.descendant(of: dialog, matching: find.text(text)),
      findsOneWidget,
    );
  }
  for (final label in ['Leave review', 'Keep reviewing']) {
    expect(
      find.descendant(
        of: dialog,
        matching: find.widgetWithText(TextButton, label),
      ),
      findsOneWidget,
    );
  }
  expect(find.text('Discard unsaved changes?'), findsNothing);
  expect(find.widgetWithText(TextButton, 'Discard'), findsNothing);
  expect(
    find.descendant(
      of: dialog,
      matching: find.widgetWithText(TextButton, 'Cancel'),
    ),
    findsNothing,
  );
}

Future<void> _reviewProbe(
  WidgetTester tester,
  Session session,
  EnvironmentId environmentId,
) async {
  await _terminalUntil(
    tester,
    () => find.text('Review ${environmentId.value}').evaluate().isNotEmpty,
    'Review initializer receives canonical context without retained data',
  );
  await _terminalUntil(
    tester,
    () =>
        find
            .text(
              'View Environment: ${environmentId.value}; pane: review; arguments: 0',
            )
            .evaluate()
            .length ==
        1,
    'Review presentation receives its own captured context and empty arguments',
  );
  await _terminalTap(tester, find.widgetWithText(TextButton, 'Probe review'));
  await _terminalUntil(
    tester,
    () => find
        .text(
          'Probe: ${session.id.value}/${session.taskId.value}/${session.strategyId.value}/'
          '${environmentId.value}; pane: ; marker: review-probe; '
          'read: false/binding_unavailable',
        )
        .evaluate()
        .isNotEmpty,
    'finite Review operation receives context and arguments but no file grant',
  );
  expect(find.text('Frontend unavailable.'), findsNothing);
}

const _reviewSource = r'''
import 'package:flutter/material.dart';
import 'package:adele_ui/main_content_bridge.dart';
import 'package:adele_ui/contribution_bridge.dart';
import 'package:adele_ui/environment_access_bridge.dart';

void initializeReview() {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  if (arguments == null || arguments.isNotEmpty) return;
  final environment = context['environmentKey'];
  if (readMainContentPaneId() != '') return;
  openMainContentPane('review', 'Review $environment', false);
}

Widget reviewPane() => ReviewPane();
class ReviewPane extends StatefulWidget {
  ReviewPane();
  @override
  State<ReviewPane> createState() => ReviewPaneState();
}
class ReviewPaneState extends State<ReviewPane> {
  String result = 'Not probed';
  bool disposed = false;
  Future<void> probe() async {
    final response = await invokeContributionOperation('probe', <String, dynamic>{
      'marker': 'review-probe',
    });
    final context = response['context'];
    final session = context['sessionId'];
    final task = context['taskId'];
    final strategy = context['strategyId'];
    final environment = context['environmentKey'];
    final pane = response['paneId'];
    final marker = response['marker'];
    final read = response['read'];
    final ok = read['ok'];
    final failure = read['failure'];
    final code = failure['code'];
    final message = 'Probe: $session/$task/$strategy/$environment; pane: $pane; '
        'marker: $marker; read: $ok/$code';
    if (!disposed && readContributionArguments() != null) {
      setState(() { result = message; });
    }
  }
  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final identity = readMainContentContext();
    final environment = identity['environmentKey'];
    final pane = readMainContentPaneId();
    final arguments = readContributionArguments();
    var count = -1;
    if (arguments != null) count = arguments.length;
    return Column(children: <Widget>[
      Text('View Environment: $environment; pane: $pane; arguments: $count'),
      TextButton(onPressed: () => probe(), child: Text('Probe review')),
      Text(result),
    ]);
  }
}

Future<Map<String, dynamic>> probeReview() async {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  final pane = readMainContentPaneId();
  var marker = '';
  if (arguments != null) marker = arguments['marker'];
  final read = await readEnvironmentTextFile('lib/task_answer.dart');
  return <String, dynamic>{
    'context': context, 'paneId': pane, 'marker': marker, 'read': read,
  };
}

Future<Map<String, dynamic>> exitReview() async {
  final context = readMainContentContext();
  final arguments = readContributionArguments();
  final pane = readMainContentPaneId();
  final contextCount = context.length;
  var argumentCount = -1;
  if (arguments != null) argumentCount = arguments.length;
  final active = arguments != null;
  final accepted = await confirmContribution(<String, dynamic>{
    'title': 'Leave the review workspace?',
    'message': 'Your review session is still open. Leave it now?\n'
        'Context: $contextCount; arguments: $argumentCount; active: $active; pane: $pane.',
    'acceptLabel': 'Leave review',
    'cancelLabel': 'Keep reviewing',
  });
  return <String, dynamic>{'accepted': accepted};
}

Future<Map<String, dynamic>> stalledExitReview() async {
  await Future.delayed(const Duration(days: 1));
  return <String, dynamic>{'accepted': true};
}
''';

final class _PreparedProduct {
  _PreparedProduct(this.directory, this.root, this.dart, this.dartaotruntime);
  final Directory directory;
  final Directory root;
  final String dart;
  final String dartaotruntime;
  File get host => File('${directory.path}/host.aot');
  File get gatedChat => File('${directory.path}/gated-chat.aot');
  File get commandProcess => File('${directory.path}/command-process.aot');
  File backend(String id) => File('${root.path}/$id/backend.aot');
  Future<Directory>? _agentInstallation;
  Future<File>? _mainContentFixture;
  Future<List<int>>? _reviewFixture;
  Future<({File frontend, File helper})>? _terminalArtifacts;

  Future<File> mainContentFixture() => _mainContentFixture ??= () async {
    final artifact = File('${directory.path}/main-content.evc');
    await prepareMainContentFixture(
      repositoryRoot: Directory.current.parent,
      artifact: artifact,
    );
    return artifact;
  }();

  Future<void> installReview(Directory root, {bool stalledExit = false}) async {
    final installed = await Directory('${root.path}/$_reviewPluginId').create();
    // The pinned evaluator caches bridge types across compiler instances.
    // Compile this fixture once without types left by the stock frontends.
    final bytes = await (_reviewFixture ??= Isolate.run(() async {
      final program =
          (Compiler()
                ..addPlugin(flutterEvalPlugin)
                ..addPlugin(const MainContentDeclarations())
                ..addPlugin(const ContributionDeclarations())
                ..addPlugin(const EnvironmentAccessDeclarations())
                ..entrypoints.add(_reviewLibrary))
              .compile({
                'review_workspace': {'main.dart': _reviewSource},
                'adele_ui': {
                  for (final bridge in [
                    'main_content_bridge.dart',
                    'contribution_bridge.dart',
                    'environment_access_bridge.dart',
                  ])
                    bridge: await File(
                      '../packages/ui/lib/$bridge',
                    ).readAsString(),
                },
              });
      return program.write();
    }));
    await File('${installed.path}/frontend.evc').writeAsBytes(bytes);
    await File(
      '${installed.path}/adele_plugin.installation.json',
    ).writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': _reviewPluginId,
          'version': '1',
          'displayName': 'Review',
        },
        'components': {
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': [
              {
                'role': 'mainContent',
                'extensionId': '$_reviewPluginId.main-content',
                'order': 400,
                'library': _reviewLibrary,
                'initialize': 'initializeReview',
                'entrypoint': 'reviewPane',
                'operations': {
                  'probe': 'probeReview',
                  'exit': stalledExit ? 'stalledExitReview' : 'exitReview',
                },
                'exitOperation': 'exit',
              },
            ],
          },
        },
      }),
    );
  }

  static Future<_PreparedProduct> prepare() async {
    final repository = Directory.current.parent;
    final directory = await Directory.systemTemp.createTemp(
      'adele-normal-chatgpt-aot-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final root = await Directory('${directory.path}/installed').create();
    final dart = _dartExecutable();
    final runtime = File.fromUri(
      File(dart).parent.uri.resolve(
        Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
      ),
    ).path;
    final result = _PreparedProduct(directory, root, dart, runtime);
    const entrypoints = {
      _gitPluginId: 'plugins/git/packages/backend/bin/git_backend.dart',
      _agentsMdPluginId:
          'plugins/agents_md/packages/backend/bin/agents_md_backend.dart',
      _searchPluginId:
          'plugins/search_tools/packages/backend/bin/search_tools_backend.dart',
      _filesystemPluginId:
          'plugins/filesystem_tools/packages/backend/bin/filesystem_tools_backend.dart',
      _commandPluginId:
          'plugins/command_tools/packages/backend/bin/command_tools_backend.dart',
      _policyPluginId:
          'plugins/conservative_tool_policy/packages/backend/bin/conservative_tool_policy_backend.dart',
      _openAiPluginId:
          'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
      _chatPluginId:
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
      _localDirectoryProjectPluginId:
          'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
    };
    for (final id in [
      ...entrypoints.keys,
      _taskBrowserPluginId,
      _sourceEditorPluginId,
    ]) {
      final installed = await Directory('${root.path}/$id').create();
      if (id == _policyPluginId) {
        await publishStockPluginInstallation(
          repositoryRoot: repository,
          installationDirectory: installed,
          pluginId: id,
          displayName: 'Conservative Tool Policy',
          backend: true,
        );
        continue;
      }
      if (id == _sourceEditorPluginId || id == _openAiPluginId) continue;
      await File(
        '${installed.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {'id': id, 'version': '1.0.0', 'displayName': id},
          'components': {
            if (entrypoints.containsKey(id))
              'backend': {'artifact': 'backend.aot'},
            if (stockFrontendDescriptors.containsKey(id) ||
                stockFrontendExtensionDescriptors.containsKey(id))
              'frontend': {
                'artifact': 'frontend.evc',
                'presentations': stockFrontendDescriptors[id] ?? const [],
                'extensions': ?stockFrontendExtensionDescriptors[id],
              },
          },
        }),
      );
    }
    await compileChatFrontend(
      repositoryRoot: repository,
      artifact: File('${root.path}/$_chatPluginId/frontend.evc'),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: Directory('${root.path}/$_chatPluginId'),
      pluginId: _chatPluginId,
      displayName: 'Chat',
      backend: true,
      frontend: true,
    );
    await File('${root.path}/$_taskBrowserPluginId/frontend.evc').writeAsBytes(
      await compileTaskBrowserFrontend(repositoryRoot: repository),
    );
    await File('${root.path}/$_sourceEditorPluginId/frontend.evc').writeAsBytes(
      await compileSourceEditorFrontend(repositoryRoot: repository),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: Directory('${root.path}/$_sourceEditorPluginId'),
      pluginId: _sourceEditorPluginId,
      displayName: 'Source',
      frontend: true,
    );
    await File(
      '${root.path}/$_localDirectoryProjectPluginId/frontend.evc',
    ).writeAsBytes(
      await compileLocalDirectoryProjectFrontend(repositoryRoot: repository),
    );
    await File('${root.path}/$_openAiPluginId/frontend.evc').writeAsBytes(
      await compileOpenAiActivityFrontend(repositoryRoot: repository),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: Directory('${root.path}/$_openAiPluginId'),
      pluginId: _openAiPluginId,
      displayName: 'OpenAI',
      backend: true,
      frontend: true,
    );
    for (final (id, frontend) in [
      (_filesystemPluginId, ToolInspectionFrontend.filesystem),
      (_commandPluginId, ToolInspectionFrontend.command),
    ]) {
      await compileToolInspectionFrontend(
        repositoryRoot: repository,
        artifact: File('${root.path}/$id/frontend.evc'),
        frontend: frontend,
      );
    }
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      artifact: result.host,
      stage: 'normal-chatgpt-host',
    );
    for (final entry in entrypoints.entries) {
      await compileAotSnapshot(
        dartExecutable: dart,
        workingDirectory: repository,
        entrypoint: entry.value,
        artifact: result.backend(entry.key),
        stage: 'normal-chatgpt-${entry.key}',
      );
    }
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint: 'app/test/support/gated_chat_backend.dart',
      artifact: result.gatedChat,
      stage: 'normal-chatgpt-gated-storage',
    );
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint: 'app/test/fixtures/command_output_process.dart',
      artifact: result.commandProcess,
      stage: 'normal-chatgpt-command-process',
    );
    return result;
  }

  Future<void> start(
    AdeleRuntime runtime, {
    Directory? installationRoot,
    String? dartaotruntimeExecutable,
    Map<String, List<String>>? startupArguments,
  }) => runtime.plugins.start(
    installationRoot: (installationRoot ?? root).path,
    dartaotruntimeExecutable: dartaotruntimeExecutable ?? dartaotruntime,
    hostArtifactPath: host.path,
    startupArguments: startupArguments,
  );

  Future<Directory> _prepareAgent() async {
    final repository = Directory.current.parent;
    final agent = await Directory(
      '${directory.path}/$agentConfigurationPluginId',
    ).create();
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint:
          'plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart',
      artifact: File('${agent.path}/backend.aot'),
      stage: 'chat-agent-selection',
    );
    await publishAgentSelector(agent, repositoryRoot: repository);
    return agent;
  }

  Future<Directory> copyInstallations(
    Directory parent, {
    bool withAgent = false,
  }) async {
    final copy = await Directory('${parent.path}/installed').create();
    for (final directory in [
      ...await root.list().cast<Directory>().toList(),
      if (withAgent) await (_agentInstallation ??= _prepareAgent()),
    ]) {
      final installed = await Directory(
        '${copy.path}/${directory.uri.pathSegments.where((s) => s.isNotEmpty).last}',
      ).create();
      await for (final file in directory.list()) {
        await (file as File).copy(
          '${installed.path}/${file.uri.pathSegments.last}',
        );
      }
    }
    return copy;
  }

  Future<({File frontend, File helper})> _prepareTerminal() async {
    // Keep optional artifacts outside the stock tree copied by every case.
    final repository = Directory.current.parent;
    final frontend = File('${directory.path}/terminal.evc');
    await frontend.writeAsBytes(
      await compileTerminalFrontend(repositoryRoot: repository),
    );
    final helper = File('${directory.path}/git-pty-helper');
    await prepareGitPtyHelper(repositoryRoot: repository, output: helper);
    return (frontend: frontend, helper: helper);
  }

  Future<File> installTerminal(Directory root) async {
    final installed = await Directory(
      '${root.path}/$_terminalPluginId',
    ).create();
    await File(
      '${installed.path}/adele_plugin.installation.json',
    ).writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': _terminalPluginId,
          'version': '1.0.0',
          'displayName': 'Terminal',
        },
        'components': {
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': stockFrontendDescriptors[_terminalPluginId]!,
            'extensions': stockFrontendExtensionDescriptors[_terminalPluginId]!,
          },
        },
      }),
    );
    final artifacts = await (_terminalArtifacts ??= _prepareTerminal());
    Future<File> privateCopy(File source, String path) async {
      final copy = await source.copy(path);
      expect(
        await FileSystemEntity.type(path, followLinks: false),
        FileSystemEntityType.file,
      );
      expect(await FileSystemEntity.identical(source.path, path), isFalse);
      expect(
        listEquals(await copy.readAsBytes(), await source.readAsBytes()),
        isTrue,
        reason: 'Installed bytes differ from ${source.path}: $path',
      );
      return copy;
    }

    await privateCopy(artifacts.frontend, '${installed.path}/frontend.evc');
    final helper = await privateCopy(
      artifacts.helper,
      '${root.path}/$_gitPluginId/git-pty-helper',
    );
    final stat = await helper.stat();
    expect(stat.size, greaterThan(0));
    expect(stat.mode & 0x49, isNot(0));
    return helper;
  }
}

final class _ProductFixture {
  _ProductFixture(this.directory, this.source);
  final Directory directory;
  final Directory source;
  final runtime = NativeAdeleRuntime(
    ids: MonotonicProductIdSource(seed: 'f3g-product'),
  );
  final runIds = _RunIds();
  late final configurationRoots = PlatformStorageRoots(
    operatingSystem: Platform.operatingSystem,
    configurationRoot: '${directory.path}/config',
    localStateRoot: '${directory.path}/state',
    localDataRoot: '${directory.path}/data',
    cacheRoot: '${directory.path}/cache',
  );

  static Future<_ProductFixture> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'adele-normal-chatgpt-run-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final source = Directory('${directory.path}/project');
    await Directory('${source.path}/lib').create(recursive: true);
    await File('${source.path}/$_sourcePath').writeAsString(_taskText);
    await File('${source.path}/AGENTS.md').writeAsString(_agentsText);
    await _git(source, ['init', '--initial-branch=main']);
    await _git(source, ['add', '.']);
    await _git(source, ['commit', '-m', 'Fixture baseline']);
    final fixture = _ProductFixture(directory, source);
    addTearDown(fixture.runtime.close);
    return fixture;
  }

  AdeleShell shell(WidgetTester tester) =>
      tester.widget<AdeleShell>(find.byType(AdeleShell));
  RunExecutionStatus status(WidgetTester tester) =>
      tester.widget<RunExecutionStatus>(find.byType(RunExecutionStatus));

  Future<String> isolatedRuntime(_PreparedProduct prepared) async {
    final home = await Directory('${directory.path}/home').create();
    // Only the child host's ambient environment changes. The stock host and
    // Git AOT entrypoints, default-shell resolution and PTY remain unmodified.
    final launcher = File('${directory.path}/dartaotruntime');
    await launcher.writeAsString(
      '#!/bin/sh\n'
      'exec /usr/bin/env -i HOME=${_shellQuote(home.path)} '
      'SHELL=/bin/sh PATH=/usr/bin:/bin LANG=C.UTF-8 '
      '${_shellQuote(prepared.dartaotruntime)} "\$@"\n',
    );
    final chmod = await Process.run('chmod', ['700', launcher.path]);
    expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
    return launcher.path;
  }

  Future<void> launch(
    WidgetTester tester,
    _PreparedProduct prepared, {
    Directory? root,
    String? dartaotruntimeExecutable,
    HttpServer? endpoint,
    NativeAdeleRuntime? usingRuntime,
    RunIdSource? usingRunIds,
    PreparedMainContentHost? mainContentHost,
    bool configureModel = true,
    Duration exitTimeout = const Duration(seconds: 30),
    Duration exitPreflightThreshold = const Duration(seconds: 5),
    Map<String, List<String>> startupArguments = const {},
  }) async {
    final runtime = usingRuntime ?? this.runtime;
    expect(
      runtime.extensions.discover(orchestrationStrategyContributions),
      isEmpty,
    );
    expect(runtime.extensions.discover(modelToolContributions), isEmpty);
    final previousPicker = FileSelectorPlatform.instance;
    final picker = _DirectoryPicker(source.path);
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = previousPicker);
    final startup = <String, List<String>>{...startupArguments};
    if (endpoint != null) {
      final credentials = File('${directory.path}/credentials.json');
      await credentials.writeAsString(
        jsonEncode({
          'version': 1,
          'instances': {
            'fixture': {
              'revision': 1,
              'credential': {
                'idToken': _idToken('f3g-fixture-account'),
                'accessToken': 'f3g-fake-access-token',
                'refreshToken': 'f3g-fake-refresh-never-used',
                'accountId': 'f3g-fixture-account',
                'fedRamp': false,
              },
            },
          },
        }),
      );
      startup[_openAiPluginId] = [
        '--chatgpt-only',
        jsonEncode({
          'credentialFile': credentials.path,
          'clientId': 'fixture',
          'instanceId': 'fixture',
          'issuer': 'http://${endpoint.address.address}:${endpoint.port}',
          'endpoint':
              'http://${endpoint.address.address}:${endpoint.port}/backend-api/codex/responses',
        }),
      ];
    }
    late Future<void> starting;
    await tester.pumpWidget(
      AdeleApplication(
        createRuntime: () => runtime,
        configurationRoots: configurationRoots,
        readChatGptConfiguration: () => configureModel
            ? const StockChatGptConfiguration(model: 'gpt-6-astra')
            : null,
        runIds: usingRunIds ?? runIds,
        mainContentHost: mainContentHost,
        exitTimeout: exitTimeout,
        exitPreflightThreshold: exitPreflightThreshold,
        bootstrapPlugins: (_) => starting = prepared.start(
          runtime,
          installationRoot: root,
          dartaotruntimeExecutable: dartaotruntimeExecutable,
          startupArguments: startup,
        ),
      ),
    );
    addTearDown(() async {
      await tester.binding.handleRequestAppExit();
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await starting;
    final hasSource = runtime.plugins.catalog!.installations.any(
      (entry) => entry.metadata.id.value == _sourceEditorPluginId,
    );
    String startupDiagnostics() => [
      'Required Tool Inspections: $_requiredToolInspections',
      'Tool Inspections: ${runtime.extensions.discover(toolActivityInspectionContributions).map((binding) => (binding.value.toolId.value, binding.id.value)).toList()}',
      'Required model-native presentation: ($_reasoningPresentationKind, $_reasoningInspectionId)',
      'Model-native presentations: ${runtime.extensions.discover(modelNativeActivityPresentationContributions).map((binding) => (binding.value.presentationKind, binding.id.value)).toList()}',
      'Required Project Selector: $_localDirectoryProjectPluginId.project-selector / dev.adele.project.local-directory',
      'Project Selectors: ${runtime.extensions.discover(projectSelectorContributions).map((binding) => (binding.id.value, binding.value.projectProviderId.value)).toList()}',
      'Required Task Browser: $_taskBrowserPluginId.task-browser',
      'Task Browsers: ${runtime.extensions.discover(taskBrowserContributions).map((binding) => binding.id.value).toList()}',
      if (hasSource) ...[
        'Required Source display: $_sourceEditorPluginId.main-content',
        'Source displays: ${runtime.extensions.discover(displaySourceFileContributions).map((binding) => binding.id.value).toList()}',
      ],
      'Plugin bootstrap: ${runtime.plugins.state}; failure: ${runtime.plugins.failure}',
      'Catalog issues: ${runtime.plugins.catalog?.issues}',
      'Backend activations: ${runtime.plugins.backends.map((backend) => (backend.installation.metadata.id.value, backend.state, backend.failure)).toList()}',
    ].join('\n');
    await _pumpUntil(
      tester,
      () =>
          runtime.extensions
              .discover(projectSelectorContributions)
              .any(
                (binding) =>
                    binding.id.value ==
                        '$_localDirectoryProjectPluginId.project-selector' &&
                    binding.value.projectProviderId.value ==
                        'dev.adele.project.local-directory',
              ) &&
          runtime.extensions
              .discover(taskBrowserContributions)
              .any(
                (binding) =>
                    binding.id.value == '$_taskBrowserPluginId.task-browser',
              ) &&
          _requiredToolInspections.entries.every(
            (required) => runtime.extensions
                .discover(toolActivityInspectionContributions)
                .any(
                  (binding) =>
                      binding.value.toolId.value == required.key &&
                      binding.id.value == required.value,
                ),
          ) &&
          runtime.extensions
              .discover(modelNativeActivityPresentationContributions)
              .any(
                (binding) =>
                    binding.value.presentationKind ==
                        _reasoningPresentationKind &&
                    binding.id.value == _reasoningInspectionId,
              ) &&
          (!hasSource ||
              runtime.extensions
                  .discover(displaySourceFileContributions)
                  .any(
                    (binding) =>
                        binding.id.value ==
                        '$_sourceEditorPluginId.main-content',
                  )),
      describeFailure: startupDiagnostics,
    );
    try {
      _expectRequiredActivityPresentations(runtime.extensions);
      expect(
        TaskBrowserResolver(runtime.extensions).resolve().id.value,
        '$_taskBrowserPluginId.task-browser',
      );
      if (hasSource) {
        expect(
          DisplaySourceFileResolver(runtime.extensions)
              .resolve(
                select: ExtensionId('$_sourceEditorPluginId.main-content'),
              )
              .id
              .value,
          '$_sourceEditorPluginId.main-content',
        );
      }
    } on Object catch (error) {
      fail('Invalid startup registrations: $error\n${startupDiagnostics()}');
    }
    expect(picker.calls, 0);
    if (usingRunIds == null) expect(runIds.values, isEmpty);
  }

  Future<void> openTask(WidgetTester tester) async {
    await _tap(tester, 'Open Local Directory...');
    await _pumpUntil(tester, () => shell(tester).project != null);
    final project = shell(tester).project!;
    expect(project.sourceLocation, source.uri);
    expect(runtime.store.project(project.id), same(project));
    expect(await File('${source.path}/.adele/data.db').exists(), isTrue);
    expect(runtime.store.tasksFor(project.id), isEmpty);
    await createTask(tester, 'Approve installed product work');
  }

  Future<void> createTask(WidgetTester tester, String title) async {
    final previous = shell(tester).task;
    await _tap(tester, 'New Task');
    expect(find.text('Task title'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, title);
    await _tap(tester, 'Create Task');
    await _pumpUntil(
      tester,
      () => shell(tester).task != null && shell(tester).task != previous,
    );
    expect(
      runtime.lifecycle.environmentRuntime.currentMaterialization(
        shell(tester).environment!.id,
      ),
      isNotNull,
    );
    expect(
      runtime.store.primaryEnvironmentFor(shell(tester).task!.id),
      same(shell(tester).environment),
    );
  }
}

ChatSessionServiceClient _chatClient(PluginBackendConnection connection) =>
    ChatSessionServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        chatSessionServiceId,
      ),
    );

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

final class _NoReopenIds implements ProductIdSource, RunIdSource {
  int calls = 0;
  Never _allocate(String kind) {
    calls++;
    throw StateError('Displaying retained work must not allocate $kind IDs.');
  }

  @override
  ProjectId nextProjectId() => _allocate('Project');
  @override
  TaskId nextTaskId() => _allocate('Task');
  @override
  EnvironmentId nextEnvironmentId() => _allocate('Environment');
  @override
  SessionId nextSessionId() => _allocate('Session');
  @override
  RunId nextRunId() => _allocate('Run');
}

final class _DirectoryPicker extends FileSelectorPlatform {
  _DirectoryPicker(this.path);
  final String path;
  int calls = 0;
  @override
  Future<String?> getDirectoryPathWithOptions(FileDialogOptions options) async {
    calls++;
    return path;
  }
}

final class _RunIds implements RunIdSource {
  final values = <RunId>[];
  @override
  RunId nextRunId() {
    final id = RunId('f3g-run-${values.length + 1}');
    values.add(id);
    return id;
  }
}

// Terminal cursors do not settle. Advance gesture/route animation frames only;
// real process progress is always established by a bounded predicate or marker.
Future<void> _terminalUntil(
  WidgetTester tester,
  FutureOr<bool> Function() ready,
  String description,
) async {
  final clock = Stopwatch()..start();
  while (!await ready()) {
    if (clock.elapsed >= const Duration(seconds: 15)) {
      fail('Timed out: $description');
    }
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
  }
  await tester.pump();
}

Future<void> _terminalTap(WidgetTester tester, Finder target) async {
  await _terminalUntil(tester, () => target.evaluate().isNotEmpty, '$target');
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _expectActiveWorkExitConfirmation(WidgetTester tester) async {
  await _terminalUntil(
    tester,
    () => find.text('Exit with active work?').evaluate().isNotEmpty,
    'host confirmation for retained active or uncertain work',
  );
  expect(find.byType(AlertDialog), findsOneWidget);
  expect(find.text('Keep Working'), findsOneWidget);
  expect(find.text('Exit ADELE'), findsOneWidget);
}

Future<void> _expectIncompleteExitConfirmation(WidgetTester tester) async {
  await _terminalUntil(
    tester,
    () => find.text('Exit Anyway').evaluate().isNotEmpty,
    'recoverable non-human preflight wait',
  );
  expect(find.byType(AlertDialog), findsOneWidget);
  expect(
    find.text('The exit check is taking longer than expected'),
    findsOneWidget,
  );
  expect(
    find.textContaining('Unsaved changes or pending operations'),
    findsOneWidget,
  );
  expect(
    find.textContaining('No interrupted Run will automatically resume'),
    findsOneWidget,
  );
  expect(find.text('Keep Working'), findsOneWidget);
}

Future<AppExitResponse> _requestExitWithStalledCheck(WidgetTester tester) =>
    runZoned(
      tester.binding.handleRequestAppExit,
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          // Hold only the fixture's interpreted wait forever, without a live
          // timer. Native preflight and accepted-exit deadlines run normally.
          if (duration == const Duration(days: 1)) {
            return parent.createTimer(zone, Duration.zero, () {})..cancel();
          }
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );

Future<GlobalSettingsService> _globalSettings(WidgetTester tester) async {
  await _terminalTap(tester, find.byKey(const ValueKey('settings-button')));
  final settings = await tester
      .widget<GlobalSettingsDialog>(find.byType(GlobalSettingsDialog))
      .service();
  await _terminalTap(tester, find.byTooltip('Close Settings'));
  return settings;
}

Future<void> _settingsSection(WidgetTester tester, String label) async {
  await _terminalTap(tester, find.byKey(const ValueKey('settings-section')));
  await _terminalTap(tester, find.text(label).last);
}

Future<File> _seedProviderRecord(_ProductFixture fixture) async {
  // Seed before Providers first loads so the native worker owns the edit baseline.
  final file = File(
    '${fixture.configurationRoots.configurationRoot}/providers/saved-openai.toml',
  );
  await file.parent.create(recursive: true);
  await file.writeAsString(
    'recordVersion = 2\n'
    'recordId = "saved-openai"\n'
    'recordType = "$_openAiPluginId.api-key"\n'
    '\n[values]\n'
    'display-name = "Saved OpenAI"\n',
  );
  return file;
}

Future<void> _providerRecordEditDraft(WidgetTester tester) async {
  await _terminalTap(tester, find.text('Saved OpenAI'));
  await _terminalTap(
    tester,
    find.byKey(const ValueKey('record-edit-providers-saved-openai')),
  );
  final name = find.byKey(
    const ValueKey('record-input-providers-saved-openai-display-name'),
  );
  expect(tester.widget<TextField>(name).controller!.text, 'Saved OpenAI');
  await tester.enterText(name, 'Saved OpenAI draft');
  await tester.pump();
}

Future<void> _providerRecordDraft(WidgetTester tester, String name) async {
  await _settingsSection(tester, 'Providers');
  final add = find.byKey(const ValueKey('records-add-providers'));
  await _terminalUntil(
    tester,
    () =>
        add.evaluate().isNotEmpty &&
        tester.widget<FilledButton>(add).onPressed != null,
    'record collection is ready for creation',
  );
  await _terminalTap(tester, add);
  final input = find.byKey(
    const ValueKey('record-input-providers-display-name'),
  );
  expect(tester.widget<TextField>(input).controller!.text, isEmpty);
  await tester.ensureVisible(input);
  await tester.enterText(input, name);
  await tester.pump();
}

Future<void> _newTerminal(WidgetTester tester) async {
  await _terminalTap(tester, find.byTooltip('New console'));
  await _terminalTap(tester, find.text('New Terminal'));
}

Finder _terminalTab(String title) => find.widgetWithText(TextButton, title);

Terminal _terminalEngine(WidgetTester tester) =>
    tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .terminal
        as Terminal;

Future<void> _terminalCommand(WidgetTester tester, String command) =>
    _terminalCommandIn(tester, find.byType(WorkbenchConsole), command);

Future<void> _terminalCommandIn(
  WidgetTester tester,
  Finder parent,
  String command,
) async {
  final view = _projectionView(parent);
  await _terminalTap(tester, view);
  final context = tester.element(
    find.descendant(of: view, matching: find.byType(Scrollable)).last,
  );
  expect(Focus.of(context).hasFocus, isTrue);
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
          channel.codec.encodeSuccessEnvelope({'text': '$command\n'}),
        );
      }
    }
    if (previous != null) return previous(name, handler, message);
    return handler != null
        ? handler(message)
        : messenger.delegate.send(name, message);
  };
  try {
    await (Actions.invoke(
          context,
          const PasteTextIntent(SelectionChangedCause.keyboard),
        )
        as Future<Object?>);
    expect(reads, 1);
  } finally {
    messenger.allMessagesHandler = previous;
  }
}

String _terminalBuffer(Terminal engine) {
  final text = StringBuffer();
  for (var i = 0; i < engine.buffer.height; i++) {
    final line = engine.buffer.lines[i];
    if (i > 0 && !line.isWrapped) text.writeln();
    text.write(line.getText().trimRight());
  }
  return text.toString();
}

Future<void> _terminalText(
  WidgetTester tester,
  Terminal engine,
  String marker,
) async {
  try {
    await _terminalUntil(
      tester,
      () => _terminalBuffer(engine).split('\n').contains(marker),
      'shell output $marker',
    );
  } on TestFailure {
    fail('Missing $marker in emulator screen:\n${_terminalBuffer(engine)}');
  }
}

int _terminalPid(Terminal engine, String prefix) => int.parse(
  RegExp(
    '^${prefix}_PID=(\\d+)\$',
    multiLine: true,
  ).firstMatch(_terminalBuffer(engine))![1]!,
);

Future<int> _terminalParentPid(int pid) async {
  final stat = await File('/proc/$pid/stat').readAsString();
  return int.parse(stat.substring(stat.lastIndexOf(')') + 2).split(' ')[1]);
}

Future<void> _terminalReaped(WidgetTester tester, List<int> pids) =>
    _terminalUntil(tester, () async {
      for (final pid in pids) {
        if (await Directory('/proc/$pid').exists()) return false;
      }
      return true;
    }, 'shell/helper reaped: $pids');

String _shellQuote(String value) => "'${value.replaceAll("'", "'\"'\"'")}'";

void _expectRequiredActivityPresentations(ExtensionRegistry extensions) {
  final tools = extensions.discover(toolActivityInspectionContributions);
  // Check every semantic ID, not only the required stock subset: unrelated
  // distinct tools are welcome, but ambiguous presentations are not.
  final toolResolver = ToolActivityInspectionResolver(extensions);
  for (final binding in tools) {
    toolResolver.resolve(binding.value.toolId);
  }
  for (final required in _requiredToolInspections.entries) {
    expect(toolResolver.resolve(ToolId(required.key)).id.value, required.value);
  }
  final modelResolver = ModelNativeActivityPresentationResolver(extensions);
  for (final binding in extensions.discover(
    modelNativeActivityPresentationContributions,
  )) {
    modelResolver.resolve(binding.value.presentationKind);
  }
  expect(
    modelResolver.resolve(_reasoningPresentationKind).id.value,
    _reasoningInspectionId,
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  FutureOr<bool> Function() ready, {
  String Function()? describeFailure,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!await ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
  }
  expect(
    await ready(),
    isTrue,
    reason:
        'Timed out waiting for installed product state.'
        '${describeFailure == null ? '' : '\n${describeFailure()}'}',
  );
  await _composerFrames(tester);
}

Future<void> _tap(WidgetTester tester, String label) async {
  final button = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate(
      (widget) => widget is ButtonStyleButton || widget is ListTile,
    ),
  );
  await _pumpUntil(tester, () => button.evaluate().isNotEmpty);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await _composerFrames(tester);
}

Session _session(WidgetTester tester) =>
    tester.widget<MainContentHost>(find.byType(MainContentHost)).session;

Finder _sourcePane(String path) => find.ancestor(
  of: find.text(path),
  matching: find.byWidgetPredicate(
    (widget) => widget is $StatefulWidget$bridge,
  ),
);

CodeForge _sourceNative(WidgetTester tester, String path) =>
    tester.widget<CodeForge>(
      find.descendant(of: _sourcePane(path), matching: find.byType(CodeForge)),
    );

NativeCodeEditor _sourceOwner(WidgetTester tester, String path) {
  NativeCodeEditor? owner;
  tester
      .element(
        find.descendant(
          of: _sourcePane(path),
          matching: find.byType(CodeForge),
        ),
      )
      .visitAncestorElements((element) {
        if (element.widget.key case ObjectKey(
          value: final NativeCodeEditor editor,
        )) {
          owner = editor;
          return false;
        }
        return true;
      });
  expect(
    owner,
    isNotNull,
    reason: 'Source pane must use the native editor owner.',
  );
  return owner!;
}

Future<void> _sourceAction(WidgetTester tester, String path, String label) =>
    _terminalTap(
      tester,
      find.descendant(
        of: _sourcePane(path),
        matching: find.widgetWithText(TextButton, label),
      ),
    );

Future<void> _sourceKey(
  WidgetTester tester,
  NativeCodeEditor owner,
  LogicalKeyboardKey key, {
  bool control = false,
}) async {
  expect(owner.requestFocus(), isTrue);
  await tester.pump();
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

Future<void> _openSourceInput(
  WidgetTester tester,
  String path, {
  bool fromPalette = false,
}) async {
  if (fromPalette) {
    final editorCount = find.byType(CodeForge).evaluate().length;
    await _terminalTap(
      tester,
      find.byKey(const ValueKey('command-palette-button')),
    );
    expect(find.byType(CommandPalette), findsOneWidget);
    final action = find.widgetWithText(ListTile, 'Open Source...');
    expect(tester.widget<ListTile>(action).enabled, isTrue);
    expect(find.text('$_sourceEditorPluginId.open-source'), findsOneWidget);
    await _terminalTap(tester, action);
    await _terminalUntil(
      tester,
      () => find.text('Open Source File').evaluate().isNotEmpty,
      'palette opens the existing Source input',
    );
    expect(find.byType(CommandPalette), findsNothing);
    expect(find.byType(CodeForge).evaluate(), hasLength(editorCount));
  } else {
    await _terminalTap(
      tester,
      find.widgetWithText(TextButton, 'Open Source...'),
    );
  }
  final dialog = find.byType(Dialog);
  await tester.enterText(
    find.descendant(of: dialog, matching: find.byType(TextField)),
    path,
  );
  await _terminalTap(
    tester,
    find.descendant(
      of: dialog,
      matching: find.widgetWithText(TextButton, 'Open'),
    ),
  );
  await _terminalUntil(
    tester,
    () => find.text('Source Document opened.').evaluate().isNotEmpty,
    'prepared Open Source action completion',
  );
  await _terminalTap(tester, find.byTooltip('Close input'));
  await _terminalUntil(
    tester,
    () => find
        .descendant(of: _sourcePane(path), matching: find.byType(CodeForge))
        .evaluate()
        .isNotEmpty,
    'native Source editor for $path',
  );
}

Finder _composer() => find.descendant(
  of: _chatView(),
  matching: find.byType(NativeRichDocumentEditorView),
);

NativeRichDocumentEditor _composerOwner(WidgetTester tester) =>
    tester.widget<NativeRichDocumentEditorView>(_composer()).editor;

rich.AppFlowyEditor _composerNative(WidgetTester tester) =>
    tester.widget<rich.AppFlowyEditor>(
      find.descendant(
        of: _composer(),
        matching: find.byType(rich.AppFlowyEditor),
      ),
    );

rich.EditorState _composerState(WidgetTester tester) =>
    _composerNative(tester).editorState;

String _composerMarkdown(WidgetTester tester) =>
    _composerOwner(tester).snapshot()['markdown']! as String;

String _plainMarkdown(String text) {
  final document = rich.Document(
    root: rich.pageNode(children: [rich.paragraphNode(text: text)]),
  );
  try {
    return RichDocumentMarkdown.encode(document);
  } finally {
    document.dispose();
  }
}

Future<void> _composerFrames(WidgetTester tester) async {
  // Native caret/selection animations need bounded frames, not pumpAndSettle.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> _enterComposer(WidgetTester tester, String text) async {
  await _pumpUntil(
    tester,
    () => _composer().evaluate().isNotEmpty && _composerState(tester).editable,
  );
  await tester.ensureVisible(_composer());
  final native = _composerNative(tester);
  final state = native.editorState;
  expect(state.document.root.children, hasLength(1));
  native.focusNode!.requestFocus();
  state.selection = rich.Selection.single(
    path: [0],
    startOffset: 0,
    endOffset: state.document.root.children.single.delta!.length,
  );
  await _composerFrames(tester);
  await _composerInput(tester, text);
  expect(state.document.root.children.single.delta!.toPlainText(), text);
  expect(_composerMarkdown(tester), _plainMarkdown(text));
}

Future<void> _composerInput(WidgetTester tester, String text) async {
  expect(tester.testTextInput.hasAnyClients, isTrue);
  final previous = TextEditingValue.fromJSON(
    tester.testTextInput.editingState!,
  );
  final range = previous.selection;
  final value = TextEditingValue(
    text: previous.text.replaceRange(range.start, range.end, text),
    selection: TextSelection.collapsed(offset: range.start + text.length),
  );
  // AppFlowy need not echo the platform's update back to the mock input client.
  tester.testTextInput.editingState = value.toJSON();
  tester.testTextInput.updateEditingValue(value);
  await _composerFrames(tester);
}

Finder _chatView() => find.ancestor(
  of: find.descendant(
    of: find.byType(MainContentHost),
    matching: find.text('Ask ADELE...'),
  ),
  matching: find.byWidgetPredicate(
    (widget) => widget is $StatefulWidget$bridge,
  ),
);

Finder _sessionRow(SessionId id) => find.ancestor(
  of: find.textContaining(id.value),
  matching: find.byType(ListTile),
);

Future<void> _openSession(WidgetTester tester, SessionId id) async {
  final row = _sessionRow(id);
  await tester.ensureVisible(row);
  await tester.tap(row);
  await _composerFrames(tester);
}

Future<void> _breadcrumb(WidgetTester tester, String key) async {
  final breadcrumb = find.byKey(ValueKey(key));
  await tester.ensureVisible(breadcrumb);
  await tester.tap(breadcrumb);
  await tester.pump();
}

Future<void> _send(WidgetTester tester, String prompt) async {
  await _enterComposer(tester, prompt);
  await _tap(tester, 'Send');
}

void _rethrowEndpointFailure(List<(Object, StackTrace)> failures) {
  if (failures.isNotEmpty) {
    final (error, stack) = failures.first;
    Error.throwWithStackTrace(error, stack);
  }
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

Map<String, Object?> _userInput(String text) => {
  'type': 'message',
  'role': 'user',
  'content': [
    {'type': 'input_text', 'text': _plainMarkdown(text)},
  ],
};
Map<String, Object?> _message(String id, String text) => {
  'type': 'message',
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
  ],
};
Map<String, Object?> _call(
  String callId,
  String name,
  Map<String, Object?> arguments,
) => {
  'type': 'function_call',
  'id': 'fc_$callId',
  'call_id': callId,
  'name': name,
  'arguments': jsonEncode(arguments),
  'status': 'completed',
};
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
void _output(HttpResponse response, Map<String, Object?> item) =>
    _sse(response, {'type': 'response.output_item.done', 'item': item});
void _sse(HttpResponse response, Map<String, Object?> event) =>
    response.write('data: ${jsonEncode(event)}\n\n');
String _toolOutput(Map<String, Object?> body, String callId) =>
    (body['input']! as List<Object?>).cast<Map<String, Object?>>().singleWhere(
          (item) =>
              item['type'] == 'function_call_output' &&
              item['call_id'] == callId,
        )['output']!
        as String;
String _revision(String output) =>
    jsonDecode(
          output
              .split('\n')
              .singleWhere((line) => line.startsWith('Revision: '))
              .substring('Revision: '.length),
        )
        as String;
String _idToken(String accountId) {
  String encode(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${encode({'alg': 'none'})}.${encode({
    'https://api.openai.com/auth': {'chatgpt_account_id': accountId},
  })}.';
}

Future<Map<String, Object?>> _sourceSnapshot(
  Directory repository, {
  required Directory taskWorktree,
}) async {
  repository = Directory(await repository.resolveSymbolicLinks());
  final taskPath = await taskWorktree.resolveSymbolicLinks();
  final files = <String, Object?>{};
  Future<void> visit(Directory directory) async {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity.path == '${repository.path}/.git') continue;
      if (entity.path == taskPath) continue;
      // Session and Chat persistence may change only the Project database here.
      final relativePath = entity.path.substring(repository.path.length + 1);
      if (const {
        '.adele/data.db',
        '.adele/data.db-wal',
        '.adele/data.db-shm',
        '.adele/data.db-journal',
      }.contains(relativePath)) {
        continue;
      }
      if (entity is Directory) {
        await visit(entity);
      } else if (entity is File) {
        files[entity.path.substring(repository.path.length + 1)] = await entity
            .readAsBytes();
      } else {
        throw StateError('Unexpected fixture entity ${entity.path}.');
      }
    }
  }

  await visit(repository);
  return {
    'files': files,
    'head': await _git(repository, ['rev-parse', 'HEAD']),
    'status': await _git(repository, ['status', '--porcelain=v1', '-z']),
    'diff': await _git(repository, ['diff', '--binary', 'HEAD']),
    'staged': await _git(repository, ['diff', '--cached', '--binary']),
  };
}

Future<String> _git(Directory directory, List<String> arguments) async {
  final result = await Process.run('git', [
    '-c',
    'user.name=ADELE Test',
    '-c',
    'user.email=adele-test@example.invalid',
    '-c',
    'commit.gpgsign=false',
    ...arguments,
  ], workingDirectory: directory.path);
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString();
}

String _dartExecutable() {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final executable = File.fromUri(
      Directory(flutterRoot).uri.resolve(
        'bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
      ),
    );
    if (executable.existsSync()) return executable.path;
  }
  final executable = File(Platform.resolvedExecutable);
  if (executable.parent.path.endsWith(
    '${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin',
  )) {
    return executable.path;
  }
  throw StateError('Unable to locate the Dart SDK executable for AOT tests.');
}
