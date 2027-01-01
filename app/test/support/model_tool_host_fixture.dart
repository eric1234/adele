import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

Future<ModelToolHostFixture> createModelToolHostFixture({
  ModelToolHostProvider? selectedProvider,
  int identity = 1,
  bool restoredAdditional = false,
  bool generated = false,
}) async {
  final ProviderId providerId = ProviderId('dev.adele.environment.host-test');
  final ModelToolHostProvider provider =
      selectedProvider ?? ModelToolHostProvider(providerId);
  final CapabilityRegistry registry = CapabilityRegistry();
  final ModelToolHostEndpoint endpoint = ModelToolHostEndpoint(provider);
  final CapabilityRegistration registration = registry.register(
    provider: ProviderDescriptor(
      id: providerId,
      capability: environmentProviderCapability,
      pluginId: 'dev.adele.plugin.host-test',
      displayName: 'Host Test',
      serviceId: environmentProviderServiceId,
    ),
    endpoint: endpoint,
  );
  addTearDown(registration.close);
  final ExtensionRegistry extensions = ExtensionRegistry();
  final ExtensionRegistration strategyActivation = ChatStrategyPlugin()
      .activate(extensions);
  addTearDown(strategyActivation.close);
  final InMemoryProductStore store = InMemoryProductStore();
  final ProductLifecycleCoordinator lifecycle = ProductLifecycleCoordinator(
    store: store,
    registry: registry,
    extensions: extensions,
    ids: _Ids(identity),
    providerForBinding: (binding) {
      final selected = binding.endpointAs<ModelToolHostEndpoint>().provider;
      return generated
          ? GeneratedEnvironmentProvider(
              providerId: selected.providerId,
              service: EnvironmentProviderServiceAdapter(selected),
            )
          : selected;
    },
  );
  final source = Uri.parse('file:///source');
  final Session session;
  final EnvironmentId environmentId;
  if (restoredAdditional) {
    final task = Task(
      id: TaskId('task'),
      projectId: ProjectId('project'),
      title: 'Host tools',
    );
    session = Session(
      id: SessionId('restored'),
      taskId: task.id,
      strategyId: chatStrategyId,
    );
    environmentId = EnvironmentId('additional');
    store.publishRestoredProject(
      project: Project(id: task.projectId, sourceLocation: source),
      tasks: [task],
      environments: [
        for (final role in [
          EnvironmentRole.primary,
          EnvironmentRole.additional,
        ])
          Environment(
            id: EnvironmentId(role.name),
            taskId: task.id,
            role: role,
            providerId: providerId,
            providerState: const {'ready': true},
          ),
      ],
      sessions: [session],
      authorities: [(session.id, environmentId)],
      runRecords: const [],
    );
  } else {
    final project = lifecycle.createProject(source);
    final created = await lifecycle.createTask(
      projectId: project.id,
      title: 'Host tools',
      providerId: providerId,
    );
    session = lifecycle.createSession(
      taskId: created.task.id,
      strategyId: chatStrategyId,
    );
    environmentId = created.environment.id;
  }
  return ModelToolHostFixture(
    session.id,
    environmentId,
    lifecycle,
    extensions,
    provider,
    endpoint,
    registration,
    registry,
    providerId,
  );
}

final class ModelToolHostFixture {
  const ModelToolHostFixture(
    this.sessionId,
    this.environmentId,
    this.lifecycle,
    this.extensions,
    this.provider,
    this.endpoint,
    this.registration,
    this.registry,
    this.providerId,
  );

  final SessionId sessionId;
  final EnvironmentId environmentId;
  final ProductLifecycleCoordinator lifecycle;
  final ExtensionRegistry extensions;
  EnvironmentRuntime get runtime => lifecycle.environmentRuntime;
  final ModelToolHostProvider provider;
  final ModelToolHostEndpoint endpoint;
  final CapabilityRegistration registration;
  final CapabilityRegistry registry;
  final ProviderId providerId;
}

final class ModelToolHostEndpoint implements CapabilityEndpoint {
  ModelToolHostEndpoint(this.provider);

  final ModelToolHostProvider provider;
  bool available = true;
  void Function()? onValidate;

  @override
  bool get isAvailable {
    onValidate?.call();
    return available;
  }

  @override
  String get serviceId => environmentProviderServiceId;
}

class ModelToolHostProvider implements EnvironmentProvider {
  ModelToolHostProvider(
    this.providerId, {
    this.sourceText = 'authorized source',
  });

  @override
  final ProviderId providerId;
  final String sourceText;
  final List<EnvironmentId> fileEnvironmentIds = <EnvironmentId>[];
  final List<EnvironmentId> directoryEnvironmentIds = <EnvironmentId>[];
  final List<EnvironmentId> processEnvironmentIds = <EnvironmentId>[];
  final processRequests = <EnvironmentForegroundProcessRequest>[];
  Stream<EnvironmentProcessEvent>? processStream;
  final List<({EnvironmentId environmentId, String relativePath, String text})>
  creations =
      <({EnvironmentId environmentId, String relativePath, String text})>[];
  final List<
    ({
      EnvironmentId environmentId,
      String relativePath,
      String replacementText,
      String expectedRevision,
    })
  >
  replacements =
      <
        ({
          EnvironmentId environmentId,
          String relativePath,
          String replacementText,
          String expectedRevision,
        })
      >[];
  final List<
    ({
      EnvironmentId environmentId,
      String relativePath,
      String expectedRevision,
    })
  >
  deletions =
      <
        ({
          EnvironmentId environmentId,
          String relativePath,
          String expectedRevision,
        })
      >[];
  int restoreCount = 0;

  List<EnvironmentId> get environmentIds => fileEnvironmentIds;

  @override
  Future<EnvironmentProviderResult> establish(
    LocalEnvironment environment,
  ) async => EnvironmentProviderResult(
    providerState: <String, Object?>{'ready': true},
  );

  @override
  Future<EnvironmentProviderResult> restore(
    LocalEnvironment environment,
  ) async {
    restoreCount++;
    return EnvironmentProviderResult(providerState: environment.providerState!);
  }

  @override
  Future<EnvironmentTextFile> readFile(
    EnvironmentId environmentId,
    String relativePath,
  ) async {
    fileEnvironmentIds.add(environmentId);
    return EnvironmentTextFile(
      relativePath: relativePath,
      text: sourceText,
      sizeBytes: sourceText.length,
      revision: 'fixture-revision',
    );
  }

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String text,
  ) async {
    creations.add((
      environmentId: environmentId,
      relativePath: relativePath,
      text: text,
    ));
    return EnvironmentTextFileCreation(revision: 'creation-revision');
  }

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) async {
    replacements.add((
      environmentId: environmentId,
      relativePath: relativePath,
      replacementText: replacementText,
      expectedRevision: expectedRevision,
    ));
    return const EnvironmentTextFileReplacement(
      revision: 'replacement-revision',
    );
  }

  @override
  Future<void> deleteExistingTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String expectedRevision,
  ) async {
    deletions.add((
      environmentId: environmentId,
      relativePath: relativePath,
      expectedRevision: expectedRevision,
    ));
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(
    EnvironmentId environmentId,
    String relativePath,
  ) async {
    directoryEnvironmentIds.add(environmentId);
    return EnvironmentDirectoryListing(
      relativePath: relativePath,
      entries: const <EnvironmentDirectoryEntry>[],
    );
  }

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentId environmentId,
    EnvironmentForegroundProcessRequest request,
  ) {
    processEnvironmentIds.add(environmentId);
    processRequests.add(request);
    return processStream ??
        Stream<EnvironmentProcessEvent>.value(
          EnvironmentProcessEvent(
            kind: EnvironmentProcessEventKind.completed,
            output: null,
            completed: EnvironmentProcessCompleted(
              termination: EnvironmentProcessTermination.exited,
              exitCode: 0,
              stdoutTruncated: false,
              stderrTruncated: false,
            ),
          ),
        );
  }
}

class ModelToolSearchProvider extends ModelToolHostProvider
    implements EnvironmentSearchProvider {
  ModelToolSearchProvider()
    : super(ProviderId('dev.adele.environment.host-test'));

  static const changed = EnvironmentFailure(
    code: environmentSearchProfileChangedCode,
    message: 'Search changed.',
    details: {},
  );

  EnvironmentSearchProfile profile = EnvironmentSearchProfile(
    profileId: 'first',
    engine: 'fixture',
    version: '1',
  );
  Future<EnvironmentSearchProfile>? description;
  final describing = Completer<void>();
  final descriptions = <EnvironmentId>[];
  final environments = <EnvironmentId>[];
  final requests = <Object>[];
  void Function()? beforeReturn;
  late Stream<EnvironmentFileDiscoveryResult> files;
  late Stream<EnvironmentContentSearchResult> content;

  @override
  Future<EnvironmentSearchProfile> describeSearch(EnvironmentId environmentId) {
    descriptions.add(environmentId);
    if (!describing.isCompleted) describing.complete();
    return description ?? Future.value(profile);
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  ) {
    environments.add(environmentId);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) throw changed;
    beforeReturn?.call();
    return files;
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  ) {
    environments.add(environmentId);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) throw changed;
    beforeReturn?.call();
    return content;
  }
}

final class ModelToolScopedSearchProvider extends ModelToolSearchProvider
    implements
        EnvironmentScopedFileDiscoveryProvider,
        EnvironmentExternalContentSearchProvider {
  late Stream<EnvironmentScopedFileDiscoveryResult> scoped;
  late Stream<EnvironmentExternalContentSearchResult> external;

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    EnvironmentId id,
    EnvironmentScopedFileDiscoveryRequest request,
  ) {
    environments.add(id);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) {
      throw ModelToolSearchProvider.changed;
    }
    beforeReturn?.call();
    return scoped;
  }

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    EnvironmentId id,
    EnvironmentExternalContentSearchRequest request,
  ) {
    environments.add(id);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) {
      throw ModelToolSearchProvider.changed;
    }
    beforeReturn?.call();
    return external;
  }
}

final class _Ids implements ProductIdSource {
  const _Ids(this.identity);
  final int identity;

  @override
  EnvironmentId nextEnvironmentId() => EnvironmentId('environment-$identity');

  @override
  ProjectId nextProjectId() => ProjectId('project-1');

  @override
  SessionId nextSessionId() => SessionId('session-$identity');

  @override
  TaskId nextTaskId() => TaskId('task-1');
}
