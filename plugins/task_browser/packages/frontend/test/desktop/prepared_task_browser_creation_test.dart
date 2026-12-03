import 'dart:io';

import 'package:adele_product/adele_product.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../../app/test/support/task_creation_fixture.dart';

void main() {
  late Directory artifacts;
  late Directory installations;
  late TaskCreationFixture fixture;

  setUpAll(() async {
    artifacts = await Directory.systemTemp.createTemp('adele-task-browser-');
    installations = await prepareTaskBrowserInstallation(
      repositoryRoot: Directory.current.parent.parent.parent.parent,
      artifacts: artifacts,
    );
  });
  tearDownAll(() => artifacts.delete(recursive: true));
  setUp(() => fixture = TaskCreationFixture(installations));

  testWidgets(
    'local search and Task selection do not establish new product state',
    (tester) async {
      fixture.registerProvider();
      await fixture.mountApplication(tester);
      final project = await fixture.openProject(tester);
      for (final title in ['First Task', 'Second Task']) {
        await enterTitle(tester, title);
        await tester.tap(find.text('Create Task'));
        await tester.pump();
        fixture.channel.succeed(fixture.channel.calls.length - 1);
        await tester.pumpAndSettle();
      }
      final tasks = fixture.runtime.store.tasksFor(project.id);
      final search = find.byType(TextField);
      await tester.enterText(search, 'FIRST');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'First Task'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Second Task'), findsNothing);
      expect(shell(tester).task, same(tasks.last));
      await tester.tap(find.widgetWithText(ListTile, 'First Task'));
      await tester.pumpAndSettle();
      fixture.expectBrowserSelection(
        tester,
        tasks.first,
        fixture.runtime.store.primaryEnvironmentFor(tasks.first.id)!,
      );
      await tester.enterText(search, 'no matching title');
      await tester.pumpAndSettle();
      expect(find.text('No Tasks match your search.'), findsOneWidget);
      expect(shell(tester).task, same(tasks.first));
      expect(fixture.runtime.store.tasksFor(project.id), tasks);
      expect(fixture.channel.calls, hasLength(2));
      expect(fixture.ids.calls, [
        'project',
        'task',
        'environment',
        'task',
        'environment',
      ]);
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('blank titles fail before identity allocation', (tester) async {
    fixture.registerProvider();
    await fixture.mountApplication(tester);
    final Project project = await fixture.openProject(tester);
    await enterTitle(tester, '   ');
    await tester.tap(find.text('Create Task'));
    await tester.pumpAndSettle();
    expect(actionButton('Create Task'), findsNothing);
    tester.widget<TextField>(titleField()).onSubmitted!('\t\n');
    await tester.pump();
    expect(fixture.ids.calls, <String>['project']);
    expect(fixture.channel.calls, isEmpty);
    fixture.expectUnpublished(tester, project, 1);
    expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
    expect(shell(tester).task, isNull);
    expect(shell(tester).environment, isNull);
    expect(tester.widget<TextField>(titleField()).controller!.text, '   ');
    expect(tester.takeException(), isNull);
    await fixture.disposeApplication(tester);
  });

  testWidgets('cancel abandons the form without allocating identities', (
    tester,
  ) async {
    fixture.registerProvider();
    await fixture.mountApplication(tester);
    final Project project = await fixture.openProject(tester);
    await enterTitle(tester, 'Abandoned title');
    final submit = action(tester, 'Create Task');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    submit();
    await tester.pump();
    expect(find.text('Task title'), findsNothing);
    expect(actionButton('New Task'), findsOneWidget);
    fixture.expectUnpublished(tester, project, 1);
    expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
    expect(fixture.ids.calls, <String>['project']);
    expect(fixture.channel.calls, isEmpty);
    await tester.tap(find.text('New Task'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(titleField()).controller!.text, isEmpty);
    expect(tester.takeException(), isNull);
    await fixture.disposeApplication(tester);
  });

  testWidgets(
    'narrow mobile viewport supports editing, pending and ready states',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      fixture.registerProvider();
      await fixture.mountApplication(tester);
      final Project project = await fixture.openProject(tester);
      await enterTitle(
        tester,
        'A task title that wraps on a narrow mobile viewport',
      );
      await tester.ensureVisible(find.text('Create Task'));
      await tester.tap(find.text('Create Task'));
      await tester.pumpAndSettle();
      expect(find.text('Creating Task...'), findsOneWidget);
      expect(tester.takeException(), isNull);
      fixture.channel.succeed();
      await tester.pumpAndSettle();
      fixture.expectBrowserSelection(
        tester,
        shell(tester).task!,
        shell(tester).environment!,
      );
      expect(shell(tester).project, same(project));
      expect(
        fixture.runtime.store.tasksFor(project.id).single,
        same(shell(tester).task),
      );
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );
}
