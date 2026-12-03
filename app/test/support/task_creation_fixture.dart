import 'dart:async';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart'
    show modelProviderCapability;
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../tool/task_browser_frontend_compiler.dart';
import 'prepared_frontend_installations.dart';
import 'project_provider.dart';

Future<Directory> prepareTaskBrowserInstallation({
  required Directory repositoryRoot,
  required Directory artifacts,
}) async {
  final artifact = await File('${artifacts.path}/frontend.evc').writeAsBytes(
    await compileTaskBrowserFrontend(repositoryRoot: repositoryRoot),
  );
  final installations = await prepareFrontendInstallations(
    root: Directory('${artifacts.path}/installed'),
    artifacts: {'dev.adele.plugin.task-browser': artifact},
  );
  final catalog = await PreparedPluginCatalog.discover(installations.path);
  expect(catalog.issues, isEmpty);
  return installations;
}

final class TaskCreationFixture {
  TaskCreationFixture(this.installations) {
    runtime = NativeAdeleRuntime(ids: ids);
    final directory = Directory.systemTemp.createTempSync(
      'adele-task-project-',
    );
    source = (Directory('${directory.path}/Project Name')..createSync()).uri;
    final projectProvider = TestProjectProvider(runtime.registry);
    addTearDown(() async {
      await TestWidgetsFlutterBinding.instance.runAsync(() async {
        // A reopen may have replaced the original, already-closed runtime.
        if (runtime.plugins.state != ApplicationPluginState.closed) {
          await runtime.close();
        }
        await projectProvider.close();
        directory.deleteSync(recursive: true);
      });
    });
    final ExtensionRegistration selector = runtime.extensions.register(
      point: projectSelectorContributions,
      id: ExtensionId('dev.adele.test.task-project-selector'),
      value: ProjectSelectorContribution(
        displayName: 'Open Test Project...',
        projectProviderId: testProjectProviderId,
        selectProject: () async => source,
      ),
    );
    addTearDown(selector.close);
    addTearDown(() {
      expect(ids.calls, isNot(contains('session')));
      expect(runtime.store.session(SessionId('session-1')), isNull);
      expect(runtime.store.sessionAuthority(SessionId('session-1')), isNull);
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
    });
  }

  final Directory installations;
  final ids = TaskCreationIds();
  final channel = TaskEnvironmentChannel();
  final providerId = ProviderId('dev.adele.environment.task-test');
  late NativeAdeleRuntime runtime;
  late final Uri source;
  int runtimeCreations = 0;

  NativeAdeleRuntime createRuntime() {
    runtimeCreations++;
    return runtime;
  }

  Future<void> mountApplication(
    WidgetTester tester, {
    Future<void> Function(ApplicationPluginBootstrap)? afterBootstrap,
  }) async {
    await tester.runAsync(() async {
      final registered = runtime.extensions.changes.firstWhere(
        (_) => runtime.extensions.discover(taskBrowserContributions).isNotEmpty,
      );
      await tester.pumpWidget(
        AdeleApplication(
          createRuntime: createRuntime,
          bootstrapPlugins: (plugins) async {
            await plugins.start(installationRoot: installations.path);
            await afterBootstrap?.call(plugins);
          },
        ),
      );
      await registered.timeout(const Duration(seconds: 10));
    });
    await tester.pumpAndSettle();
  }

  CapabilityRegistration registerProvider() {
    final CapabilityRegistration registration = runtime.registry.register(
      provider: ProviderDescriptor(
        id: providerId,
        capability: environmentProviderCapability,
        pluginId: 'dev.adele.plugin.task-test',
        displayName: 'Test Environment',
        serviceId: environmentProviderServiceId,
      ),
      endpoint: AdeleRequestChannelEndpoint(
        channel: channel,
        serviceId: environmentProviderServiceId,
        isAvailable: () => true,
      ),
    );
    addTearDown(registration.close);
    return registration;
  }

  void expectBrowserSelection(
    WidgetTester tester,
    Task task,
    Environment environment,
  ) {
    expect(shell(tester).task, same(task));
    expect(shell(tester).environment, same(environment));
    expect(shell(tester).sessionContent, isNull);
    expect(find.text(task.title), findsWidgets);
    expect(find.text('Environment: ${environment.id}'), findsOneWidget);
    expect(find.textContaining(environment.providerId.value), findsOneWidget);
    expect(runtime.store.sessionsForTask(task.id), isEmpty);
  }

  Future<Project> openProject(WidgetTester tester) async {
    expect(find.text('No Project is open'), findsOneWidget);
    expect(find.text('New Task'), findsNothing);
    expect(ids.calls, isEmpty);
    expect(channel.calls, isEmpty);
    await tester.tap(find.text('Open Test Project...'));
    await tester.pumpAndSettle();
    final Project project = shell(tester).project!;
    expect(project.id, ProjectId('project-1'));
    expect(project.sourceLocation, source);
    expect(runtime.store.project(project.id), same(project));
    expect(
      File.fromUri(
        source.resolve(TestProjectProvider.databaseRelativePath),
      ).existsSync(),
      isTrue,
    );
    expect(find.text('Task Browser'), findsOneWidget);
    expect(shell(tester).task, isNull);
    expect(shell(tester).environment, isNull);
    expect(
      find.text('No Tasks yet. Create a Task to get started.'),
      findsOneWidget,
    );
    expect(ids.calls, <String>['project']);
    return project;
  }

  Future<void> disposeApplication(WidgetTester tester) async {
    // Prepared bootstrap owns real async resources, including shutdown streams.
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await runtime.close();
    });
    expect(runtime.plugins.state, ApplicationPluginState.closed);
    expect(tester.takeException(), isNull);
  }

  void expectUnpublished(WidgetTester tester, Project project, int attempt) {
    expect(shell(tester).project, same(project));
    expect(runtime.store.project(project.id), same(project));
    expect(runtime.store.task(TaskId('task-$attempt')), isNull);
    expect(
      runtime.store.environment(EnvironmentId('environment-$attempt')),
      isNull,
    );
    expect(
      runtime.store.primaryEnvironmentFor(TaskId('task-$attempt')),
      isNull,
    );
    expect(
      runtime.lifecycle.environmentRuntime.currentMaterialization(
        EnvironmentId('environment-$attempt'),
      ),
      isNull,
    );
  }
}

AdeleShell shell(WidgetTester tester) =>
    tester.widget<AdeleShell>(find.byType(AdeleShell));

VoidCallback action(WidgetTester tester, String label) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, label))
    .onPressed!;

Finder actionButton(String label) => find.widgetWithText(
  label == 'New Task' ? ElevatedButton : TextButton,
  label,
);

Finder titleField() => find.descendant(
  of: find
      .ancestor(of: find.text('Task title'), matching: find.byType(Card))
      .first,
  matching: find.byType(TextField),
);

Future<void> enterTitle(WidgetTester tester, String title) async {
  if (find.text('Back to Tasks').evaluate().isNotEmpty) {
    await tester.tap(find.text('Back to Tasks'));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.text('New Task'));
  await tester.pumpAndSettle();
  await tester.enterText(titleField(), title);
  await tester.pumpAndSettle();
}

final class TaskCreationIds implements ProductIdSource {
  final List<String> calls = <String>[];
  int _tasks = 0;
  int _environments = 0;

  @override
  ProjectId nextProjectId() {
    calls.add('project');
    return ProjectId('project-1');
  }

  @override
  TaskId nextTaskId() {
    calls.add('task');
    return TaskId('task-${++_tasks}');
  }

  @override
  EnvironmentId nextEnvironmentId() {
    calls.add('environment');
    return EnvironmentId('environment-${++_environments}');
  }

  @override
  SessionId nextSessionId() {
    calls.add('session');
    throw StateError('Task creation must not allocate a Session');
  }
}

final class TaskEnvironmentChannel implements AdeleRequestChannel {
  static const Map<String, Object?> providerState = <String, Object?>{
    'transport': 'established',
    'fixture': 'task-creation',
  };
  final List<
    ({String method, Map<String, Object?> payload, Completer<Object?> result})
  >
  calls = [];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) {
    expect(method, environmentProviderServiceEstablishId);
    final Completer<Object?> result = Completer<Object?>();
    calls.add((method: method, payload: payload, result: result));
    return result.future;
  }

  void succeed([int index = 0]) => calls[index].result.complete(
    <String, Object?>{'providerState': providerState, 'initialState': null},
  );
}
