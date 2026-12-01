@Timeout(Duration(minutes: 3))
library;

import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:code_forge/code_forge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';

import '../../test/support/prepared_normal_product.dart';
import '../../test/support/review_workspace_fixture.dart';
import '../../tool/main_content_fixture.dart';
import 'chat_configuration_workbench_cases.dart';
import 'chat_execution_workbench_cases.dart';
import 'command_console_workbench_cases.dart';
import 'main_content_workbench_cases.dart';
import 'shutdown_workbench_cases.dart';
import 'source_workbench_cases.dart';
import 'startup_workbench_cases.dart';

void main() {
  final prepared = PreparedCommandConsoleProduct(Directory.current.parent);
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

  for (final component in ['backend', 'frontend']) {
    for (final corruption in ['missing', 'corrupt']) {
      testWidgets(
        'F3g Chat $component $corruption is independent without native fallback',
        (tester) => tester.runAsync(() async {
          final fixture = await NormalProductFixture.create();
          final root = await prepared.copyInstallations(fixture.directory);
          final damaged = File(
            '${root.path}/$chatPluginId/${component == 'backend' ? 'backend.aot' : 'frontend.evc'}',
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
            (entry) => entry.installation.metadata.id.value != chatPluginId,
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
          expectRequiredActivityPresentations(runtime.extensions);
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
              (entry) => entry.installation.metadata.id.value == chatPluginId,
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
              (entry) => entry.installation.metadata.id.value == chatPluginId,
            );
            expect(backend.state, InstalledBackendState.active);
            expect(
              runtime.extensions.discover(orchestrationStrategyContributions),
              hasLength(1),
            );
            final chat = chatClient(backend.connection!);
            // Creation is a backend strategy operation, not renderer selection.
            await tap(tester, 'New Chat Session');
            await pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isNotEmpty,
            );
            final session = currentSession(tester);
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
            expect(composer(), findsNothing);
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
            await breadcrumb(tester, 'task-breadcrumb');
            await pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isEmpty,
            );
            await openSession(tester, session.id);
            await pumpUntil(
              tester,
              () => find.byType(MainContentHost).evaluate().isNotEmpty,
            );
            expect(currentSession(tester), same(session));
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
        final fixture = await NormalProductFixture.create();
        final resources = MainContentFixtureResources();
        addTearDown(resources.dispose);
        try {
          await fixture.launch(tester, prepared);
          await fixture.openTask(tester);
          await tap(tester, 'New Chat Session');
          await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
          final original = currentSession(tester);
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
              '${root.path}/$sourceEditorPluginId',
            ).delete(recursive: true);
          }
          await File(
            '${root.path}/$chatPluginId/${backendUnavailable ? 'backend.aot' : 'frontend.evc'}',
          ).delete();
          if (hasEditors) {
            await installMainContentFixture(
              installationRoot: root,
              artifact: await prepared.mainContentFixture(),
            );
          }
          final ids = NoReopenIds();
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
          await tap(tester, 'Open Local Directory...');
          await pumpUntil(tester, () => fixture.shell(tester).project != null);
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
          await tap(tester, task.title);
          await pumpUntil(
            tester,
            () => sessionRow(restored.id).evaluate().isNotEmpty,
          );
          expect(
            tester.widget<ListTile>(sessionRow(restored.id)).onTap,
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
          await terminalTap(tester, sessionRow(restored.id));
          await terminalUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isNotEmpty,
            'retained canonical workspace opening',
          );
          expect(currentSession(tester), same(restored));
          expect(fixture.shell(tester).sessionPresented, isTrue);
          expect(fixture.shell(tester).navigationError, isNull);
          expect(fresh.store.sessionsForTask(task.id), [same(restored)]);
          expect(
            fresh.store.requireSessionAuthority(restored.id),
            same(authority),
          );
          if (hasEditors) {
            await terminalUntil(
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
            await pumpUntil(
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
          expect(composer(), findsNothing);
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
    searchPluginId,
    filesystemPluginId,
    commandPluginId,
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
              searchPluginId,
              filesystemPluginId,
              commandPluginId,
            ])
              if (id != pluginId) '$id.model-tools',
            if (pluginId != commandPluginId) '$commandPluginId.output-search',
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

  registerStartupWorkbenchCases(prepared);
  registerSourceWorkbenchCases(prepared, reviewFixture);
  registerMainContentWorkbenchCases(prepared);
  registerCommandConsoleWorkbenchCases(prepared, reviewFixture);
  registerChatExecutionWorkbenchCases(prepared);
  registerChatConfigurationWorkbenchCases(prepared);
  registerShutdownWorkbenchCases(prepared, reviewFixture);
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
