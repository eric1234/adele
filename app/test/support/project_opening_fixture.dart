import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_product/adele_product.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';

import '../../tool/local_directory_project_frontend_compiler.dart';
import 'backend_test_sdk.dart';
import 'prepared_frontend_installations.dart';
import 'project_provider.dart';

const localDirectoryProjectPluginId =
    'dev.adele.plugin.local-directory-project';

/// Each suite builds its own real frontend and two AOT snapshots once.
final class ProjectOpeningArtifacts {
  late final Directory temporary;
  late final Directory installations;
  late final File frontendArtifact;
  late final File backendArtifact;
  late final String dartaotruntime;

  Future<void> prepare(Directory repository) async {
    temporary = await Directory.systemTemp.createTemp('adele-project-opening-');
    frontendArtifact = await File('${temporary.path}/frontend.evc')
        .writeAsBytes(
          await compileLocalDirectoryProjectFrontend(
            repositoryRoot: repository,
          ),
        );
    final sdk = backendTestSdk();
    dartaotruntime = sdk.aotRuntime;
    backendArtifact = File('${temporary.path}/backend.aot');
    for (final (entrypoint, artifact) in [
      (
        'packages/plugin_backend_host/bin/adele_backend_host.dart',
        File('${temporary.path}/host.aot'),
      ),
      (
        'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
        backendArtifact,
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: entrypoint,
        artifact: artifact,
        stage: 'project-opening',
      );
    }
    installations = await prepareFrontendInstallations(
      root: Directory('${temporary.path}/installed'),
      artifacts: {localDirectoryProjectPluginId: frontendArtifact},
      backendArtifacts: {localDirectoryProjectPluginId: backendArtifact},
    );
  }
}

final class ProjectOpeningFixture {
  ProjectOpeningFixture(this.artifacts) {
    ids = ProjectOpeningIds();
    runtime = NativeAdeleRuntime(ids: ids);
    final directory = Directory.systemTemp.createTempSync(
      'adele-project-source-',
    );
    source = Directory('${directory.path}/Project Name')..createSync();
    addTearDown(() async {
      if (runtime.plugins.state != ApplicationPluginState.closed) {
        await runtime.close();
      }
      directory.deleteSync(recursive: true);
    });
    final original = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker = ProjectDirectoryPicker();
    addTearDown(() => FileSelectorPlatform.instance = original);
  }

  final ProjectOpeningArtifacts artifacts;
  late NativeAdeleRuntime runtime;
  late ProjectOpeningIds ids;
  late final Directory source;
  late final ProjectDirectoryPicker picker;
  var _preparedMounted = false;

  AdeleApplication publicApplication({
    NativeAdeleRuntime Function()? createRuntime,
  }) => AdeleApplication(
    createRuntime: createRuntime ?? () => runtime,
    bootstrapPlugins: (plugins) {
      plugins.configureSettingsLoader(
        (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
      );
      return plugins.start(installationRoot: '');
    },
  );

  Future<void> mountPreparedSelector(
    WidgetTester tester, {
    NativeAdeleRuntime Function()? createRuntime,
    Directory? installationRoot,
    bool hasBackend = true,
  }) async {
    _preparedMounted = true;
    await tester.runAsync(() async {
      final registered = runtime.extensions.changes.firstWhere(
        (_) => runtime.extensions
            .discover(projectSelectorContributions)
            .isNotEmpty,
      );
      late Future<void> starting;
      await tester.pumpWidget(
        AdeleApplication(
          createRuntime: createRuntime ?? () => runtime,
          bootstrapPlugins: (plugins) {
            plugins.configureSettingsLoader(
              (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
            );
            return starting = plugins.start(
              installationRoot:
                  (installationRoot ?? artifacts.installations).path,
              dartaotruntimeExecutable: artifacts.dartaotruntime,
              hostArtifactPath: '${artifacts.temporary.path}/host.aot',
            );
          },
        ),
      );
      await starting;
      expect(runtime.plugins.state, ApplicationPluginState.ready);
      await registered.timeout(const Duration(seconds: 10));
    });
    await tester.pumpAndSettle();
    expect(runtime.plugins.state, ApplicationPluginState.ready);
    expect(runtime.plugins.host, hasBackend ? isNotNull : isNull);
    expect(runtime.plugins.backends, hasLength(hasBackend ? 1 : 0));
    if (hasBackend) {
      expect(
        runtime.plugins.backends.single.state,
        InstalledBackendState.active,
      );
    }
    expect(runtime.plugins.catalog!.issues, isEmpty);
    expect(runtime.plugins.catalog!.installations, hasLength(1));
    expect(
      runtime.plugins.catalog!.installations.single.metadata.id.value,
      localDirectoryProjectPluginId,
    );
    expect(
      runtime.extensions.discover(projectSelectorContributions).single.id.value,
      'dev.adele.plugin.local-directory-project.project-selector',
    );
    expect(find.text('Open Local Directory...'), findsOneWidget);
    expect(
      picker.calls,
      0,
      reason: 'Activation must not invoke the native picker.',
    );
  }

  Future<void> settleOpening(WidgetTester tester) async {
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      await tester.pump();
      while (find.text('Selecting Project...').evaluate().isNotEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
      expect(find.text('Selecting Project...'), findsNothing);
    });
    await tester.pumpAndSettle();
  }

  Future<void> disposeApplication(WidgetTester tester) async {
    Future<void> dispose() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await runtime.close();
    }

    // Prepared startup and child-process shutdown run outside fake async; public
    // fixtures keep their completed bootstrap futures in the widget test zone.
    if (_preparedMounted) {
      await tester.runAsync(dispose);
    } else {
      await dispose();
    }
    await tester.pumpAndSettle();
  }

  void expectNoProject(WidgetTester tester) {
    expect(runtime.store.project(ProjectId('selected-1')), isNull);
    expect(tester.widget<AdeleShell>(find.byType(AdeleShell)).project, isNull);
    expect(find.text('No Project is open'), findsOneWidget);
    expect(find.text('Project is open'), findsNothing);
    expect(tester.takeException(), isNull);
  }

  /// Runs the same assertions against either the stock picker or a public selector.
  Future<void> openAndRetainProject(
    WidgetTester tester, {
    void Function(Future<Uri?> Function())? registerPublicSelector,
  }) async {
    final native = registerPublicSelector == null;
    int selections = 0;
    int runtimeCreations = 0;
    final Uri uri = source.uri;
    if (registerPublicSelector == null) {
      picker.pick = () async {
        selections++;
        return '${source.parent.path}/./Project Name/';
      };
    } else {
      registerPublicSelector(() async {
        selections++;
        return uri;
      });
    }
    NativeAdeleRuntime createRuntime() {
      runtimeCreations++;
      return runtime;
    }

    if (native) {
      await mountPreparedSelector(tester, createRuntime: createRuntime);
    } else {
      await tester.pumpWidget(publicApplication(createRuntime: createRuntime));
      expect(find.text('Open Local Directory...'), findsNothing);
    }
    expect(ids.calls, isEmpty);

    await tester.tap(
      find.text(native ? 'Open Local Directory...' : 'Open Test Source...'),
    );
    await settleOpening(tester);

    final Project project = tester
        .widget<AdeleShell>(find.byType(AdeleShell))
        .project!;
    expect(project.id, ProjectId('selected-1'));
    expect(project.sourceLocation, uri);
    expect(runtime.store.project(project.id), same(project));
    expect(
      File.fromUri(
        source.uri.resolve(
          native ? '.adele/data.db' : TestProjectProvider.databaseRelativePath,
        ),
      ).existsSync(),
      isTrue,
    );
    expect(ids.calls, <String>['project']);
    expect(selections, 1);
    expect(picker.calls, native ? 1 : 0);
    expect(find.text('No Project is open'), findsNothing);
    expect(find.text('Open Test Source...'), findsNothing);
    expect(find.text('Project Name'), findsOneWidget);
    expect(find.byKey(const ValueKey('project-breadcrumb')), findsOneWidget);
    expect(find.textContaining('Task Browser is unavailable'), findsOneWidget);
    expect(tester.widget<AdeleShell>(find.byType(AdeleShell)).task, isNull);
    expect(find.text('New Task'), findsNothing);
    expect(runtime.store.tasksFor(project.id), isEmpty);
    expect(
      runtime.registry.providersFor(environmentProviderCapability),
      isEmpty,
    );
    expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);

    await tester.pumpWidget(publicApplication(createRuntime: createRuntime));
    expect(runtimeCreations, 1);
    expect(
      tester.widget<AdeleShell>(find.byType(AdeleShell)).project,
      same(project),
    );
    expect(ids.calls, <String>['project']);
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    expect(find.textContaining('Task Browser is unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApplication(tester);
  }
}

final class ProjectDirectoryPicker extends FileSelectorPlatform {
  int calls = 0;
  Future<String?> Function() pick = () async => null;

  @override
  Future<String?> getDirectoryPathWithOptions(FileDialogOptions options) {
    calls++;
    return pick();
  }
}

final class ProjectOpeningIds implements ProductIdSource {
  final List<String> calls = <String>[];
  bool failProject = false;

  @override
  ProjectId nextProjectId() {
    calls.add('project');
    if (failProject) throw StateError('Project creation failed');
    return ProjectId('selected-${calls.length}');
  }

  @override
  TaskId nextTaskId() => throw StateError('Must not create a Task');

  @override
  EnvironmentId nextEnvironmentId() =>
      throw StateError('Must not create an Environment');

  @override
  SessionId nextSessionId() => throw StateError('Must not create a Session');
}
