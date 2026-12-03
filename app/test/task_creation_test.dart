import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/project_provider.dart';
import 'support/task_creation_fixture.dart';

void main() {
  late Directory artifacts;
  late Directory installations;
  late TaskCreationFixture fixture;

  setUpAll(() async {
    artifacts = await Directory.systemTemp.createTemp('adele-task-browser-');
    installations = await prepareTaskBrowserInstallation(
      repositoryRoot: Directory.current.parent,
      artifacts: artifacts,
    );
  });
  tearDownAll(() => artifacts.delete(recursive: true));
  setUp(() => fixture = TaskCreationFixture(installations));

  testWidgets('creates one canonical Task through generated establishment', (
    tester,
  ) async {
    fixture.registerProvider();
    await fixture.mountApplication(tester);
    final Project project = await fixture.openProject(tester);
    // No deployment defines: an independently registered provider is sufficient.
    expect(fixture.runtime.plugins.state, ApplicationPluginState.ready);
    expect(actionButton('New Task'), findsOneWidget);
    expect(
      find.textContaining('Task Environment support is unavailable'),
      findsNothing,
    );
    await enterTitle(tester, '  Establish a Task  ');
    await tester.tap(find.text('Create Task'));
    await tester.pump();

    expect(fixture.ids.calls, <String>['project', 'task', 'environment']);
    fixture.expectUnpublished(tester, project, 1);
    expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
    expect(shell(tester).task, isNull);
    expect(shell(tester).environment, isNull);
    final request = fixture.channel.calls.single;
    expect(request.method, environmentProviderServiceEstablishId);
    expect(request.payload, <String, Object?>{
      'context': <String, Object?>{
        'projectId': project.id.value,
        'projectSourceLocation': fixture.source.toString(),
        'taskId': 'task-1',
        'taskTitle': 'Establish a Task',
        'environmentId': 'environment-1',
        'environmentRole': 'primary',
        'providerId': fixture.providerId.value,
        'providerStateInitialized': false,
        'providerState': <String, Object?>{},
      },
    });
    fixture.channel.succeed();
    await tester.pumpAndSettle();

    final Task task = shell(tester).task!;
    final Environment environment = shell(tester).environment!;
    expect(task.id, TaskId('task-1'));
    expect(task.projectId, project.id);
    expect(task.title, 'Establish a Task');
    expect(environment.id, EnvironmentId('environment-1'));
    expect(environment.taskId, task.id);
    expect(environment.role, EnvironmentRole.primary);
    expect(environment.providerId, fixture.providerId);
    expect(environment.providerState, TaskEnvironmentChannel.providerState);
    expect(fixture.runtime.store.tasksFor(project.id), hasLength(1));
    expect(fixture.runtime.store.tasksFor(project.id).single, same(task));
    expect(fixture.runtime.store.task(task.id), same(task));
    expect(
      fixture.runtime.store.environment(environment.id),
      same(environment),
    );
    expect(
      fixture.runtime.store.primaryEnvironmentFor(task.id),
      same(environment),
    );
    final EnvironmentMaterialization materialization = fixture
        .runtime
        .lifecycle
        .environmentRuntime
        .currentMaterialization(environment.id)!;
    expect(materialization.environment, same(environment));
    expect(materialization.provider, isA<GeneratedEnvironmentProvider>());
    expect(materialization.validateBinding, returnsNormally);
    fixture.expectBrowserSelection(tester, task, environment);
    expect(find.text('No Task selected'), findsNothing);
    expect(find.text('Task title'), findsNothing);

    await tester.pumpWidget(
      AdeleApplication(createRuntime: fixture.createRuntime),
    );
    await tester.pumpAndSettle();
    expect(fixture.runtimeCreations, 1);
    expect(shell(tester).project, same(project));
    expect(shell(tester).task, same(task));
    expect(shell(tester).environment, same(environment));
    expect(fixture.ids.calls, <String>['project', 'task', 'environment']);
    expect(fixture.channel.calls, hasLength(1));
    expect(tester.takeException(), isNull);
    await fixture.disposeApplication(tester);
  });

  testWidgets('reopened Tasks remain unselected until explicitly browsed', (
    tester,
  ) async {
    fixture.registerProvider();
    final project = await fixture.runtime.lifecycle.openProject(
      sourceLocation: fixture.source,
      provider: fixture.runtime.lifecycle.resolveProjectProvider(
        testProjectProviderId,
      ),
    );
    final creating = fixture.runtime.lifecycle.createTask(
      projectId: project.id,
      title: 'Retained Task',
    );
    fixture.channel.succeed();
    final created = await creating;
    await fixture.runtime.close();

    fixture.runtime = NativeAdeleRuntime(ids: fixture.ids);
    final projectProvider = TestProjectProvider(fixture.runtime.registry);
    addTearDown(projectProvider.close);
    final selector = fixture.runtime.extensions.register(
      point: projectSelectorContributions,
      id: ExtensionId('dev.adele.test.reopened-project-selector'),
      value: ProjectSelectorContribution(
        displayName: 'Reopen Project',
        projectProviderId: projectProvider.providerId,
        selectProject: () async => fixture.source,
      ),
    );
    addTearDown(selector.close);
    await fixture.mountApplication(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reopen Project'));
    await tester.pumpAndSettle();

    expect(shell(tester).project!.id, project.id);
    expect(fixture.runtime.store.task(created.task.id)!.title, 'Retained Task');
    expect(
      fixture.runtime.store.environment(created.environment.id)!.providerState,
      created.environment.providerState,
    );
    expect(
      fixture.runtime.lifecycle.environmentRuntime.currentMaterialization(
        created.environment.id,
      ),
      isNull,
    );
    expect(shell(tester).task, isNull);
    expect(shell(tester).environment, isNull);
    expect(find.text('Retained Task'), findsOneWidget);
    expect(find.text('New Task'), findsOneWidget);
    expect(fixture.ids.calls, ['project', 'task', 'environment']);
    expect(fixture.channel.calls, hasLength(1));
    await tester.tap(find.widgetWithText(ListTile, 'Retained Task'));
    await tester.pumpAndSettle();
    fixture.expectBrowserSelection(
      tester,
      fixture.runtime.store.task(created.task.id)!,
      fixture.runtime.store.environment(created.environment.id)!,
    );
    expect(
      fixture.runtime.lifecycle.environmentRuntime.currentMaterialization(
        created.environment.id,
      ),
      isNull,
    );
    expect(fixture.ids.calls, ['project', 'task', 'environment']);
    expect(fixture.channel.calls, hasLength(1));
    await fixture.disposeApplication(tester);
  });

  for (final (pending, restoreBeforeSettlement) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
      'ambiguous browsers revoke retained controls${pending ? ' during establishment' : ''}${restoreBeforeSettlement ? ' and refresh a new view' : ''}',
      (tester) async {
        fixture.registerProvider();
        await fixture.mountApplication(tester);
        final project = await fixture.openProject(tester);
        await enterTitle(tester, 'Retired presentation');
        final submit = action(tester, 'Create Task');
        if (pending) {
          submit();
          await tester.pump();
          expect(fixture.channel.calls, hasLength(1));
        }
        var substituteCalls = 0;
        final duplicate = fixture.runtime.extensions.register(
          point: taskBrowserContributions,
          id: ExtensionId('dev.adele.test.duplicate-browser'),
          value: TaskBrowserContribution(
            displayName: 'Duplicate browser',
            createPresentation: (_) {
              substituteCalls++;
              return const Text('Must not substitute a browser');
            },
          ),
        );
        addTearDown(duplicate.close);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Task Browser is ambiguous'),
          findsOneWidget,
        );
        expect(find.text('New Task'), findsNothing);
        submit();
        await tester.pump();
        if (pending) {
          if (restoreBeforeSettlement) {
            await duplicate.close();
            await tester.pumpAndSettle();
            expect(find.text('Task Browser'), findsOneWidget);
            expect(
              find.widgetWithText(ListTile, 'Retired presentation'),
              findsNothing,
            );
          }
          fixture.channel.succeed();
          await tester.pumpAndSettle();
          if (restoreBeforeSettlement) {
            expect(
              find.widgetWithText(ListTile, 'Retired presentation'),
              findsOneWidget,
            );
          }
        }
        expect(substituteCalls, 0);
        expect(shell(tester).project, same(project));
        expect(shell(tester).task, isNull);
        expect(shell(tester).environment, isNull);
        expect(
          fixture.runtime.store.tasksFor(project.id),
          hasLength(pending ? 1 : 0),
        );
        expect(fixture.channel.calls, hasLength(pending ? 1 : 0));
        expect(
          fixture.ids.calls,
          pending ? ['project', 'task', 'environment'] : ['project'],
        );
        await duplicate.close();
        await tester.pumpAndSettle();
        expect(find.text('Task Browser'), findsOneWidget);
        expect(find.text('Task title'), findsNothing);
        expect(shell(tester).task, isNull);
        submit();
        await tester.pump();
        expect(fixture.channel.calls, hasLength(pending ? 1 : 0));
        expect(tester.takeException(), isNull);
        await fixture.disposeApplication(tester);
      },
    );
  }

  testWidgets(
    'pending submission disables controls and rejects retained callbacks',
    (tester) async {
      fixture.registerProvider();
      await fixture.mountApplication(tester);
      final Project project = await fixture.openProject(tester);
      await enterTitle(tester, 'Only one');
      final submit = action(tester, 'Create Task');
      final cancel = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
          .onPressed!;
      await tester.tap(find.text('Create Task'));
      submit();
      await tester.pump();
      submit();
      cancel();
      await tester.tap(find.text('Create Task'));
      await tester.pump();

      expect(fixture.ids.calls, <String>['project', 'task', 'environment']);
      expect(fixture.channel.calls, hasLength(1));
      fixture.expectUnpublished(tester, project, 1);
      expect(find.text('Creating Task...'), findsOneWidget);
      expect(actionButton('Create Task'), findsNothing);
      expect(actionButton('Cancel'), findsNothing);
      final TextField field = tester.widget<TextField>(titleField());
      expect(field.enabled, isFalse);
      field.onSubmitted?.call('Duplicate from retained keyboard callback');
      expect(field.controller!.text, 'Only one');
      fixture.channel.succeed();
      await tester.pumpAndSettle();
      submit();
      await tester.pump();
      expect(fixture.runtime.store.tasksFor(project.id), hasLength(1));
      expect(shell(tester).task!.title, 'Only one');
      expect(fixture.channel.calls, hasLength(1));
      expect(fixture.ids.calls, <String>['project', 'task', 'environment']);
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets('failure preserves Project and title for a successful retry', (
    tester,
  ) async {
    fixture.registerProvider();
    await fixture.mountApplication(tester);
    final Project project = await fixture.openProject(tester);
    await enterTitle(tester, '  Retry this title  ');
    await tester.tap(find.text('Create Task'));
    await tester.pump();
    fixture.channel.calls.single.result.completeError(
      StateError('establishment failed'),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Task Browser action could not be completed.'),
      findsOneWidget,
    );
    expect(find.textContaining('establishment failed'), findsNothing);
    expect(find.text('Creating Task...'), findsNothing);
    fixture.expectUnpublished(tester, project, 1);
    expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
    expect(shell(tester).task, isNull);
    expect(shell(tester).environment, isNull);
    expect(
      tester.widget<TextField>(titleField()).controller!.text,
      '  Retry this title  ',
    );
    expect(actionButton('Create Task'), findsOneWidget);

    await tester.showKeyboard(titleField());
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(
      find.text('Task Browser action could not be completed.'),
      findsNothing,
    );
    expect(fixture.channel.calls, hasLength(2));
    fixture.channel.succeed(1);
    await tester.pumpAndSettle();
    final Task task = shell(tester).task!;
    final Environment environment = shell(tester).environment!;
    expect(task.id, TaskId('task-2'));
    expect(task.title, 'Retry this title');
    expect(environment.id, EnvironmentId('environment-2'));
    expect(fixture.runtime.store.tasksFor(project.id).single, same(task));
    expect(
      fixture.runtime.store.environment(environment.id),
      same(environment),
    );
    fixture.expectUnpublished(tester, project, 1);
    expect(fixture.ids.calls, <String>[
      'project',
      'task',
      'environment',
      'task',
      'environment',
    ]);
    fixture.expectBrowserSelection(tester, task, environment);
    expect(find.text('Task title'), findsNothing);
    expect(tester.takeException(), isNull);
    await fixture.disposeApplication(tester);
  });

  testWidgets(
    'later failure preserves the previously presented Task and Environment',
    (tester) async {
      fixture.registerProvider();
      await fixture.mountApplication(tester);
      final Project project = await fixture.openProject(tester);
      await enterTitle(tester, 'First Task');
      await tester.tap(find.text('Create Task'));
      await tester.pump();
      fixture.channel.succeed();
      await tester.pumpAndSettle();
      final Task task = shell(tester).task!;
      final Environment environment = shell(tester).environment!;
      await enterTitle(tester, 'Second Task');
      await tester.tap(find.text('Create Task'));
      await tester.pump();
      expect(shell(tester).task, same(task));
      expect(shell(tester).environment, same(environment));
      fixture.channel.calls.last.result.completeError(
        StateError('second establishment failed'),
      );
      await tester.pumpAndSettle();
      fixture.expectUnpublished(tester, project, 2);
      expect(fixture.runtime.store.tasksFor(project.id).single, same(task));
      expect(
        fixture.runtime.store.environment(environment.id),
        same(environment),
      );
      expect(shell(tester).task, same(task));
      expect(shell(tester).environment, same(environment));
      fixture.expectBrowserSelection(tester, task, environment);
      expect(
        find.text('Task Browser action could not be completed.'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(titleField()).controller!.text,
        'Second Task',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(shell(tester).task, same(task));
      expect(shell(tester).environment, same(environment));
      expect(
        find.text('Task Browser action could not be completed.'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );

  for (final bool exit in <bool>[false, true]) {
    for (final bool succeeds in <bool>[false, true]) {
      testWidgets(
        'late ${succeeds ? 'success' : 'error'} after ${exit ? 'exit' : 'disposal'} does not present a Task',
        (tester) async {
          final CapabilityRegistration registration = fixture
              .registerProvider();
          await fixture.mountApplication(tester);
          final Project project = await fixture.openProject(tester);
          await enterTitle(tester, 'Too late');
          final submit = action(tester, 'Create Task');
          final cancel = tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
              .onPressed!;
          // Keep native exit observers, settlement, and cleanup in one scope.
          await tester.runAsync(() async {
            await tester.tap(find.text('Create Task'));
            await tester.pump();
            expect(fixture.channel.calls, hasLength(1));
            Future<AppExitResponse>? exiting;
            bool exitCompleted = false;
            if (exit) {
              exiting = tester.binding.handleRequestAppExit().then((response) {
                exitCompleted = true;
                return response;
              });
            } else {
              await tester.pumpWidget(const SizedBox.shrink());
            }
            submit();
            cancel();
            await tester.pumpAndSettle();
            // Closing blocks presentation immediately but must drain establishment
            // before retiring runtime-owned resources.
            expect(exitCompleted, isFalse);
            expect(fixture.runtime.plugins.state, ApplicationPluginState.ready);
            expect(registration.isClosed, isFalse);
            expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
            expect(
              fixture.runtime.store.environment(EnvironmentId('environment-1')),
              isNull,
            );
            expect(fixture.ids.calls, <String>[
              'project',
              'task',
              'environment',
            ]);
            expect(fixture.channel.calls, hasLength(1));
            if (exit) {
              expect(shell(tester).project, same(project));
              expect(shell(tester).task, isNull);
              expect(shell(tester).environment, isNull);
              expect(titleField(), findsOneWidget);
            } else {
              expect(find.byType(AdeleShell), findsNothing);
            }
            expect(
              find.text('Task Browser action could not be completed.'),
              findsNothing,
            );
            // Retirement before commit admission rejects even a successful result.
            await registration.close();
            if (succeeds) {
              fixture.channel.succeed();
            } else {
              fixture.channel.calls.single.result.completeError(
                StateError('late establishment failed'),
              );
            }
            await tester.pumpAndSettle();
            if (exiting != null) {
              await exiting.timeout(const Duration(seconds: 10));
            } else if (fixture.runtime.plugins.state !=
                ApplicationPluginState.closed) {
              await fixture.runtime.plugins.changes
                  .firstWhere((state) => state == ApplicationPluginState.closed)
                  .timeout(const Duration(seconds: 10));
            }
            if (exiting != null) {
              expect(await exiting, AppExitResponse.exit);
              expect(exitCompleted, isTrue);
            }
            expect(
              fixture.runtime.plugins.state,
              ApplicationPluginState.closed,
            );
            submit();
            await tester.pump();

            expect(fixture.runtime.store.project(project.id), same(project));
            expect(fixture.ids.calls, <String>[
              'project',
              'task',
              'environment',
            ]);
            expect(fixture.channel.calls, hasLength(1));
            expect(fixture.runtime.store.tasksFor(project.id), isEmpty);
            expect(
              fixture.runtime.store.environment(EnvironmentId('environment-1')),
              isNull,
            );
            expect(
              fixture.runtime.lifecycle.environmentRuntime
                  .currentMaterialization(EnvironmentId('environment-1')),
              isNull,
            );
            if (exit) {
              expect(shell(tester).project, same(project));
              expect(shell(tester).task, isNull);
              expect(shell(tester).environment, isNull);
            } else {
              expect(find.byType(AdeleShell), findsNothing);
            }
            expect(find.text('Environment: environment-1'), findsNothing);
            expect(
              find.text('Task Browser action could not be completed.'),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            await fixture.runtime.close();
            expect(
              fixture.runtime.plugins.state,
              ApplicationPluginState.closed,
            );
            expect(tester.takeException(), isNull);
          });
        },
      );
    }
  }

  testWidgets(
    'empty backend composition opens Project but cannot establish a Task',
    (tester) async {
      await fixture.mountApplication(tester);
      final Project project = await fixture.openProject(tester);
      expect(fixture.runtime.plugins.state, ApplicationPluginState.ready);
      expect(
        fixture.runtime.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      await enterTitle(tester, 'No provider');
      await tester.tap(find.text('Create Task'));
      await tester.pumpAndSettle();
      expect(
        find.text('Task Browser action could not be completed.'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(titleField()).controller!.text,
        'No provider',
      );
      fixture.expectUnpublished(tester, project, 1);
      expect(fixture.ids.calls, <String>['project']);
      expect(fixture.channel.calls, isEmpty);
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets(
    'backend startup error opens Project but cannot establish a Task',
    (tester) async {
      await fixture.mountApplication(
        tester,
        afterBootstrap: (ApplicationPluginBootstrap plugins) async {
          expect(plugins, same(fixture.runtime.plugins));
          throw StateError('backend startup failed');
        },
      );
      final Project project = await fixture.openProject(tester);
      await enterTitle(tester, 'Failed startup');
      await tester.tap(find.text('Create Task'));
      await tester.pumpAndSettle();
      expect(
        find.text('Task Browser action could not be completed.'),
        findsOneWidget,
      );
      fixture.expectUnpublished(tester, project, 1);
      expect(fixture.ids.calls, <String>['project']);
      expect(fixture.channel.calls, isEmpty);
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );

  testWidgets(
    'asynchronous fake activation enables Task creation without remounting',
    (tester) async {
      final Completer<void> startup = Completer<void>();
      int bootstraps = 0;
      await fixture.mountApplication(
        tester,
        afterBootstrap: (ApplicationPluginBootstrap plugins) async {
          bootstraps++;
          expect(plugins.registry, same(fixture.runtime.registry));
          await startup.future;
          fixture.registerProvider();
        },
      );
      final Project project = await fixture.openProject(tester);
      await enterTitle(tester, 'Activated asynchronously');
      startup.complete();
      await tester.pumpAndSettle();
      expect(fixture.runtimeCreations, 1);
      expect(bootstraps, 1);
      expect(shell(tester).project, same(project));
      expect(actionButton('New Task'), findsOneWidget);
      expect(
        find.textContaining('Task Environment support is unavailable'),
        findsNothing,
      );
      await tester.tap(find.text('Create Task'));
      await tester.pump();
      fixture.channel.succeed();
      await tester.pumpAndSettle();
      fixture.expectBrowserSelection(
        tester,
        shell(tester).task!,
        shell(tester).environment!,
      );
      expect(
        fixture.runtime.store.tasksFor(project.id).single,
        same(shell(tester).task),
      );
      expect(fixture.ids.calls, <String>['project', 'task', 'environment']);
      expect(tester.takeException(), isNull);
      await fixture.disposeApplication(tester);
    },
  );
}
