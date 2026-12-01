import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import 'gated_project_storage.dart';

final reviewProjectProvider = ProviderId('dev.adele.project.local-directory');
final _environmentProvider = ProviderId('test.review-draft.environment');
final _strategy = OrchestrationStrategyId('test.review-draft.strategy');

/// Gated prepared backends and an establishment-only, two-Environment Project.
/// Every generation owns its runtime, connections and storage dispatchers.
class ReviewProjectFixture {
  ReviewProjectFixture({ProductIdSource? ids})
    : runtime = AdeleRuntime(ids: ids) {
    bootstrap = ApplicationPluginBootstrap(
      runtime.registry,
      runtime.extensions,
      createInfrastructureServices: storageServices,
    );
    bootstrap.configureSettingsLoader(
      (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
    );
  }

  final AdeleRuntime runtime;
  late final ApplicationPluginBootstrap bootstrap;
  final probes = <PluginBackendConnection, GatedProjectStorage>{};
  Future<void>? _closing;

  Future<void> start({
    required Directory installations,
    required String aotRuntime,
    required File hostArtifact,
    required int backendCount,
    required int strategyCount,
  }) async {
    addTearDown(close);
    await bootstrap.start(
      installationRoot: installations.path,
      dartaotruntimeExecutable: aotRuntime,
      hostArtifactPath: hostArtifact.path,
    );
    expect(bootstrap.state, ApplicationPluginState.ready);
    expect(bootstrap.failure, isNull);
    expect(bootstrap.catalog!.issues, isEmpty);
    expect(bootstrap.backends, hasLength(backendCount));
    for (final backend in bootstrap.backends) {
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
    expect(
      runtime.registry.providersFor(environmentProviderCapability),
      isEmpty,
    );
    expect(
      runtime.extensions.discover(orchestrationStrategyContributions),
      hasLength(strategyCount),
    );
  }

  PluginBackendConnection connectionFor(String id) => bootstrap.backends
      .singleWhere((backend) => backend.installation.metadata.id.value == id)
      .connection!;

  Map<String, AdeleBackendDispatcher> storageServices(
    PluginBackendConnection connection,
  ) {
    final services = projectStorageServices(runtime.lifecycle, connection);
    expect(services.keys, [projectStorageServiceId]);
    final probe = GatedProjectStorage(services[projectStorageServiceId]!);
    probes[connection] = probe;
    return {projectStorageServiceId: probe};
  }

  Future<ReviewProjectGraph> createGraph(
    Directory source, {
    bool volatile = false,
    OrchestrationStrategyId? strategyId,
  }) async {
    final channel = _EstablishmentOnlyChannel();
    final environment = runtime.registry.register(
      provider: ProviderDescriptor(
        id: _environmentProvider,
        capability: environmentProviderCapability,
        pluginId: 'test.review-draft.environment',
        displayName: 'Establishment only',
        serviceId: environmentProviderServiceId,
      ),
      endpoint: AdeleRequestChannelEndpoint(
        channel: channel,
        serviceId: environmentProviderServiceId,
        isAvailable: () => true,
      ),
    );
    final strategy = runtime.extensions.register(
      point: orchestrationStrategyContributions,
      id: ExtensionId(_strategy.value),
      value: OrchestrationStrategyContribution(
        strategyId: _strategy,
        materialize: (_) =>
            throw StateError('Review records must not start execution.'),
      ),
    );
    try {
      final project = volatile
          ? runtime.lifecycle.createProject(source.uri)
          : await runtime.lifecycle.openProject(
              sourceLocation: source.uri,
              provider: runtime.lifecycle.resolveProjectProvider(
                reviewProjectProvider,
              ),
            );
      final task = await runtime.lifecycle.createTask(
        projectId: project.id,
        title: 'Review records',
        providerId: _environmentProvider,
      );
      final other = await runtime.lifecycle.createTask(
        projectId: project.id,
        title: 'Different Environment, same relative path',
        providerId: _environmentProvider,
      );
      final session = runtime.lifecycle.createSession(
        taskId: task.task.id,
        strategyId: strategyId ?? _strategy,
      );
      final otherSession = runtime.lifecycle.createSession(
        taskId: task.task.id,
        strategyId: strategyId ?? _strategy,
      );
      expect(channel.calls, 2);
      return (
        project: project,
        environment: task.environment,
        otherEnvironment: other.environment,
        session: session,
        otherSession: otherSession,
      );
    } finally {
      await environment.close();
      await strategy.close();
    }
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      await bootstrap.close();
    } finally {
      try {
        await runtime.close();
      } finally {
        for (final probe in probes.values) {
          await probe.close();
        }
      }
    }
  }
}

typedef ReviewProjectGraph = ({
  Project project,
  Environment environment,
  Environment otherEnvironment,
  Session session,
  Session otherSession,
});

final class _EstablishmentOnlyChannel implements AdeleRequestChannel {
  int calls = 0;
  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    expect(
      method,
      environmentProviderServiceEstablishId,
      reason:
          'Saving comments must not restore, read, or execute in an Environment.',
    );
    calls++;
    return {'providerState': <String, Object?>{}, 'initialState': null};
  }
}

T inspectProject<T>(Directory source, T Function(Database) inspect) {
  final database = sqlite3.open('${source.path}/.adele/data.db');
  try {
    return inspect(database);
  } finally {
    database.close();
  }
}

List<Map<String, Object?>> projectRows(Database database, String sql) => [
  for (final row in database.select(sql)) Map<String, Object?>.from(row),
];

Map<String, Object?> coreProductRows(Database database) => {
  for (final table in [
    'adele_product_projects',
    'adele_product_tasks',
    'adele_product_environments',
    'adele_product_sessions',
    'adele_product_session_environment_authority',
    'adele_product_runs',
  ])
    table: projectRows(database, 'SELECT * FROM $table ORDER BY 1'),
};

Future<Directory> reviewSource() async {
  final source = await Directory.systemTemp.createTemp('adele-review-project-');
  addTearDown(() => source.delete(recursive: true));
  return source;
}
