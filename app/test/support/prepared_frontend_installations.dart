import 'dart:io';

import '../../../tools/backend_artifacts.dart';
import '../../../tools/stock_frontend_descriptors.dart';

/// Prepares frontends and optional backends using the launcher's stock metadata.
Future<Directory> prepareFrontendInstallations({
  required Directory root,
  required Map<String, File> artifacts,
  Map<String, File> backendArtifacts = const {},
}) async {
  // These suites run from either app/ or a plugin's frontend package.
  var repository = Directory.current;
  while (!File.fromUri(
    repository.uri.resolve('tools/adele.dart'),
  ).existsSync()) {
    if (repository.parent.path == repository.path) {
      throw StateError('Cannot locate the ADELE checkout.');
    }
    repository = repository.parent;
  }
  await root.create(recursive: true);
  for (final entry in artifacts.entries) {
    final presentations = stockFrontendDescriptors[entry.key];
    final extensions = stockFrontendExtensionDescriptors[entry.key];
    if (presentations == null && extensions == null) {
      throw ArgumentError.value(entry.key, 'artifacts', 'Unknown stock plugin');
    }
    final directory = Directory.fromUri(root.uri.resolve('${entry.key}/'));
    await directory.create();
    await entry.value.copy(
      File.fromUri(directory.uri.resolve('frontend.evc')).path,
    );
    final backend = backendArtifacts[entry.key];
    if (backend != null) {
      await backend.copy(
        File.fromUri(directory.uri.resolve('backend.aot')).path,
      );
    }
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: directory,
      pluginId: entry.key,
      displayName: entry.key,
      backend: backend != null,
      frontend: true,
    );
  }
  return root;
}
