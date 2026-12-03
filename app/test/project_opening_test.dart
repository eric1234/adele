@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'support/prepared_frontend_installations.dart';
import 'support/project_opening_fixture.dart';
import 'support/project_provider.dart';

void main() {
  final artifacts = ProjectOpeningArtifacts();
  late Directory frontendOnly;
  late ProjectOpeningFixture fixture;

  setUpAll(() async {
    await artifacts.prepare(Directory.current.parent);
    frontendOnly = await prepareFrontendInstallations(
      root: Directory('${artifacts.temporary.path}/frontend-only'),
      artifacts: {localDirectoryProjectPluginId: artifacts.frontendArtifact},
    );
  });
  tearDownAll(() => artifacts.temporary.delete(recursive: true));

  setUp(() {
    fixture = ProjectOpeningFixture(artifacts);
  });

  ExtensionRegistration registerSelector(
    Future<Uri?> Function() select, {
    ProviderId? providerId,
  }) {
    final ExtensionRegistration registration = fixture.runtime.extensions
        .register(
          point: projectSelectorContributions,
          id: ExtensionId('dev.adele.test.project-selector'),
          value: ProjectSelectorContribution(
            displayName: 'Open Test Source...',
            projectProviderId: providerId ?? testProjectProviderId,
            selectProject: select,
          ),
        );
    // This test owns its additional contribution, not the stock runtime.
    addTearDown(registration.close);
    return registration;
  }

  TestProjectProvider registerProvider({
    ProviderId? providerId,
    String pluginId = 'dev.adele.plugin.test-project',
    Future<ProjectBacking> Function(Uri)? prepare,
  }) {
    final provider = TestProjectProvider(
      fixture.runtime.registry,
      providerId: providerId,
      pluginId: pluginId,
      prepare: prepare,
    );
    addTearDown(provider.close);
    return provider;
  }

  testWidgets(
    'opens one durable Project and retains it: public selector',
    (tester) => fixture.openAndRetainProject(
      tester,
      registerPublicSelector: (select) {
        registerProvider();
        registerSelector(select);
      },
    ),
  );

  testWidgets('no selectors renders an unavailable state', (tester) async {
    await tester.pumpWidget(
      AdeleApplication(createRuntime: () => fixture.runtime),
    );

    fixture.expectNoProject(tester);
    expect(find.text('No Project selectors are available.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(fixture.ids.calls, isEmpty);
    await fixture.disposeApplication(tester);
  });

  testWidgets(
    'missing named provider does not invoke a selector or fall back',
    (tester) async {
      final other = registerProvider(
        providerId: ProviderId('dev.adele.project.other'),
      );
      var selections = 0;
      registerSelector(() async {
        selections++;
        return fixture.source.uri;
      });
      await tester.pumpWidget(
        AdeleApplication(createRuntime: () => fixture.runtime),
      );
      await tester.tap(find.text('Open Test Source...'));
      await tester.pumpAndSettle();

      fixture.expectNoProject(tester);
      expect(find.textContaining('Could not open Project:'), findsOneWidget);
      expect(selections, 0);
      expect(other.calls, isEmpty);
      expect(fixture.ids.calls, isEmpty);
      expect(fixture.source.listSync(), isEmpty);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('non-local backing is unsupported, not a volatile Project', (
    tester,
  ) async {
    final provider = registerProvider();
    final uri = Uri.parse(
      'catalog://team/Project%20Name?revision=stable#details',
    );
    registerSelector(() async => uri);
    await tester.pumpWidget(
      AdeleApplication(createRuntime: () => fixture.runtime),
    );
    await tester.tap(find.text('Open Test Source...'));
    await tester.pumpAndSettle();

    fixture.expectNoProject(tester);
    expect(provider.calls, [uri]);
    expect(fixture.ids.calls, isEmpty);
    expect(fixture.source.listSync(), isEmpty);
    expect(find.textContaining('Could not open Project:'), findsOneWidget);
    await fixture.disposeApplication(tester);
  });

  testWidgets('cancellation never invokes source preparation', (tester) async {
    final provider = registerProvider();
    var selections = 0;
    registerSelector(() async {
      selections++;
      return null;
    });
    await tester.pumpWidget(
      AdeleApplication(createRuntime: () => fixture.runtime),
    );
    for (var invocation = 0; invocation < 2; invocation++) {
      await tester.tap(find.text('Open Test Source...'));
      await tester.pumpAndSettle();
      fixture.expectNoProject(tester);
      expect(find.textContaining('Could not open Project:'), findsNothing);
    }
    expect(selections, 2);
    expect(provider.calls, isEmpty);
    expect(fixture.ids.calls, isEmpty);
    expect(fixture.source.listSync(), isEmpty);
    await fixture.disposeApplication(tester);
  });

  for (final spoof in [false, true]) {
    testWidgets(
      'prepared frontend without backend rejects ${spoof ? 'same-PluginId provider spoof' : 'missing provider'}',
      (tester) async {
        final provider = spoof
            ? registerProvider(
                providerId: ProviderId('dev.adele.project.local-directory'),
                pluginId: localDirectoryProjectPluginId,
              )
            : null;
        await fixture.mountPreparedSelector(
          tester,
          installationRoot: frontendOnly,
          hasBackend: false,
        );
        await tester.tap(find.text('Open Local Directory...'));
        await tester.pumpAndSettle();
        fixture.expectNoProject(tester);
        expect(find.textContaining('Could not open Project:'), findsOneWidget);
        expect(fixture.picker.calls, 0);
        expect(provider?.calls ?? [], isEmpty);
        expect(fixture.ids.calls, isEmpty);
        expect(fixture.source.listSync(), isEmpty);
        await fixture.disposeApplication(tester);
      },
    );
  }

  testWidgets(
    'active owning backend rejects an unrelated provider registration',
    (tester) async {
      final provider = registerProvider(
        pluginId: localDirectoryProjectPluginId,
      );
      late Directory root;
      await tester.runAsync(() async {
        root = await prepareFrontendInstallations(
          root: Directory('${fixture.source.parent.path}/wrong-provider'),
          artifacts: {
            localDirectoryProjectPluginId: artifacts.frontendArtifact,
          },
          backendArtifacts: {
            localDirectoryProjectPluginId: artifacts.backendArtifact,
          },
        );
        final manifest = File(
          '${root.path}/$localDirectoryProjectPluginId/adele_plugin.installation.json',
        );
        final data =
            jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        data['components']['frontend']['extensions'][0]['projectProviderId'] =
            provider.providerId.value;
        await manifest.writeAsString(jsonEncode(data));
      });
      await fixture.mountPreparedSelector(tester, installationRoot: root);
      expect(
        fixture.runtime.registry.providersFor(projectProviderCapability),
        hasLength(2),
      );
      await tester.tap(find.text('Open Local Directory...'));
      await tester.pumpAndSettle();

      fixture.expectNoProject(tester);
      expect(
        find.textContaining('provider does not belong to the owning backend'),
        findsOneWidget,
      );
      expect(provider.calls, isEmpty);
      expect(fixture.picker.calls, 0);
      expect(fixture.ids.calls, isEmpty);
      expect(fixture.source.listSync(), isEmpty);
      await fixture.disposeApplication(tester);
    },
  );

  test(
    'owning backend requires the exact shared installation snapshot',
    () async {
      await fixture.runtime.plugins.start(
        installationRoot: artifacts.installations.path,
        dartaotruntimeExecutable: artifacts.dartaotruntime,
        hostArtifactPath: '${artifacts.temporary.path}/host.aot',
      );
      final frontends = ApplicationFrontendBootstrap(
        extensions: fixture.runtime.extensions,
      );
      addTearDown(frontends.close);
      final otherSnapshot = await PreparedPluginCatalog.discover(
        artifacts.installations.path,
      );
      await frontends.start(otherSnapshot);
      final selector = fixture.runtime.extensions
          .discover(projectSelectorContributions)
          .single;
      final provider = fixture.runtime.lifecycle.resolveProjectProvider(
        selector.value.projectProviderId,
      );
      expect(
        otherSnapshot.installations.single.metadata.id,
        fixture.runtime.plugins.catalog!.installations.single.metadata.id,
      );
      expect(
        otherSnapshot.installations.single,
        isNot(same(fixture.runtime.plugins.catalog!.installations.single)),
      );
      expect(
        () => frontends.validateProjectProvider(
          selector,
          provider,
          fixture.runtime.plugins,
        ),
        throwsStateError,
      );
      expect(fixture.picker.calls, 0);
      expect(fixture.ids.calls, isEmpty);
      expect(fixture.source.listSync(), isEmpty);
    },
  );

  testWidgets(
    'backend replacement during native picking cannot rebind the operation',
    (tester) async {
      final selection = Completer<String?>();
      fixture.picker.pick = () => selection.future;
      await fixture.mountPreparedSelector(tester);
      final providerId = fixture.runtime.extensions
          .discover(projectSelectorContributions)
          .single
          .value
          .projectProviderId;
      final captured = fixture.runtime.lifecycle.resolveProjectProvider(
        providerId,
      );
      await tester.tap(find.text('Open Local Directory...'));
      await tester.pump();
      expect(fixture.picker.calls, 1);
      await tester.runAsync(() async {
        final retired = fixture.runtime.plugins.changes.firstWhere(
          (_) => fixture.runtime.registry
              .providersFor(projectProviderCapability)
              .isEmpty,
        );
        await fixture.runtime.plugins.backends.single.connection!.close();
        await retired.timeout(const Duration(seconds: 10));
      });
      final replacement = registerProvider(
        providerId: providerId,
        pluginId: localDirectoryProjectPluginId,
      );
      selection.complete(fixture.source.path);
      await tester.pumpAndSettle();

      fixture.expectNoProject(tester);
      expect(
        () => captured.endpointAs<CapabilityEndpoint>(),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(find.textContaining('Could not open Project:'), findsOneWidget);
      expect(replacement.calls, isEmpty);
      expect(fixture.ids.calls, isEmpty);
      expect(fixture.source.listSync(), isEmpty);
      await fixture.disposeApplication(tester);
    },
  );

  for (final replace in [false, true]) {
    testWidgets(
      'provider ${replace ? 'replacement' : 'retirement'} during selection cannot rebind or publish',
      (tester) async {
        final selection = Completer<Uri?>();
        final provider = registerProvider();
        registerSelector(() => selection.future);
        await tester.pumpWidget(
          AdeleApplication(createRuntime: () => fixture.runtime),
        );
        await tester.tap(find.text('Open Test Source...'));
        await tester.pump();
        expect(find.text('Selecting Project...'), findsOneWidget);
        await provider.registration.close();
        final replacement = replace ? registerProvider() : null;
        selection.complete(fixture.source.uri);
        await tester.pumpAndSettle();

        fixture.expectNoProject(tester);
        expect(find.textContaining('Could not open Project:'), findsOneWidget);
        expect(provider.calls, isEmpty);
        expect(replacement?.calls ?? [], isEmpty);
        expect(fixture.ids.calls, isEmpty);
        expect(fixture.source.listSync(), isEmpty);
        await fixture.disposeApplication(tester);
      },
    );
  }

  for (final retireProvider in [false, true]) {
    testWidgets(
      '${retireProvider ? 'provider' : 'selector'} retirement during preparation rejects late backing',
      (tester) async {
        final prepared = Completer<ProjectBacking>();
        final provider = registerProvider(prepare: (_) => prepared.future);
        final selector = registerSelector(() async => fixture.source.uri);
        await tester.pumpWidget(
          AdeleApplication(createRuntime: () => fixture.runtime),
        );
        await tester.tap(find.text('Open Test Source...'));
        await tester.pump();
        expect(provider.calls, [fixture.source.uri]);
        expect(fixture.ids.calls, isEmpty);
        if (retireProvider) {
          await provider.registration.close();
          registerProvider();
        } else {
          await selector.close();
          registerSelector(
            () async => throw StateError('No selector fallback'),
          );
        }
        prepared.complete(
          ProjectBacking(
            sourceLocation: fixture.source.uri,
            databaseRelativePath: TestProjectProvider.databaseRelativePath,
          ),
        );
        await tester.pumpAndSettle();

        fixture.expectNoProject(tester);
        expect(find.textContaining('Could not open Project:'), findsOneWidget);
        expect(provider.calls, hasLength(1));
        expect(fixture.ids.calls, isEmpty);
        expect(fixture.source.listSync(), isEmpty);
        await fixture.disposeApplication(tester);
      },
    );
  }

  testWidgets(
    'selector error does not create a Project or substitute a selector',
    (tester) async {
      int fallbackCalls = 0;
      await fixture.mountPreparedSelector(tester);
      final fallbackProvider = registerProvider();
      registerSelector(() async {
        fallbackCalls++;
        return fixture.source.uri;
      });
      fixture.picker.pick = () async => throw StateError('picker failed');
      await tester.pump();
      await tester.tap(find.text('Open Local Directory...'));
      await tester.pumpAndSettle();

      fixture.expectNoProject(tester);
      expect(fixture.ids.calls, isEmpty);
      expect(
        find.textContaining('Could not open Project: Bad state: picker failed'),
        findsOneWidget,
      );
      expect(find.text('Open Test Source...'), findsOneWidget);
      expect(fallbackCalls, 0);
      expect(fallbackProvider.calls, isEmpty);
      expect(fixture.picker.calls, 1);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('lifecycle failure preserves the pre-Project state', (
    tester,
  ) async {
    fixture.ids.failProject = true;
    registerProvider();
    registerSelector(() async => fixture.source.uri);
    await tester.pumpWidget(
      AdeleApplication(createRuntime: () => fixture.runtime),
    );
    await tester.tap(find.text('Open Test Source...'));
    await tester.pumpAndSettle();

    fixture.expectNoProject(tester);
    expect(fixture.ids.calls, <String>['project']);
    expect(find.textContaining('Project creation failed'), findsOneWidget);
    await fixture.disposeApplication(tester);
  });

  testWidgets(
    'pending selection disables actions and rejects duplicate invocation',
    (tester) async {
      final selection = Completer<String?>();
      fixture.picker.pick = () => selection.future;
      await fixture.mountPreparedSelector(tester);
      await tester.runAsync(() async {
        registerProvider();
        registerSelector(
          () async => throw StateError('Must not invoke a second selector'),
        );
      });
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('Open Local Directory...')).dy,
        lessThan(tester.getTopLeft(find.text('Open Test Source...')).dy),
      );
      await tester.tap(find.text('Open Local Directory...'));
      await tester.tap(find.text('Open Local Directory...'));
      await tester.pump();

      expect(fixture.picker.calls, 1);
      expect(fixture.ids.calls, isEmpty);
      expect(find.text('Selecting Project...'), findsOneWidget);
      for (final FilledButton button in tester.widgetList<FilledButton>(
        find.byType(FilledButton),
      )) {
        expect(button.onPressed, isNull);
      }
      selection.complete(fixture.source.path);
      await fixture.settleOpening(tester);
      expect(fixture.ids.calls, <String>['project']);
      expect(
        find.textContaining('Task Browser is unavailable'),
        findsOneWidget,
      );
      expect(tester.widget<AdeleShell>(find.byType(AdeleShell)).task, isNull);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('retired selector cannot publish an in-flight result', (
    tester,
  ) async {
    final selection = Completer<Uri?>();
    final provider = registerProvider();
    final registration = registerSelector(() => selection.future);
    await tester.pumpWidget(
      AdeleApplication(createRuntime: () => fixture.runtime),
    );
    final selector = fixture.runtime.extensions
        .discover(projectSelectorContributions)
        .single;
    await tester.tap(find.text('Open Test Source...'));
    await tester.pump();
    await registration.close();
    await tester.pump();
    expect(find.text('Open Test Source...'), findsNothing);
    expect(find.text('No Project selectors are available.'), findsOneWidget);
    selection.complete(fixture.source.uri);
    await tester.pumpAndSettle();

    fixture.expectNoProject(tester);
    expect(fixture.ids.calls, isEmpty);
    expect(selector.validate, throwsA(isA<StaleExtensionBinding>()));
    expect(find.textContaining('Could not open Project:'), findsOneWidget);
    expect(provider.calls, isEmpty);
    expect(fixture.source.listSync(), isEmpty);
    await fixture.disposeApplication(tester);
  });

  for (final bool exit in <bool>[false, true]) {
    testWidgets(
      'late preparation after ${exit ? 'exit' : 'disposal'} drains without opening a database',
      (tester) async {
        final prepared = Completer<ProjectBacking>();
        final provider = registerProvider(prepare: (_) => prepared.future);
        final backing = ProjectBacking(
          sourceLocation: fixture.source.uri,
          databaseRelativePath: TestProjectProvider.databaseRelativePath,
        );
        try {
          registerSelector(() async => fixture.source.uri);
          await tester.pumpWidget(
            AdeleApplication(createRuntime: () => fixture.runtime),
          );
          await tester.tap(find.text('Open Test Source...'));
          await tester.pump();
          expect(provider.calls, [fixture.source.uri]);
          Future<AppExitResponse>? exiting;
          if (exit) {
            exiting = tester.binding.handleRequestAppExit();
          } else {
            await tester.pumpWidget(const SizedBox.shrink());
          }
          await tester.pump();
          expect(fixture.runtime.plugins.state, ApplicationPluginState.closed);
          expect(prepared.isCompleted, isFalse);
          expect(fixture.ids.calls, isEmpty);
          prepared.complete(backing);
          await tester.pumpAndSettle();
          if (exiting != null) expect(await exiting, AppExitResponse.exit);
          expect(fixture.runtime.plugins.state, ApplicationPluginState.closed);
          expect(
            fixture.runtime.store.project(ProjectId('selected-1')),
            isNull,
          );
          expect(fixture.ids.calls, isEmpty);
          expect(fixture.source.listSync(), isEmpty);
          expect(find.textContaining('Could not open Project:'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          // Release the provider inside fake async even when an assertion fails.
          if (!prepared.isCompleted) prepared.complete(backing);
          await tester.pumpAndSettle();
          await fixture.disposeApplication(tester);
        }
      },
      timeout: const Timeout(Duration(seconds: 30)),
    );

    testWidgets(
      'late selection after ${exit ? 'exit' : 'disposal'} is ignored',
      (tester) async {
        final selection = Completer<String?>();
        fixture.picker.pick = () => selection.future;
        await fixture.mountPreparedSelector(tester);
        final selector = fixture.runtime.extensions
            .discover(projectSelectorContributions)
            .single;
        await tester.tap(find.text('Open Local Directory...'));
        await tester.pump();

        if (exit) {
          expect(
            await tester.runAsync(tester.binding.handleRequestAppExit),
            AppExitResponse.exit,
          );
        } else {
          await tester.runAsync(() async {
            final retired = fixture.runtime.extensions.changes.firstWhere(
              (_) => fixture.runtime.extensions
                  .discover(projectSelectorContributions)
                  .isEmpty,
            );
            await tester.pumpWidget(const SizedBox.shrink());
            await retired.timeout(const Duration(seconds: 10));
            // Revocation precedes asynchronous backend release; join its
            // existing close rather than depending on a microtask count.
            await fixture.runtime.plugins.close().timeout(
              const Duration(seconds: 10),
            );
          });
        }
        await tester.pump();
        expect(selection.isCompleted, isFalse);
        expect(fixture.runtime.plugins.state, ApplicationPluginState.closed);
        selection.complete(fixture.source.path);
        await tester.pumpAndSettle();

        expect(fixture.ids.calls, isEmpty);
        expect(fixture.runtime.store.project(ProjectId('selected-1')), isNull);
        expect(selector.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(fixture.picker.calls, 1);
        expect(tester.takeException(), isNull);
        await fixture.disposeApplication(tester);
      },
    );
  }
}
