import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import 'backend_test_sdk.dart';

const remoteToolBound = Duration(seconds: 10);

enum RemoteToolBackend {
  search('dev.adele.plugin.search-tools', 'search_tools'),
  filesystem('dev.adele.plugin.filesystem-tools', 'filesystem_tools'),
  conservativePolicy(
    'dev.adele.plugin.conservative-tool-policy',
    'conservative_tool_policy',
  ),
  command('dev.adele.plugin.command-tools', 'command_tools'),
  git('dev.adele.plugin.git', 'git'),
  modelToolProbe.fixture(
    'dev.adele.test.remote-model-tool',
    'app/test/core/fixtures/remote_model_tool_probe.dart',
  );

  const RemoteToolBackend(this.pluginId, String directory)
    : entrypoint =
          'plugins/$directory/packages/backend/bin/${directory}_backend.dart';
  const RemoteToolBackend.fixture(this.pluginId, this.entrypoint);
  final String pluginId;
  final String entrypoint;
}

/// Only compiled snapshots live for the suite. Each case starts its own host
/// and gets new registries, connections and activation generations.
final class RemoteToolFixture {
  RemoteToolFixture(this.backends, {required this.repository});

  final List<RemoteToolBackend> backends;
  final Directory repository;
  late Directory _artifacts;
  late String _runtime;
  late PluginBackendHost host;
  late CapabilityRegistry capabilities;
  late ExtensionRegistry extensions;

  File _artifact(String name) =>
      File.fromUri(_artifacts.uri.resolve('$name.aot'));

  Future<void> prepare() async {
    _artifacts = await Directory.systemTemp.createTemp('adele-remote-tools-');
    addTearDown(() => _artifacts.delete(recursive: true));
    final sdk = backendTestSdk();
    _runtime = sdk.aotRuntime;
    for (final (name, entrypoint) in [
      ('host', 'packages/plugin_backend_host/bin/adele_backend_host.dart'),
      for (final backend in backends) (backend.name, backend.entrypoint),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: entrypoint,
        artifact: _artifact(name),
        stage: 'remote-tool-integration',
      );
    }
  }

  Future<void> startHost({Map<String, String>? environment}) async {
    host = await PluginBackendHost.start(
      dartaotruntimeExecutable: _runtime,
      hostArtifactPath: _artifact('host').path,
      environment: environment,
    );
    addTearDown(host.close);
    capabilities = CapabilityRegistry();
    extensions = ExtensionRegistry();
  }

  Future<PluginBackendActivation> start(
    RemoteToolBackend backend, {
    List<String> arguments = const [],
    Map<String, Object> settings = const {},
    Map<String, AdeleBackendDispatcher> Function(PluginBackendConnection)?
    createInfrastructureServices,
  }) async {
    final connection = await host.startPlugin(
      pluginId: backend.pluginId,
      arguments: arguments,
      settings: settings,
      artifactUri: _artifact(backend.name).uri,
      createInfrastructureServices: createInfrastructureServices,
    );
    addTearDown(connection.close);
    final activation = await PluginBackendActivation.registerAdvertised(
      connection: connection,
      capabilities: capabilities,
      extensions: extensions,
      adapters: createRemoteExtensionAdapters(),
    );
    addTearDown(activation.close);
    return activation;
  }
}
