import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:flutter_test/flutter_test.dart';

ResolvedCommand stockDiffToggle(ExtensionRegistry extensions) =>
    CommandResolver(
      extensions,
    ).resolve(CommandId('dev.adele.diff-viewer.toggle'));

/// Only for a newly presented Session expected to have a hidden Diff pane.
/// Returning Sessions should assert the remembered pane without invoking this.
Future<void> showHiddenDiff(
  WidgetTester tester,
  ExtensionRegistry extensions,
) async {
  await tester.pump();
  expect(find.text('Diff'), findsNothing);
  final toggle = stockDiffToggle(extensions);
  expect(toggle.availability, CommandAvailability.enabled);
  // The fresh EVC starts actual backend I/O in its first frame. Mount it in
  // real async, like the suites' initial prepared frontend presentations.
  await tester.runAsync(() async {
    await toggle.invoke();
    await tester.pump();
  });
  expect(find.text('Diff'), findsOneWidget);
}
