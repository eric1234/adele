import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import 'backend_test_sdk.dart';
import 'remote_tool_fixture.dart';

Future<
  ({
    PluginCapabilityActivation backend,
    EnvironmentRuntime runtime,
    Session session,
  })
>
startIndependentProcessEnvironment(
  RemoteToolFixture remote, {
  required Directory source,
  required Directory primary,
  required Directory additional,
  required String onlyExecutable,
}) async {
  // Compile inside the app's package resolution scope, not in either workspace.
  final app = Directory('${remote.repository.path}/app');
  final parent = await Directory(
    '${app.path}/.dart_tool',
  ).create(recursive: true);
  final build = await parent.createTemp('independent-process-');
  addTearDown(() => build.delete(recursive: true));
  for (final name in [
    'prepared_environment_capability_support',
    'portable_git_environment',
  ]) {
    await File(
      '${app.path}/test/fixtures/$name.dart.txt',
    ).copy('${build.path}/$name.dart');
  }
  final artifact = File('${build.path}/environment.aot');
  await compileAotSnapshot(
    dartExecutable: backendTestSdk().dart,
    workingDirectory: remote.repository,
    entrypoint: '${build.absolute.path}/portable_git_environment.dart',
    artifact: artifact,
    stage: 'independent-process-environment',
  ).timeout(const Duration(minutes: 1));

  final roots = {
    'primary': await primary.resolveSymbolicLinks(),
    'additional': await additional.resolveSymbolicLinks(),
  };
  const contexts = {
    EnvironmentRole.primary: 'b',
    EnvironmentRole.additional: 'a',
  };
  final connection = await remote.host
      .startPlugin(
        pluginId: 'test.environment.only',
        artifactUri: artifact.uri,
        arguments: [
          jsonEncode({
            'roots': roots,
            'onlyExecutable': onlyExecutable,
            'exposures': [
              for (final id in contexts.values)
                AdeleCapabilityExposure(
                  providerId: 'test.environment.$id',
                  capabilityId: environmentProviderCapability.id.value,
                  capabilityMajorVersion:
                      environmentProviderCapability.majorVersion,
                  serviceId: environmentProviderServiceId,
                  displayName: id,
                  configurationContext: id,
                ).toMap(),
            ],
          }),
        ],
      )
      .timeout(remoteToolBound);
  addTearDown(connection.close);
  final backend = await PluginCapabilityActivation.registerAdvertised(
    connection: connection,
    registry: remote.capabilities,
  ).timeout(remoteToolBound);
  addTearDown(backend.close);

  final task = Task(
    id: TaskId('task'),
    projectId: ProjectId('project'),
    title: 'Independent workspaces',
  );
  final session = Session(
    id: SessionId('nonprimary-session'),
    taskId: task.id,
    strategyId: OrchestrationStrategyId('test.uninstalled-strategy'),
  );
  final store = InMemoryProductStore();
  store.publishRestoredProject(
    project: Project(id: task.projectId, sourceLocation: source.uri),
    tasks: [task],
    environments: [
      for (final entry in contexts.entries)
        Environment(
          id: EnvironmentId(entry.key.name),
          taskId: task.id,
          role: entry.key,
          providerId: ProviderId('test.environment.${entry.value}'),
          providerState: {'root': roots[entry.key.name]!},
        ),
    ],
    sessions: [session],
    authorities: [(session.id, EnvironmentId('additional'))],
    runRecords: const [],
  );
  final runtime = EnvironmentRuntime(
    store: store,
    registry: remote.capabilities,
    providerForBinding: (binding) => GeneratedEnvironmentProvider(
      providerId: binding.provider.id,
      service: EnvironmentProviderServiceClient(binding.requestChannel),
    ),
    retainEnvironment: store.replaceEnvironment,
  );
  return (backend: backend, runtime: runtime, session: session);
}
