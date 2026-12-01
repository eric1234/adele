import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/stock_frontend_descriptors.dart';
import '../../tool/terminal_frontend_compiler.dart';

const terminalPluginId = 'dev.adele.plugin.terminal';

Future<PreparedPluginCatalog> prepareTerminalInstallation({
  required Directory repositoryRoot,
  required Directory temporary,
}) async {
  final installation = await Directory('${temporary.path}/terminal').create();
  await File(
    '${installation.path}/frontend.evc',
  ).writeAsBytes(await compileTerminalFrontend(repositoryRoot: repositoryRoot));
  await File(
    '${installation.path}/adele_plugin.installation.json',
  ).writeAsString(
    jsonEncode({
      'manifestVersion': 1,
      'metadata': {
        'id': terminalPluginId,
        'version': '1.0.0',
        'displayName': 'Terminal',
      },
      'components': {
        'frontend': {
          'artifact': 'frontend.evc',
          'presentations': stockFrontendDescriptors[terminalPluginId],
          'extensions': stockFrontendExtensionDescriptors[terminalPluginId],
        },
      },
    }),
  );
  final catalog = await PreparedPluginCatalog.discover(temporary.path);
  expect(catalog.issues, isEmpty);
  return catalog;
}
