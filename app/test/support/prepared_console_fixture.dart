import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_console_host.dart';
import 'package:adele_desktop/terminal/environment_terminal_owner.dart';
import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';

import 'test_console_controller.dart';

final _providerId = ProviderId('test.console-environment');

Future<void> nextEventTurn() => Future<void>.delayed(Duration.zero);

final class PreparedConsoleFixture {
  PreparedConsoleFixture({int presentationLimit = 4}) {
    task = Task(id: TaskId('task'), projectId: project.id, title: 'Fixture');
    primary = Environment(
      id: EnvironmentId('primary'),
      taskId: task.id,
      role: EnvironmentRole.primary,
      providerId: _providerId,
      providerState: const {},
    );
    additional = Environment(
      id: EnvironmentId('additional'),
      taskId: task.id,
      role: EnvironmentRole.additional,
      providerId: _providerId,
      providerState: const {},
    );
    Session session(String name) => Session(
      id: SessionId(name),
      taskId: task.id,
      strategyId: OrchestrationStrategyId('test.strategy'),
    );
    sessionA = session('a');
    sessionB = session('b');
    sessionPrimary = session('primary-session');
    store.publishRestoredProject(
      project: project,
      tasks: [task],
      environments: [primary, additional],
      sessions: [sessionA, sessionB, sessionPrimary],
      authorities: [
        (sessionA.id, additional.id),
        (sessionB.id, additional.id),
        (sessionPrimary.id, primary.id),
      ],
      runRecords: [],
    );
    capabilities.register(
      provider: ProviderDescriptor(
        id: _providerId,
        pluginId: 'test.provider',
        displayName: 'Fixture',
        capability: environmentProviderCapability,
        serviceId: environmentProviderServiceId,
      ),
      endpoint: provider,
    );
    final environmentRuntime = EnvironmentRuntime(
      store: store,
      registry: capabilities,
      providerForBinding: (binding) => binding.endpointAs<_Provider>(),
      retainEnvironment: store.replaceEnvironment,
    );
    terminals = EnvironmentTerminalCoordinator(
      environmentRuntime: environmentRuntime,
      cleanupTimeout: const Duration(milliseconds: 100),
    );
    controller = testConsoleController(
      extensions,
      cleanupTimeout: const Duration(milliseconds: 200),
      presentationLimit: presentationLimit,
    );
    host = FixtureConsoleHost(
      store: store,
      terminals: terminals,
      extensions: extensions,
      controller: controller,
    );
    frontends = ApplicationFrontendBootstrap(
      extensions: extensions,
      consoleHost: host,
    );
  }

  final store = InMemoryProductStore();
  final extensions = ExtensionRegistry();
  final capabilities = CapabilityRegistry();
  final provider = _Provider();
  final project = Project(
    id: ProjectId('project'),
    sourceLocation: Uri.parse('file:///fixture'),
  );
  late final Task task;
  late final Environment primary;
  late final Environment additional;
  late final Session sessionA;
  late final Session sessionB;
  late final Session sessionPrimary;
  late final EnvironmentTerminalCoordinator terminals;
  late final FixtureConsoleHost host;
  late final ConsoleController controller;
  late final ApplicationFrontendBootstrap frontends;

  List<EnvironmentTerminalOwner> get owners =>
      terminals.forEnvironment(additional.id);
  Future<void> createTerminal() async {
    controller.setSession(sessionA);
    controller.setVisible(true);
    await controller.invoke(
      controller.actions.singleWhere((action) => action.id == 'new-terminal'),
    );
    await nextEventTurn();
  }

  Future<void> close() async {
    await controller.close();
    await frontends.close();
    await terminals.close();
    controller.dispose();
  }
}

final class FixtureConsoleHost extends PreparedConsoleHost {
  FixtureConsoleHost({
    required super.store,
    required super.terminals,
    required super.extensions,
    required super.controller,
  });

  bool environmentAvailable = true;

  @override
  Environment? environmentForSession(Session session) =>
      environmentAvailable ? super.environmentForSession(session) : null;
}

final class _Provider
    implements
        EnvironmentProvider,
        EnvironmentTerminalProvider,
        CapabilityEndpoint {
  @override
  ProviderId get providerId => _providerId;
  @override
  String get serviceId => environmentProviderServiceId;
  @override
  bool get isAvailable => true;
  int restores = 0;
  final requests = <(EnvironmentId, EnvironmentTerminalRequest)>[];
  final events = <String, StreamController<EnvironmentTerminalEvent>>{};
  final closes = <String>[];
  final writes = <(String, String)>[];
  Completer<void>? cleanup;
  Completer<void>? openGate;

  @override
  Future<EnvironmentProviderResult> restore(
    LocalEnvironment environment,
  ) async {
    restores++;
    return EnvironmentProviderResult(providerState: const {});
  }

  @override
  Stream<EnvironmentTerminalEvent> openTerminal(
    EnvironmentId id,
    EnvironmentTerminalRequest request,
  ) {
    requests.add((id, request));
    final handle = 'resource-${requests.length}';
    late StreamController<EnvironmentTerminalEvent> stream;
    stream = StreamController(
      sync: true,
      onListen: () async {
        await openGate?.future;
        stream.add(
          EnvironmentTerminalEvent(
            kind: EnvironmentTerminalEventKind.opened,
            opened: EnvironmentTerminalOpened(
              handle: handle,
              dimensions: request.dimensions,
            ),
            output: null,
            completed: null,
          ),
        );
      },
    );
    events[handle] = stream;
    return stream.stream;
  }

  void output(String handle, String text) => events[handle]!.add(
    EnvironmentTerminalEvent(
      kind: EnvironmentTerminalEventKind.output,
      opened: null,
      output: text,
      completed: null,
    ),
  );

  void complete(String handle, {int exitCode = 0}) => events[handle]!.add(
    EnvironmentTerminalEvent(
      kind: EnvironmentTerminalEventKind.completed,
      opened: null,
      output: null,
      completed: EnvironmentTerminalCompleted(
        termination: EnvironmentTerminalTermination.exited,
        exitCode: exitCode,
      ),
    ),
  );

  @override
  Future<void> closeTerminal(EnvironmentId id, String handle) async {
    closes.add(handle);
    await cleanup?.future;
  }

  @override
  Future<void> writeTerminal(
    EnvironmentId id,
    String handle,
    String text,
  ) async => writes.add((handle, text));
  @override
  Future<void> resizeTerminal(
    EnvironmentId id,
    String handle,
    EnvironmentTerminalDimensions dimensions,
  ) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
