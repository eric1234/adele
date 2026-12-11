import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_plugin_backend_support/backend_local_state.dart';

import 'application_plugin_bootstrap.dart';
import 'backend_local_state_host.dart';
import 'prepared_settings.dart';
import 'product_lifecycle.dart';
import 'project_storage_host.dart';
import 'run_id_source.dart';

/// Pure-Dart application-lifetime host graph without implicit plugin activations.
/// Providers and product operations are established separately by callers.
base class AdeleRuntime {
  AdeleRuntime({
    ProductIdSource? ids,
    RunIdSource? runIds,
    int? maxModelInvocations,
    String Function()? localStateRoot,
    EnvironmentEstablishmentOwner? Function(ProviderBinding)?
    captureEstablishmentOwner,
  }) : _injectedMaxModelInvocations = maxModelInvocations == null
           ? null
           : coreMaxModelInvocationsSetting.validate(maxModelInvocations),
       runIds = runIds ?? MonotonicRunIdSource() {
    lifecycle = ProductLifecycleCoordinator.generated(
      store: store,
      registry: registry,
      extensions: extensions,
      ids: ids,
      captureEstablishmentOwner:
          captureEstablishmentOwner ??
          (binding) {
            final backend = plugins.backendForProvider(binding);
            if (backend == null) return null;
            return EnvironmentEstablishmentOwner(
              pluginId: PluginId(backend.connection!.pluginId),
              validate: () => backend.validateProviderOwnership(binding),
            );
          },
    );
    plugins = ApplicationPluginBootstrap(
      registry,
      extensions,
      createInfrastructureServices: (connection) => {
        ...projectStorageServices(lifecycle, connection),
        backendLocalStateServiceId: BackendLocalStateServiceDispatcher(
          BackendLocalStateHost(
            validateAccess: connection.validateInfrastructureContext,
            localStateRoot: localStateRoot,
          ),
        ),
      },
    );
    contextComposer = InferenceContextComposer(extensions);
  }

  final CapabilityRegistry registry = CapabilityRegistry();
  final ExtensionRegistry extensions = ExtensionRegistry();
  final InMemoryProductStore store = InMemoryProductStore();
  final RunIdSource runIds;
  final int? _injectedMaxModelInvocations;

  /// Standalone hosts may inject a resolved limit without reading user files.
  /// Normal application execution uses only the immutable startup capture.
  int? get configuredMaxModelInvocations =>
      _injectedMaxModelInvocations ?? plugins.maxModelInvocations;

  int get maxModelInvocations =>
      configuredMaxModelInvocations ??
      (throw const ModelInvocationLimitUnavailable());

  late final ProductLifecycleCoordinator lifecycle;
  late final InferenceContextComposer contextComposer;
  late final ApplicationPluginBootstrap plugins;
  late final runModelPreferences = RunModelPreferenceResolver(
    extensions,
    captureExpected: plugins.captureExpectedRunModelPreferences,
  );
  Future<void>? _closing;

  /// Stops admission and joins database cleanup with backend shutdown so normal
  /// request revocation can settle outstanding product opens.
  /// Concurrent and subsequent callers observe the same completion or failure.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() {
    final productClosing = Future<void>.sync(lifecycle.close);
    return Future.wait<void>([
      productClosing,
      Future<void>.sync(plugins.close),
    ]).then((_) {});
  }
}

final class ModelInvocationLimitUnavailable implements Exception {
  const ModelInvocationLimitUnavailable();

  static const message =
      'Run execution is unavailable. Check Maximum Model '
      'Invocations per Run in Global Settings, then restart ADELE.';

  @override
  String toString() => message;
}
