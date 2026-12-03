@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../../app/test/support/project_opening_fixture.dart';

void main() {
  final artifacts = ProjectOpeningArtifacts();
  late ProjectOpeningFixture fixture;

  setUpAll(
    () => artifacts.prepare(Directory.current.parent.parent.parent.parent),
  );
  tearDownAll(() => artifacts.temporary.delete(recursive: true));
  setUp(() {
    fixture = ProjectOpeningFixture(artifacts);
  });

  testWidgets(
    'opens one durable Project and retains it: prepared selector',
    (tester) => fixture.openAndRetainProject(tester),
  );

  testWidgets(
    'prepared selector reopens persisted identity after application restart',
    (tester) async {
      fixture.picker.pick = () async => fixture.source.path;
      await fixture.mountPreparedSelector(tester);
      await tester.tap(find.text('Open Local Directory...'));
      await fixture.settleOpening(tester);
      final original = tester
          .widget<AdeleShell>(find.byType(AdeleShell))
          .project!;
      await fixture.disposeApplication(tester);

      fixture.ids = ProjectOpeningIds()..failProject = true;
      fixture.runtime = NativeAdeleRuntime(ids: fixture.ids);
      fixture.picker.calls = 0;
      await fixture.mountPreparedSelector(tester);
      await tester.tap(find.text('Open Local Directory...'));
      await fixture.settleOpening(tester);
      final reopened = tester
          .widget<AdeleShell>(find.byType(AdeleShell))
          .project!;
      expect(reopened.id, original.id);
      expect(reopened.sourceLocation, original.sourceLocation);
      expect(reopened, isNot(same(original)));
      expect(fixture.runtime.store.project(reopened.id), same(reopened));
      expect(fixture.ids.calls, isEmpty);
      expect(
        find.textContaining('Task Browser is unavailable'),
        findsOneWidget,
      );
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('cancellation is a no-op and permits another invocation', (
    tester,
  ) async {
    await fixture.mountPreparedSelector(tester);

    for (int invocation = 0; invocation < 2; invocation++) {
      await tester.tap(find.text('Open Local Directory...'));
      await tester.pumpAndSettle();
      fixture.expectNoProject(tester);
      expect(fixture.ids.calls, isEmpty);
      expect(fixture.source.listSync(), isEmpty);
      expect(find.textContaining('Could not open Project'), findsNothing);
      expect(find.text('Selecting Project...'), findsNothing);
    }
    expect(fixture.picker.calls, 2);
    await fixture.disposeApplication(tester);
  });
}
