import 'dart:io';
import 'dart:isolate';

import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import '../../tool/model_configuration_frontend_compiler.dart';
import 'backend_test_sdk.dart';
import 'gated_project_storage.dart';
import 'project_provider.dart';
import 'selection_sessions.dart';

const modelConfigurationPluginId = 'dev.adele.plugin.model-configuration';
final presetRecordType = RecordTypeId('$modelConfigurationPluginId.preset');
final presetStrategyId = OrchestrationStrategyId('test.preset.strategy');
const offlineModel = {
  'provider-id': 'test.preset.offline',
  'model-id': ' Vendor/MiX:v1.2+custom ',
};
const presetValues = {'name': 'Same name', 'model': offlineModel};
const noModelPreset = 'Model Preset: No Model Preset';
const presetWaitBound = Duration(seconds: 10);

/// Fresh host and Model Configuration artifacts for one suite. Each owner
/// compiles its additional participants explicitly in its own setUpAll.
final class PreparedModelPreset {
  PreparedModelPreset(this.repositoryRoot);

  final Directory repositoryRoot;
  late final _sdk = backendTestSdk();
  late final Directory artifacts;
  late final File _host;
  late final File _modelBackend;
  late final File _modelSelector;

  Future<void> prepare() async {
    artifacts = await temporaryDirectory('model-preset-aot-');
    _host = File('${artifacts.path}/host.aot');
    _modelBackend = File('${artifacts.path}/model-configuration.aot');
    _modelSelector = File('${artifacts.path}/model-selector.evc');
    await compileBackend(
      'packages/plugin_backend_host/bin/adele_backend_host.dart',
      _host,
    );
    await compileBackend(
      'plugins/model_configuration/packages/backend/bin/model_configuration_backend.dart',
      _modelBackend,
    );
    final repository = repositoryRoot;
    // Do not reuse cached evaluator bridge type indices across compilations.
    await _modelSelector.writeAsBytes(
      await Isolate.run(
        () => compileModelConfigurationFrontend(repositoryRoot: repository),
      ),
    );
  }

  Future<void> compileBackend(String entrypoint, File artifact) async {
    await compileAotSnapshot(
      dartExecutable: _sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint: entrypoint,
      artifact: artifact,
      stage: 'model-preset-integration',
    );
  }

  Future<void> installModel(
    Directory directory, {
    required bool frontend,
  }) async {
    await directory.create(recursive: true);
    await _modelBackend.copy('${directory.path}/backend.aot');
    if (frontend) await _modelSelector.copy('${directory.path}/frontend.evc');
    await publishStockPluginInstallation(
      repositoryRoot: repositoryRoot,
      installationDirectory: directory,
      pluginId: modelConfigurationPluginId,
      displayName: 'Model Configuration',
      backend: true,
      frontend: frontend,
    );
  }

  Future<(ModelPresetFixture, SelectionGraph)> startSelectors(
    Directory root,
    Directory source,
  ) async {
    final f = ModelPresetFixture(presetStorageRoots(source));
    addTearDown(f.close);
    await f.start(root, this, gateStorage: true);
    return (f, await f.sessions(source));
  }
}

PlatformStorageRoots presetStorageRoots(Directory temporary) =>
    PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${temporary.path}/config',
      localStateRoot: '${temporary.path}/state',
      localDataRoot: '${temporary.path}/data',
      cacheRoot: '${temporary.path}/cache',
    );

final class ModelPresetFixture {
  ModelPresetFixture(this.roots);
  final PlatformStorageRoots roots;
  final runtime = AdeleRuntime(ids: MonotonicProductIdSource(seed: 'preset'));
  late final projectProvider = TestProjectProvider(runtime.registry);
  late ApplicationPluginBootstrap bootstrap = runtime.plugins;
  late GatedProjectStorage storage;
  GlobalSettingsService? _settings;
  GlobalSettingsService get settings => _settings ??= GlobalSettingsService(
    catalog: bootstrap.catalog!.settings,
    records: bootstrap.catalog!.records,
    roots: roots,
  );
  int reads = 0;
  Future<void>? _closing;

  Future<void> start(
    Directory installations,
    PreparedModelPreset prepared, {
    bool gateStorage = false,
    Map<String, List<String>> startupArguments = const {},
  }) async {
    await _settings?.close();
    _settings = null;
    // Storage and selector lifetime tests can hold a committed Model write.
    // Runs must use the production bootstrap captured by runtime.runModelPreferences.
    bootstrap = gateStorage
        ? ApplicationPluginBootstrap(
            runtime.registry,
            runtime.extensions,
            createInfrastructureServices: (connection) {
              final services = projectStorageServices(
                runtime.lifecycle,
                connection,
              );
              if (connection.pluginId != modelConfigurationPluginId) {
                return services;
              }
              storage = GatedProjectStorage(services[projectStorageServiceId]!);
              return {projectStorageServiceId: storage};
            },
          )
        : runtime.plugins;
    bootstrap.configureSettingsLoader(
      (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
    );
    bootstrap.configureRecordsLoader(
      (catalog, installation) =>
          settings.loadStartupRecords(catalog, installation),
    );
    bootstrap.configureCurrentRecordsLoader(loadCurrentRecords);
    await bootstrap.start(
      installationRoot: installations.path,
      dartaotruntimeExecutable: prepared._sdk.aotRuntime,
      hostArtifactPath: prepared._host.path,
      startupArguments: startupArguments,
    );
  }

  Future<StartupRecordsView> loadCurrentRecords(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) {
    reads++;
    return settings.loadCurrentRecords(catalog, installation);
  }

  PluginBackendConnection get connection => bootstrap.backends
      .singleWhere(
        (b) => b.installation.metadata.id.value == modelConfigurationPluginId,
      )
      .connection!;
  ModelPresetSelectionServiceClient get selections =>
      ModelPresetSelectionServiceClient(
        connection.channelFor(
          connection.defaultConfigurationContext,
          modelPresetSelectionServiceId,
        ),
      );
  ModelPresetCatalogServiceClient get catalog =>
      ModelPresetCatalogServiceClient(
        connection.channelFor(
          connection.defaultConfigurationContext,
          modelPresetCatalogServiceId,
        ),
      );
  Future<RecordView> create(
    String id, [
    Map<String, Object?> values = presetValues,
  ]) => settings.createRecord(
    presetRecordType,
    ConfigurationRecordId(id),
    values,
  );
  Future<Project> open(Directory source) => runtime.lifecycle.openProject(
    sourceLocation: source.uri,
    provider: runtime.lifecycle.resolveProjectProvider(
      projectProvider.providerId,
    ),
  );
  Future<SelectionGraph> sessions(
    Directory source, {
    bool volatile = false,
  }) async => createSelectionSessions(
    runtime,
    volatile ? runtime.lifecycle.createProject(source.uri) : await open(source),
    presetStrategyId,
  );
  List<Map<String, Object?>> rows(Project project) => [
    for (final row
        in runtime.lifecycle
            .existingDatabaseForProject(project)!
            .queryPluginRows(
              'SELECT * FROM adele_model_preset_selections ORDER BY session_id',
              {},
            ))
      row.values,
  ];

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    await bootstrap.close();
    await projectProvider.close();
    await runtime.close();
    await _settings?.close();
  }
}

(String, String?, int) selectionTuple(ModelPresetSelectionSnapshot s) =>
    (s.sessionId, s.selectedPresetId, s.revision);

void expectNoInference(ModelPresetFixture f, SelectionGraph graph) {
  expect(f.runtime.registry.providersFor(modelProviderCapability), isEmpty);
  for (final session in [graph.session, graph.otherSession]) {
    expect(f.runtime.store.runsForSession(session.id), isEmpty);
    expect(f.runtime.lifecycle.runActivitiesForSession(session.id), isEmpty);
  }
}

Future<Directory> temporaryDirectory(String prefix) async {
  final directory = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() => directory.delete(recursive: true));
  return directory;
}

Future<ApplicationFrontendBootstrap> startPresetFrontends(
  ModelPresetFixture f,
) async {
  final frontends = ApplicationFrontendBootstrap(
    extensions: f.runtime.extensions,
    backends: f.bootstrap,
    presentationSettings: () => f.settings,
    loadSettings: (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
  );
  addTearDown(frontends.close);
  await frontends.start(f.bootstrap.catalog!);
  for (final g in frontends.generations) {
    expect(g.state, InstalledFrontendState.active, reason: '${g.failure}');
  }
  return frontends;
}

/// The strategy pane chooses placement; the controls and their channels come
/// exclusively from the prepared stock registrations.
final class SelectorPane {
  SelectorPane(this.fixture, {bool placeLocation = true}) {
    final registration = fixture.runtime.extensions.register(
      point: mainContentContributions,
      id: ExtensionId('test.model-preset.strategy-pane'),
      value: MainContentContribution(
        order: 0,
        attach: (access) {
          if (access.session.strategyId != presetStrategyId) return;
          access.open(
            MainContentPane(
              id: 'main',
              title: 'Non-Chat strategy',
              createPresentation: () => placeLocation
                  ? access.buildSessionAccessoryLocation(
                      SessionAccessoryLocation.executionConfiguration,
                    )
                  : const Text('Plain strategy pane'),
            ),
          );
        },
      ),
    );
    addTearDown(registration.close);
  }
  final ModelPresetFixture fixture;
  Session? current;

  Future<void> present(WidgetTester tester, Session session) async {
    current = session;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MainContentHost(
            extensions: fixture.runtime.extensions,
            session: session,
            isCurrent: () => identical(current, session),
          ),
        ),
      ),
    );
  }
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  // Pump both the widget tree and the real backend process' event loop.
  final deadline = DateTime.now().add(presetWaitBound);
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
  }
  expect(ready(), isTrue, reason: 'Waiting for $reason.');
}

Future<void> waitForText(WidgetTester tester, String text) =>
    pumpUntil(tester, () => find.text(text).evaluate().isNotEmpty, '"$text"');

Future<void> tapText(WidgetTester tester, String text) async {
  await waitForText(tester, text);
  await tester.tap(find.text(text));
}

Future<void> chooseSelector(
  WidgetTester tester,
  String header,
  String choice,
  String selected,
) async {
  await tapText(tester, header);
  await tapText(tester, choice);
  await waitForText(tester, selected);
}
