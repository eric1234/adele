import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, IsolateNameServer;

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/editor/native_code_editor.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:code_forge/code_forge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';
import '../../test/support/review_workspace_fixture.dart';

const _foldingSetting = '$sourceEditorPluginId.enable-folding';
const _reviewTitle = 'Leave the review workspace?';
const _reviewMessage =
    'Your review session is still open. Leave it now?\n'
    'Context: 0; arguments: 0; active: true; pane: .';

void registerSourceWorkbenchCases(
  PreparedNormalProduct prepared,
  ReviewWorkspaceFixture reviewFixture,
) {
  testWidgets(
    'normal Source Editor retains Environment documents without Chat, a model or a Run',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1800, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      await Directory('${root.path}/$chatPluginId').delete(recursive: true);
      final runtime = fixture.runtime;
      try {
        await fixture.launch(tester, prepared, root: root);
        expect(runtime.plugins.catalog!.issues, isEmpty);
        final sourceInstallation = runtime.plugins.catalog!.installations
            .singleWhere(
              (entry) => entry.metadata.id.value == sourceEditorPluginId,
            );
        expect(sourceInstallation.backendArtifactUri, isNull);
        expect(
          sourceInstallation.frontend!.artifactUri,
          File('${root.path}/$sourceEditorPluginId/frontend.evc').uri,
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
          [ExtensionId('$sourceEditorPluginId.main-content')],
        );
        final sourceCommand = CommandResolver(
          runtime.extensions,
        ).resolve(CommandId('$sourceEditorPluginId.open-source'));
        expect(sourceCommand.label, 'Open Source...');

        Future<void> expectHiddenOpenSource() async {
          expect(sourceCommand.availability, CommandAvailability.hidden);
          await terminalTap(
            tester,
            find.byKey(const ValueKey('command-palette-button')),
          );
          expect(find.byType(CommandPalette), findsOneWidget);
          expect(find.widgetWithText(ListTile, 'Open Source...'), findsNothing);
          expect(find.text(sourceCommand.id.value), findsNothing);
          await terminalTap(tester, find.byTooltip('Close Command Palette'));
          expect(find.byType(CommandPalette), findsNothing);
        }

        expect(fixture.shell(tester).project, isNull);
        await expectHiddenOpenSource();
        final settingsFile = File(
          '${fixture.configurationRoots.configurationRoot}/settings.toml',
        );
        var savedFolding = false;
        Future<void> openSettings() async {
          await terminalTap(
            tester,
            find.byKey(const ValueKey('settings-button')),
          );
          await terminalUntil(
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
        await terminalTap(tester, find.byTooltip('Close Settings'));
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
        await breadcrumb(tester, 'project-breadcrumb');
        await terminalTap(tester, find.text(taskA.title));
        await terminalTap(tester, sessionRow(sessionA.id));
        await terminalUntil(
          tester,
          () => sourceCommand.availability == CommandAvailability.enabled,
          'stock Source Command in the canonical Session',
        );
        expect(runtime.store.session(sessionA.id), same(sessionA));
        await _openSourceInput(tester, sourcePath, fromPalette: true);
        final ownerA = _sourceOwner(tester, sourcePath);
        final nativeA = _sourceNative(tester, sourcePath);
        expect(ownerA.snapshot()['text'], taskText);
        expect(composer(), findsNothing);
        expect(find.byType(RunExecutionStatus), findsNothing);

        final display = DisplaySourceFileResolver(runtime.extensions);
        Future<Map<String, Object?>> show(String path) => display.display(
          path,
          select: ExtensionId('$sourceEditorPluginId.main-content'),
        );
        final second = await show(secondPath);
        expect(second['ok'], isTrue, reason: '$second');
        await terminalUntil(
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
          expect(_sourceOwner(tester, sourcePath), same(ownerA));
          expect(_sourceOwner(tester, secondPath), same(ownerSecond));
          expect(ownerA.isDisposed, isFalse);
          expect(ownerSecond.isDisposed, isFalse);
          expect(ownerA.snapshot()['text'], taskText.substring(1));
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
          expect(composer(), findsNothing);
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
          for (final path in [sourcePath, secondPath])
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
          expect(currentSession(tester), same(sessionA));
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
          await terminalTap(
            tester,
            find.byKey(const ValueKey('setting-input-$_foldingSetting')),
          );
          await terminalTap(
            tester,
            find.byKey(const ValueKey('setting-save-$_foldingSetting')),
          );
          await terminalUntil(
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
        await selectSettingsSection(tester, 'Preferences');
        retainedAcrossSettings();
        await selectSettingsSection(tester, 'Providers');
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
        await terminalTap(tester, find.byTooltip('Close Settings'));
        expect(find.byType(GlobalSettingsDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(await savedRecord.readAsBytes(), savedRecordBytes);
        retainedAcrossSettings();
        final repeated = await show(sourcePath);
        expect(repeated['ok'], isTrue, reason: '$repeated');
        await tester.pump();
        retainedA();
        await breadcrumb(tester, 'task-breadcrumb');
        await terminalUntil(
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
        expect(ownerA.snapshot()['text'], taskText.substring(1));
        expect(ownerSecond.snapshot()['text'], secondText.substring(1));
        expect(fixture.shell(tester).task, same(taskA));
        expect(runtime.store.session(sessionA.id), same(sessionA));
        await terminalTap(tester, find.byTooltip('Close Settings'));
        expect(find.byType(GlobalSettingsDialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        await terminalTap(tester, sessionRow(siblingA.id));
        await terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 2,
          'same Environment documents in sibling Session',
        );
        expect(currentSession(tester), same(siblingA));
        retainedA();
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.keyZ,
          control: true,
        );
        expect(ownerA.snapshot()['text'], taskText);
        expect(ownerSecond.snapshot()['text'], secondText.substring(1));
        await _sourceKey(
          tester,
          ownerA,
          LogicalKeyboardKey.keyY,
          control: true,
        );
        retainedA();

        await breadcrumb(tester, 'project-breadcrumb');
        await terminalUntil(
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
        await File('${worktreeB.path}/$sourcePath').writeAsString(textB);
        final sessionB = runtime.lifecycle.createSession(
          taskId: taskB.id,
          strategyId: strategyId,
        );
        await breadcrumb(tester, 'project-breadcrumb');
        await terminalTap(tester, find.text(taskB.title));
        await terminalTap(tester, sessionRow(sessionB.id));
        await terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isNotEmpty,
          'Environment B workspace',
        );
        expect(find.byType(CodeForge), findsNothing);
        final openedB = await show(sourcePath);
        expect(openedB['ok'], isTrue, reason: '$openedB');
        expect(openedB['id'], isNot(repeated['id']));
        await terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'independent same-path Environment B document',
        );
        final ownerB = _sourceOwner(tester, sourcePath);
        expect(ownerB, isNot(same(ownerA)));
        expect(ownerB.snapshot()['text'], textB);
        expect(_sourceNative(tester, sourcePath).enableFolding, isFalse);
        await _sourceKey(
          tester,
          ownerB,
          LogicalKeyboardKey.home,
          control: true,
        );
        await _sourceKey(tester, ownerB, LogicalKeyboardKey.delete);
        expect(ownerB.snapshot()['text'], textB.substring(1));
        expect(ownerA.snapshot()['text'], taskText.substring(1));

        await breadcrumb(tester, 'project-breadcrumb');
        await terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Browser before returning to A',
        );
        await terminalTap(tester, find.text(taskA.title));
        await terminalTap(tester, sessionRow(sessionA.id));
        await terminalUntil(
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
        await _sourceAction(tester, sourcePath, 'Save');
        await terminalUntil(
          tester,
          () async =>
              await File('${worktreeA.path}/$sourcePath').readAsString() ==
              taskText.substring(1),
          'Save updates original Environment A worktree',
        );
        expect(
          await File('${fixture.source.path}/$sourcePath').readAsString(),
          taskText,
        );
        expect(
          await File('${worktreeB.path}/$sourcePath').readAsString(),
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
        await File('${worktreeA.path}/$sourcePath').writeAsString(external);
        await _sourceAction(tester, sourcePath, 'Save');
        await terminalUntil(
          tester,
          () => find.text('Save conflict').evaluate().isNotEmpty,
          'stale revision conflict',
        );
        expect(find.textContaining('revision_conflict:'), findsOneWidget);
        expect(ownerA.snapshot()['text'], taskText.substring(2));
        expect(
          await File('${worktreeA.path}/$sourcePath').readAsString(),
          external,
        );
        expect(
          await File('${worktreeB.path}/$sourcePath').readAsString(),
          textB,
        );
        expect(await git(fixture.source, ['diff', '--binary', 'HEAD']), '');

        await _sourceAction(tester, sourcePath, 'Close');
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes to $sourcePath and close this Source Document? '
          'Reopen the path to read the current file.',
        );
        await terminalTap(tester, find.widgetWithText(TextButton, 'Cancel'));
        expect(_sourceOwner(tester, sourcePath), same(ownerA));
        expect(ownerA.isDisposed, isFalse);
        expect(ownerA.snapshot()['text'], taskText.substring(2));
        await _sourceAction(tester, sourcePath, 'Close');
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes to $sourcePath and close this Source Document? '
          'Reopen the path to read the current file.',
        );
        await terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await terminalUntil(
          tester,
          () => ownerA.isDisposed,
          'Discard releases only the closed Source owner',
        );
        expect(ownerSecond.isDisposed, isFalse);
        expect(ownerB.isDisposed, isFalse);
        expect(
          await File('${worktreeA.path}/$sourcePath').readAsString(),
          external,
        );
        await _sourceAction(tester, secondPath, 'Close');
        await terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().isEmpty,
          'all Environment A panes closed',
        );
        expect(ownerSecond.isDisposed, isTrue);
        expect(
          find.widgetWithText(TextButton, 'Open Source...'),
          findsOneWidget,
        );
        await _openSourceInput(tester, sourcePath);
        final reopened = _sourceOwner(tester, sourcePath);
        expect(reopened, isNot(same(ownerA)));
        expect(reopened.snapshot()['text'], external);
        expect(_sourceNative(tester, sourcePath).enableFolding, isFalse);
        await _sourceAction(tester, sourcePath, 'Close');
        await terminalUntil(
          tester,
          () => reopened.isDisposed,
          'clean close after explicit reopen',
        );
        expect(find.byType(AlertDialog), findsNothing);

        await breadcrumb(tester, 'project-breadcrumb');
        await terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'Browser before closing B',
        );
        await terminalTap(tester, find.text(taskB.title));
        await terminalTap(tester, sessionRow(sessionB.id));
        await terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'retained B document',
        );
        expect(_sourceOwner(tester, sourcePath), same(ownerB));
        expect(ownerB.snapshot()['text'], textB.substring(1));
        await _sourceAction(tester, sourcePath, 'Close');
        await terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await terminalUntil(
          tester,
          () => ownerB.isDisposed,
          'B discarded independently',
        );
        // No document or pane runtime remains in either Environment. The
        // contribution action must still be able to create a fresh document.
        expect(find.byType(CodeForge), findsNothing);
        await _openSourceInput(tester, sourcePath);
        final freshB = _sourceOwner(tester, sourcePath);
        expect(freshB, isNot(same(ownerB)));
        expect(freshB.snapshot()['text'], textB);
        await _sourceAction(tester, sourcePath, 'Close');
        await terminalUntil(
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
      final fixture = await NormalProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      await reviewFixture.install(root);
      final release = Completer<void>();
      final outbound = <Map<String, Object?>>[];
      final errors = <(Object, StackTrace)>[];
      const prompt =
          'Keep this Run alive while a hidden Source Document cancels exit.';
      const answer = 'The original Run survived the cancelled exit.';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          final body = await readWorkbenchModelRequest(request);
          outbound.add(body);
          expect(body['input'], [userInput(prompt)]);
          await release.future;
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          writeResponseOutput(
            request.response,
            assistantMessage('source-exit-answer', answer),
          );
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {'id': 'source-exit-run', 'model': workbenchModel},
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
        await fixture.launch(
          tester,
          prepared,
          root: root,
          modelPreference: await fixture.prepareOpenAiModel(root, server),
        );
        await fixture.openTask(tester);
        final task = fixture.shell(tester).task!;
        final environmentA = fixture.shell(tester).environment!;
        final worktreeA = Directory(
          gitWorktreeFixturePath(fixture.shell(tester).project!, environmentA),
        );
        await tap(tester, 'New Chat Session');
        await sendChat(tester, prompt);
        await terminalUntil(
          tester,
          () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
          'gated local Run before Source editing',
        );
        final session = currentSession(tester);
        final review = runtime.plugins.catalog!.installations.singleWhere(
          (entry) => entry.metadata.id.value == reviewWorkspacePluginId,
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
                  backend.installation.metadata.id.value == chatPluginId,
            )
            .connection!;
        final chat = chatClient(connection);
        final opened = await DisplaySourceFileResolver(runtime.extensions)
            .display(
              sourcePath,
              select: ExtensionId('$sourceEditorPluginId.main-content'),
            );
        expect(opened['ok'], isTrue, reason: '$opened');
        await terminalUntil(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
          'Source beside running Chat',
        );
        final owner = _sourceOwner(tester, sourcePath);
        final native = _sourceNative(tester, sourcePath);
        await _sourceKey(tester, owner, LogicalKeyboardKey.home, control: true);
        await _sourceKey(tester, owner, LogicalKeyboardKey.delete);
        expect(owner.snapshot()['text'], taskText.substring(1));
        await breadcrumb(tester, 'task-breadcrumb');
        await terminalUntil(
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
          await terminalTap(
            tester,
            find.byKey(const ValueKey('settings-button')),
          );
          await terminalUntil(
            tester,
            () => folding.evaluate().isNotEmpty,
            'Settings loads the real Source folding declaration',
          );
          expect(tester.widget<Switch>(folding).value, isFalse);
        }

        await openSettings();
        await tester.enterText(search, 'folding');
        await terminalTap(tester, folding);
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
        // This case also has the configured API-key provider for its active Run.
        final providerFiles = await savedRecord.parent
            .list()
            .map((entry) => entry.path)
            .toList();
        expect(providerFiles, hasLength(2));
        await _providerRecordDraft(tester, 'Work OpenAI draft');
        await _providerRecordEditDraft(tester);
        // Select the visible drafts before opening the exit prompt. Other
        // provider types have their own offstage display-name editors.
        Finder retainedInput(String key) {
          final controller = tester
              .widget<TextField>(find.byKey(ValueKey(key)))
              .controller!;
          return find.byWidgetPredicate(
            (widget) =>
                widget is EditableText &&
                identical(widget.controller, controller),
            skipOffstage: false,
          );
        }

        final recordDrafts = [
          for (final input in [
            retainedInput('record-input-providers-display-name'),
            retainedInput('record-input-providers-saved-openai-display-name'),
          ])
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
            unorderedEquals(providerFiles),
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
        await terminalUntil(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
          'exit inspects hidden unsaved Source',
        );
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes in 1 Source Document(s) and exit?\n$sourcePath (${environmentA.id.value})',
        );
        expect(find.text('Exit with active work?'), findsNothing);
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isFalse);
        expect(connection.isClosed, isFalse);
        expect(runtime.store.runRecord(runId), isNull);
        await terminalTap(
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
        expect(owner.snapshot()['text'], taskText.substring(1));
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
        await terminalUntil(
          tester,
          () => find.byType(AlertDialog).evaluate().isNotEmpty,
          'Source advice before Review exit participation',
        );
        await _expectSourceConfirmation(
          tester,
          'Discard unsaved changes in 1 Source Document(s) and exit?\n$sourcePath (${environmentA.id.value})',
        );
        await terminalTap(tester, find.widgetWithText(TextButton, 'Discard'));
        await terminalUntil(
          tester,
          () => find.text(_reviewTitle).evaluate().isNotEmpty,
          'Review-owned confirmation after accepted Source advice',
        );
        _expectReviewConfirmation();
        expect(find.text('Exit with active work?'), findsNothing);
        expectRetainedSettings();
        expect(settingsRoute.isCurrent, isFalse);
        await terminalTap(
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
        expect(owner.snapshot()['text'], taskText.substring(1));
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
        await selectSettingsSection(tester, 'Preferences');
        await tester.enterText(search, 'Source');
        await terminalTap(tester, folding);
        expect(tester.widget<Switch>(folding).value, isFalse);
        await tester.enterText(search, 'folding');
        await terminalTap(tester, folding);
        await selectSettingsSection(tester, 'Providers');
        expectRetainedSettings();
        await expectUnchangedSettings();
        await terminalTap(tester, find.byTooltip('Close Settings'));
        expect(settingsElement.mounted, isFalse);

        await terminalTap(tester, sessionRow(session.id));
        await terminalUntil(
          tester,
          () =>
              find.byType(CodeForge).evaluate().length == 1 &&
              composer().evaluate().isNotEmpty,
          'usable app returns to original owners after cancelled exit',
        );
        expect(currentSession(tester), same(session));
        expect(_sourceOwner(tester, sourcePath), same(owner));
        expect(
          _sourceNative(tester, sourcePath).controller,
          same(native.controller),
        );
        expect(
          _sourceNative(tester, sourcePath).undoController,
          same(native.undoController),
        );
        expect(fixture.status(tester).isAdvancing, isTrue);
        await _reviewProbe(tester, session, environmentA.id);
        await _sourceKey(tester, owner, LogicalKeyboardKey.keyZ, control: true);
        expect(owner.snapshot()['text'], taskText);
        await _sourceKey(tester, owner, LogicalKeyboardKey.keyY, control: true);
        expect(owner.snapshot()['text'], taskText.substring(1));
        release.complete();
        await terminalUntil(
          tester,
          () =>
              chatMessageText(answer).evaluate().isNotEmpty &&
              !fixture.status(tester).isAdvancing,
          'same accepted Run completes after cancelled exit',
        );
        rethrowEndpointFailure(errors);
        expect(
          runtime.store.runRecord(runId)!.state,
          RunTerminalState.completed,
        );
        expect(fixture.runIds.values, [runId]);
        expect(outbound, hasLength(1));
        const draft = 'Chat remains editable after cancelling exit.';
        await enterComposer(tester, draft);
        await terminalUntil(
          tester,
          () async =>
              (await chat.snapshot(session.id.value)).draftRequest == draft,
          'Chat draft service remains usable',
        );
        await _sourceAction(tester, sourcePath, 'Save');
        await terminalUntil(
          tester,
          () async =>
              await File('${worktreeA.path}/$sourcePath').readAsString() ==
              taskText.substring(1),
          'Source Save remains usable after cancelling exit',
        );
        expect(
          await File('${fixture.source.path}/$sourcePath').readAsString(),
          taskText,
        );
        await _sourceAction(tester, sourcePath, 'Close');
        await terminalUntil(
          tester,
          () => owner.isDisposed,
          'saved Source closes without confirmation',
        );
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.takeException(), isNull);
        await openSettings();
        await tester.enterText(search, 'folding');
        await terminalTap(tester, folding);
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
        await terminalUntil(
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
        await terminalTap(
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
        await Directory('${root.path}/$gitPluginId').delete(recursive: true);
        final ids = NoReopenIds();
        final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
        addTearDown(fresh.close);
        try {
          await fixture.launch(
            tester,
            prepared,
            root: root,
            usingRuntime: fresh,
            usingRunIds: ids,
          );
          expect(
            fresh.registry.providersFor(environmentProviderCapability),
            isEmpty,
          );
          await tap(tester, 'Open Local Directory...');
          await pumpUntil(tester, () => fixture.shell(tester).project != null);
          final restored = fresh.store.session(session.id)!;
          expect(
            fresh.store.requireSessionAuthority(restored.id).environmentId,
            environmentA.id,
          );
          await terminalTap(tester, find.text(task.title));
          await terminalTap(tester, sessionRow(restored.id));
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
}

Future<void> _expectSourceConfirmation(
  WidgetTester tester,
  String message,
) async {
  final dialog = find.byType(AlertDialog);
  await terminalUntil(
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
  await terminalUntil(
    tester,
    () => find.text('Review ${environmentId.value}').evaluate().isNotEmpty,
    'Review initializer receives canonical context without retained data',
  );
  await terminalUntil(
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
  await terminalTap(tester, find.widgetWithText(TextButton, 'Probe review'));
  await terminalUntil(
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

Future<File> _seedProviderRecord(NormalProductFixture fixture) async {
  // Seed before Providers first loads so the native worker owns the edit baseline.
  final file = File(
    '${fixture.configurationRoots.configurationRoot}/providers/saved-openai.toml',
  );
  await file.parent.create(recursive: true);
  await file.writeAsString(
    'recordVersion = 2\n'
    'recordId = "saved-openai"\n'
    'recordType = "$openAiPluginId.api-key"\n'
    '\n[values]\n'
    'display-name = "Saved OpenAI"\n',
  );
  return file;
}

Future<void> _providerRecordEditDraft(WidgetTester tester) async {
  await terminalTap(tester, find.text('Saved OpenAI'));
  await terminalTap(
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
  await selectSettingsSection(tester, 'Providers');
  final add = find.byKey(const ValueKey('records-add-providers'));
  await terminalUntil(
    tester,
    () =>
        add.evaluate().isNotEmpty &&
        tester.widget<FilledButton>(add).onPressed != null,
    'record collection is ready for creation',
  );
  await terminalTap(tester, add);
  final input = find.byKey(
    const ValueKey('record-input-providers-display-name'),
  );
  expect(tester.widget<TextField>(input).controller!.text, isEmpty);
  await tester.ensureVisible(input);
  await tester.enterText(input, name);
  await tester.pump();
}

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
    terminalTap(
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
    await terminalTap(
      tester,
      find.byKey(const ValueKey('command-palette-button')),
    );
    expect(find.byType(CommandPalette), findsOneWidget);
    final action = find.widgetWithText(ListTile, 'Open Source...');
    expect(tester.widget<ListTile>(action).enabled, isTrue);
    expect(find.text('$sourceEditorPluginId.open-source'), findsOneWidget);
    await terminalTap(tester, action);
    await terminalUntil(
      tester,
      () => find.text('Open Source File').evaluate().isNotEmpty,
      'palette opens the existing Source input',
    );
    expect(find.byType(CommandPalette), findsNothing);
    expect(find.byType(CodeForge).evaluate(), hasLength(editorCount));
  } else {
    await terminalTap(
      tester,
      find.widgetWithText(TextButton, 'Open Source...'),
    );
  }
  final dialog = find.byType(Dialog);
  await tester.enterText(
    find.descendant(of: dialog, matching: find.byType(TextField)),
    path,
  );
  await terminalTap(
    tester,
    find.descendant(
      of: dialog,
      matching: find.widgetWithText(TextButton, 'Open'),
    ),
  );
  await terminalUntil(
    tester,
    () => find.text('Source Document opened.').evaluate().isNotEmpty,
    'prepared Open Source action completion',
  );
  await terminalTap(tester, find.byTooltip('Close input'));
  await terminalUntil(
    tester,
    () => find
        .descendant(of: _sourcePane(path), matching: find.byType(CodeForge))
        .evaluate()
        .isNotEmpty,
    'native Source editor for $path',
  );
}
