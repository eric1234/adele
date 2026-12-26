import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:flutter_test/flutter_test.dart';

/// Window fixture for synthetic Sessions with no Project database.
ConsoleController testConsoleController(
  ExtensionRegistry extensions, {
  Duration cleanupTimeout = const Duration(seconds: 2),
  int presentationLimit = 4,
}) {
  final choices = <SessionId, bool>{};
  return ConsoleController(
    extensions,
    readVisibility: (session) => choices[session.id],
    writeVisibility: (session, visible) => choices[session.id] = visible,
    reportError: fail,
    cleanupTimeout: cleanupTimeout,
    presentationLimit: presentationLimit,
  );
}
