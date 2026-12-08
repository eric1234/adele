import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'execution_evidence.dart';
import 'presentation_preference_key.dart';
import 'project_database.dart';
import 'resource_cleanup.dart';

part 'session_presentation_preferences.dart';

typedef EnvironmentProviderForBinding =
    EnvironmentProvider Function(ProviderBinding binding);

/// Historical retention classification, never a live Run state or interruption.
enum RecoveredRunStatus { terminal, interrupted }

/// Application-owned, immutable evidence loaded on Project opening.
///
/// An interrupted record preserves the last observed state in [activity], but
/// carries no execution, approval, or continuation authority.
final class RecoveredRunEvidence {
  const RecoveredRunEvidence._({
    required this.session,
    required this.activity,
    required this.terminalRecord,
  });

  final Session session;
  final RunActivitySnapshot activity;
  final RunRecord? terminalRecord;

  RunId get runId => activity.runId;
  RecoveredRunStatus get status => terminalRecord == null
      ? RecoveredRunStatus.interrupted
      : RecoveredRunStatus.terminal;
}

/// Trusted host capture of an exact provider registration's backend origin.
/// This is never supplied by a provider result or transported to a plugin.
final class EnvironmentEstablishmentOwner {
  const EnvironmentEstablishmentOwner({
    required this.pluginId,
    required this.validate,
  });

  final PluginId pluginId;
  final void Function() validate;
}

abstract interface class ProductIdSource {
  ProjectId nextProjectId();

  TaskId nextTaskId();

  EnvironmentId nextEnvironmentId();

  SessionId nextSessionId();
}

final class MonotonicProductIdSource implements ProductIdSource {
  MonotonicProductIdSource({String? seed})
    : _seed = seed ?? DateTime.now().microsecondsSinceEpoch.toString();

  final String _seed;
  int _nextProject = 1;
  int _nextTask = 1;
  int _nextEnvironment = 1;
  int _nextSession = 1;

  @override
  ProjectId nextProjectId() => ProjectId('project-$_seed-${_nextProject++}');

  @override
  TaskId nextTaskId() => TaskId('task-$_seed-${_nextTask++}');

  @override
  EnvironmentId nextEnvironmentId() =>
      EnvironmentId('environment-$_seed-${_nextEnvironment++}');

  @override
  SessionId nextSessionId() => SessionId('session-$_seed-${_nextSession++}');
}

final class InMemoryProductStore {
  final Map<ProjectId, Project> _projects = <ProjectId, Project>{};
  final Map<TaskId, Task> _tasks = <TaskId, Task>{};
  final Map<EnvironmentId, Environment> _environments =
      <EnvironmentId, Environment>{};
  final Map<
    SessionId,
    ({Session session, SessionEnvironmentAuthority authority})
  >
  _sessions =
      <SessionId, ({Session session, SessionEnvironmentAuthority authority})>{};
  final Map<RunId, RunRecord> _runRecords = <RunId, RunRecord>{};

  Project? project(ProjectId id) => _projects[id];

  Task? task(TaskId id) => _tasks[id];

  Environment? environment(EnvironmentId id) => _environments[id];

  Session? session(SessionId id) => _sessions[id]?.session;

  RunRecord? runRecord(RunId id) => _runRecords[id];

  /// An immutable snapshot with no chronological ordering guarantee.
  List<RunRecord> runsForSession(SessionId sessionId) =>
      List<RunRecord>.unmodifiable(
        _runRecords.values.where((record) => record.sessionId == sessionId),
      );

  void publishTerminalRun(RunRecord record) {
    _validateTerminalRun(record);
    _runRecords[record.id] = record;
  }

  void _validateTerminalRun(RunRecord record) {
    if (!_sessions.containsKey(record.sessionId)) {
      throw StateError('Session ${record.sessionId} is not published.');
    }
    if (_runRecords.containsKey(record.id)) {
      throw StateError('Run ${record.id} is already published.');
    }
  }

  SessionEnvironmentAuthority? sessionAuthority(SessionId id) =>
      _sessions[id]?.authority;

  Environment? primaryEnvironmentFor(TaskId taskId) {
    for (final Environment environment in _environments.values) {
      if (environment.taskId == taskId &&
          environment.role == EnvironmentRole.primary) {
        return environment;
      }
    }
    return null;
  }

  List<Task> tasksFor(ProjectId projectId) => List<Task>.unmodifiable(
    _tasks.values.where((Task task) => task.projectId == projectId),
  );

  /// A detached immutable snapshot, without a chronological ordering guarantee.
  List<Session> sessionsForTask(TaskId taskId) => List<Session>.unmodifiable(
    _sessions.values
        .map((entry) => entry.session)
        .where((session) => session.taskId == taskId),
  );

  void publishProject(Project project) {
    if (_projects.containsKey(project.id)) {
      throw StateError('Project ${project.id} is already published.');
    }
    _projects[project.id] = project;
  }

  void publishTaskWithPrimaryEnvironment(Task task, Environment environment) {
    _validateTaskWithPrimaryEnvironment(task, environment);
    _tasks[task.id] = task;
    _environments[environment.id] = environment;
  }

  void _validateTaskWithPrimaryEnvironment(Task task, Environment environment) {
    if (!_projects.containsKey(task.projectId)) {
      throw StateError('Project ${task.projectId} is not published.');
    }
    if (environment.taskId != task.id ||
        environment.role != EnvironmentRole.primary ||
        environment.providerState == null) {
      throw StateError(
        'A published Task requires its finalized primary Environment.',
      );
    }
    if (_tasks.containsKey(task.id)) {
      throw StateError('Task ${task.id} is already published.');
    }
    if (_environments.containsKey(environment.id)) {
      throw StateError('Environment ${environment.id} is already published.');
    }
    if (primaryEnvironmentFor(task.id) != null) {
      throw StateError('Task ${task.id} already has a primary Environment.');
    }
  }

  /// Publishes a restored semantic graph only after all values/relationships and
  /// conflicts have been validated. Loading does not grant live provider access.
  void publishRestoredProject({
    required Project project,
    required Iterable<Task> tasks,
    required Iterable<Environment> environments,
    required Iterable<Session> sessions,
    required Iterable<(SessionId, EnvironmentId)> authorities,
    required Iterable<RunRecord> runRecords,
  }) {
    if (_projects.containsKey(project.id)) {
      throw StateError('Project ${project.id} is already published.');
    }
    final restoredTasks = <TaskId, Task>{};
    final restoredEnvironments = <EnvironmentId, Environment>{};
    final primaryTasks = <TaskId>{};
    for (final task in tasks) {
      if (task.projectId != project.id ||
          _tasks.containsKey(task.id) ||
          restoredTasks.containsKey(task.id)) {
        throw StateError('Invalid or conflicting restored Task ${task.id}.');
      }
      restoredTasks[task.id] = task;
    }
    for (final environment in environments) {
      if (!restoredTasks.containsKey(environment.taskId) ||
          environment.providerState == null ||
          _environments.containsKey(environment.id) ||
          restoredEnvironments.containsKey(environment.id)) {
        throw StateError(
          'Invalid or conflicting restored Environment ${environment.id}.',
        );
      }
      if (environment.role == EnvironmentRole.primary &&
          !primaryTasks.add(environment.taskId)) {
        throw StateError(
          'Task ${environment.taskId} has multiple primary Environments.',
        );
      }
      restoredEnvironments[environment.id] = environment;
    }
    if (primaryTasks.length != restoredTasks.length) {
      throw StateError('Every restored Task requires one primary Environment.');
    }
    final restoredSessions = <SessionId, Session>{};
    for (final session in sessions) {
      if (!restoredTasks.containsKey(session.taskId) ||
          _sessions.containsKey(session.id) ||
          restoredSessions.containsKey(session.id)) {
        throw StateError(
          'Invalid or conflicting restored Session ${session.id}.',
        );
      }
      restoredSessions[session.id] = session;
    }
    final restoredAuthorities = <SessionId, EnvironmentId>{};
    for (final (sessionId, environmentId) in authorities) {
      final session = restoredSessions[sessionId];
      final environment = restoredEnvironments[environmentId];
      if (session == null ||
          environment == null ||
          session.taskId != environment.taskId ||
          restoredAuthorities.containsKey(sessionId)) {
        throw StateError(
          'Invalid or conflicting restored authority $sessionId.',
        );
      }
      restoredAuthorities[sessionId] = environmentId;
    }
    if (restoredAuthorities.length != restoredSessions.length) {
      throw StateError(
        'Every restored Session requires one Environment authority.',
      );
    }
    final restoredRuns = <RunId, RunRecord>{};
    for (final record in runRecords) {
      if (!restoredSessions.containsKey(record.sessionId) ||
          _runRecords.containsKey(record.id) ||
          restoredRuns.containsKey(record.id)) {
        throw StateError('Invalid or conflicting restored Run ${record.id}.');
      }
      restoredRuns[record.id] = record;
    }
    _projects[project.id] = project;
    _tasks.addAll(restoredTasks);
    _environments.addAll(restoredEnvironments);
    for (final session in restoredSessions.values) {
      _publishSession(
        session,
        restoredEnvironments[restoredAuthorities[session.id]]!,
      );
    }
    _runRecords.addAll(restoredRuns);
  }

  Environment _requireSessionEnvironment({
    required TaskId taskId,
    EnvironmentId? environmentId,
  }) {
    final Task? task = _tasks[taskId];
    if (task == null) {
      throw StateError('Task $taskId is not published.');
    }
    final Environment? environment = environmentId == null
        ? primaryEnvironmentFor(task.id)
        : _environments[environmentId];
    if (environment == null) {
      throw StateError(
        environmentId == null
            ? 'Task $taskId does not have a primary Environment.'
            : 'Environment $environmentId is not published.',
      );
    }
    if (environment.taskId != task.id) {
      throw StateError(
        'Environment ${environment.id} does not belong to Task ${task.id}.',
      );
    }
    return environment;
  }

  void _publishSession(Session session, Environment environment) {
    // A single publication keeps canonical identity and authority inseparable.
    _sessions[session.id] = (
      session: session,
      authority: SessionEnvironmentAuthority._(
        sessionId: session.id,
        taskId: session.taskId,
        environmentId: environment.id,
      ),
    );
  }

  SessionEnvironmentAuthority requireSessionAuthority(SessionId sessionId) {
    final SessionEnvironmentAuthority? authority = sessionAuthority(sessionId);
    if (authority == null) {
      throw StateError(
        'Session $sessionId does not have Environment authority.',
      );
    }
    return authority;
  }

  void replaceEnvironment(Environment environment) {
    _validateEnvironmentReplacement(environment);
    _environments[environment.id] = environment;
  }

  void _validateEnvironmentReplacement(Environment environment) {
    final Environment? current = _environments[environment.id];
    if (current == null) {
      throw StateError('Environment ${environment.id} is not published.');
    }
    if (environment.taskId != current.taskId ||
        environment.role != current.role ||
        environment.providerId != current.providerId ||
        environment.providerState == null) {
      throw StateError(
        'A restored Environment must preserve its durable authority.',
      );
    }
  }
}

final class SessionEnvironmentAuthority {
  const SessionEnvironmentAuthority._({
    required this.sessionId,
    required this.taskId,
    required this.environmentId,
  });

  final SessionId sessionId;
  final TaskId taskId;
  final EnvironmentId environmentId;
}

/// Captures canonical Session authority synchronously, before provider work.
final class CapturedSessionEnvironment {
  factory CapturedSessionEnvironment({
    required Session session,
    required EnvironmentRuntime environmentRuntime,
  }) {
    final store = environmentRuntime.store;
    if (!identical(store.session(session.id), session)) {
      throw ArgumentError('Environment access requires the canonical Session.');
    }
    final authority = store.requireSessionAuthority(session.id);
    final task = store.task(session.taskId);
    final environment = store.environment(authority.environmentId);
    if (task == null ||
        store.project(task.projectId) == null ||
        authority.sessionId != session.id ||
        authority.taskId != task.id ||
        environment == null ||
        environment.taskId != task.id) {
      throw StateError('Session Environment graph is not canonical.');
    }
    return CapturedSessionEnvironment._(
      session,
      environment,
      environmentRuntime,
    );
  }

  CapturedSessionEnvironment._(this.session, this.environment, this._runtime);

  final Session session;
  final Environment environment;
  final EnvironmentRuntime _runtime;
  Future<EnvironmentMaterialization>? _materialization;

  /// Rechecks the captured canonical association without selecting a provider.
  void validate() {
    final store = _runtime.store;
    final authority = store.sessionAuthority(session.id);
    final task = store.task(session.taskId);
    final current = store.environment(environment.id);
    if (!identical(store.session(session.id), session) ||
        authority == null ||
        authority.sessionId != session.id ||
        authority.taskId != session.taskId ||
        authority.environmentId != environment.id ||
        task == null ||
        store.project(task.projectId) == null ||
        current == null ||
        current.taskId != environment.taskId ||
        current.role != environment.role ||
        current.providerId != environment.providerId) {
      throw StateError(
        'The captured Session Environment is no longer canonical.',
      );
    }
  }

  Future<EnvironmentMaterialization> materialize() async {
    // Never retry this capture, including after a failed first materialization.
    final materialization = await (_materialization ??= _runtime.materialize(
      environment.id,
    ));
    final current = materialization.environment;
    if (current.id != environment.id ||
        current.taskId != environment.taskId ||
        current.role != environment.role ||
        current.providerId != environment.providerId) {
      throw StateError('Materialization changed the captured Environment.');
    }
    materialization.validateBinding();
    return materialization;
  }
}

final class ResolvedEnvironmentProvider {
  const ResolvedEnvironmentProvider({
    required this.binding,
    required this.provider,
  });

  final ProviderBinding binding;
  final EnvironmentProvider provider;
}

final class EnvironmentMaterialization {
  const EnvironmentMaterialization._({
    required this.environment,
    required this.binding,
    required this.provider,
  });

  final Environment environment;
  final ProviderBinding binding;
  final EnvironmentProvider provider;

  ProviderDescriptor get providerDescriptor => binding.provider;

  void validateBinding() {
    binding.endpointAs<CapabilityEndpoint>();
  }
}

final class EnvironmentRuntime {
  EnvironmentRuntime({
    required this.store,
    required CapabilityRegistry registry,
    required EnvironmentProviderForBinding providerForBinding,
    required void Function(Environment) retainEnvironment,
  }) : _registry = registry,
       _providerForBinding = providerForBinding,
       _retainEnvironment = retainEnvironment;

  final InMemoryProductStore store;
  final CapabilityRegistry _registry;
  final EnvironmentProviderForBinding _providerForBinding;
  final void Function(Environment) _retainEnvironment;
  final Map<EnvironmentId, EnvironmentMaterialization> _materializations =
      <EnvironmentId, EnvironmentMaterialization>{};
  final Map<EnvironmentId, Future<EnvironmentMaterialization>> _restorations =
      <EnvironmentId, Future<EnvironmentMaterialization>>{};

  EnvironmentMaterialization? currentMaterialization(EnvironmentId id) =>
      _materializations[id];

  ResolvedEnvironmentProvider resolveProvider({ProviderId? providerId}) {
    final ProviderBinding binding = _registry.resolve(
      environmentProviderCapability,
      providerId: providerId,
    );
    final EnvironmentProvider provider = _providerForBinding(binding);
    if (provider.providerId != binding.provider.id) {
      throw StateError('The Environment provider adapter changed identity.');
    }
    return ResolvedEnvironmentProvider(binding: binding, provider: provider);
  }

  Future<EnvironmentMaterialization> materialize(EnvironmentId id) async {
    final EnvironmentMaterialization? current = _materializations[id];
    if (current != null) {
      try {
        current.validateBinding();
        return current;
      } on ProviderUnavailable catch (error) {
        if (!error.stale) rethrow;
      }
    }
    final Future<EnvironmentMaterialization>? restoring = _restorations[id];
    if (restoring != null) return restoring;
    final Future<EnvironmentMaterialization> started = _restore(id);
    _restorations[id] = started;
    try {
      return await started;
    } finally {
      if (identical(_restorations[id], started)) {
        _restorations.remove(id);
      }
    }
  }

  Future<EnvironmentMaterialization> _restore(EnvironmentId id) async {
    final Environment? durable = store.environment(id);
    if (durable == null) {
      throw StateError('Environment $id is not published.');
    }
    final Task? task = store.task(durable.taskId);
    if (task == null) {
      throw StateError('Task ${durable.taskId} is not published.');
    }
    final Project? project = store.project(task.projectId);
    if (project == null) {
      throw StateError('Project ${task.projectId} is not published.');
    }
    final ResolvedEnvironmentProvider resolved = resolveProvider(
      providerId: durable.providerId,
    );
    final EnvironmentProviderResult result = await resolved.provider.restore(
      LocalEnvironment(project: project, task: task, value: durable),
    );
    if (result.initialState != null) {
      throw StateError(
        'Initial plugin state is only valid during establishment.',
      );
    }
    final Environment restored = Environment(
      id: durable.id,
      taskId: durable.taskId,
      role: durable.role,
      providerId: durable.providerId,
      providerState: result.providerState,
    );
    final EnvironmentMaterialization materialization = _materialization(
      restored,
      resolved,
    );
    // Retain semantic progress before checking executable readiness. A retiring
    // binding must not roll a successfully committed provider snapshot back.
    _retainEnvironment(restored);
    _materializations[id] = materialization;
    materialization.validateBinding();
    return materialization;
  }

  EnvironmentMaterialization _materialization(
    Environment environment,
    ResolvedEnvironmentProvider resolved,
  ) {
    if (environment.providerState == null) {
      throw StateError('A materialized Environment requires provider state.');
    }
    if (environment.providerId != resolved.binding.provider.id ||
        environment.providerId != resolved.provider.providerId) {
      throw StateError(
        'Environment ${environment.id} targets another provider.',
      );
    }
    final EnvironmentMaterialization materialization =
        EnvironmentMaterialization._(
          environment: environment,
          binding: resolved.binding,
          provider: resolved.provider,
        );
    return materialization;
  }
}

final class TaskCreationResult {
  const TaskCreationResult({required this.task, required this.environment});

  final Task task;
  final Environment environment;
}

final class ProductLifecycleCoordinator {
  ProductLifecycleCoordinator({
    required this.store,
    required CapabilityRegistry registry,
    required ExtensionRegistry extensions,
    required ProductIdSource ids,
    required EnvironmentProviderForBinding providerForBinding,
    this.captureEstablishmentOwner,
  }) : strategyResolver = OrchestrationStrategyResolver(extensions),
       _registry = registry,
       _ids = ids {
    environmentRuntime = EnvironmentRuntime(
      store: store,
      registry: registry,
      providerForBinding: providerForBinding,
      retainEnvironment: _retainEnvironment,
    );
  }

  factory ProductLifecycleCoordinator.generated({
    required InMemoryProductStore store,
    required CapabilityRegistry registry,
    required ExtensionRegistry extensions,
    ProductIdSource? ids,
    EnvironmentEstablishmentOwner? Function(ProviderBinding)?
    captureEstablishmentOwner,
  }) => ProductLifecycleCoordinator(
    store: store,
    registry: registry,
    extensions: extensions,
    ids: ids ?? MonotonicProductIdSource(),
    providerForBinding: _generatedProviderForBinding,
    captureEstablishmentOwner: captureEstablishmentOwner,
  );

  final InMemoryProductStore store;
  late final EnvironmentRuntime environmentRuntime;
  late final presentationPreferences = SessionPresentationPreferences._(this);
  final OrchestrationStrategyResolver strategyResolver;
  final ProductIdSource _ids;
  final CapabilityRegistry _registry;
  final EnvironmentEstablishmentOwner? Function(ProviderBinding)?
  captureEstablishmentOwner;
  // Membership records durable ownership; createProject never enters this map.
  final Map<ProjectId, ProjectDatabase> _projectDatabases = {};
  final Map<ProjectId, ProjectDatabase> _temporaryProjectDatabases = {};
  final Map<RunId, RunActivitySnapshot> _runActivities = {};
  final Map<RunId, RecoveredRunEvidence> _recoveredRuns = {};
  final Map<RunId, SessionId> _checkpointSessions = {};
  final Map<SessionId, int> _sessionExecutions = {};
  final Set<Future<Project>> _projectOpens = {};
  Future<void>? _closing;

  /// Immutable terminal evidence, without executable bindings or authority.
  RunActivitySnapshot? runActivity(RunId runId) => _runActivities[runId];

  /// Only committed evidence restored by a fresh Project open. Null means no
  /// generic evidence was restored, not proof that execution never started.
  RecoveredRunEvidence? recoveredRun(RunId runId) => _recoveredRuns[runId];

  /// No cross-Run chronology or live execution enumeration is implied.
  List<RecoveredRunEvidence> recoveredRunsForSession(SessionId sessionId) =>
      List<RecoveredRunEvidence>.unmodifiable(
        _recoveredRuns.values.where((entry) => entry.session.id == sessionId),
      );

  List<RunActivitySnapshot> runActivitiesForSession(SessionId sessionId) =>
      List<RunActivitySnapshot>.unmodifiable(
        _runActivities.values.where(
          (activity) => activity.sessionId == sessionId,
        ),
      );

  ProviderBinding resolveProjectProvider(ProviderId providerId) {
    _requireOpen();
    final binding = _registry.resolve(
      projectProviderCapability,
      providerId: providerId,
    );
    _validateProjectProvider(binding);
    return binding;
  }

  void _validateProjectProvider(ProviderBinding binding) {
    binding.endpointAs<CapabilityEndpoint>();
    if (binding.provider.capability != projectProviderCapability ||
        binding.provider.serviceId != projectProviderServiceId ||
        !binding.isSameRegistration(
          _registry.resolve(
            projectProviderCapability,
            providerId: binding.provider.id,
          ),
        )) {
      throw ArgumentError('Project provider must belong to this lifecycle.');
    }
  }

  /// Opens the durable semantic graph through one captured Project provider.
  /// Environment providers are not consulted; selection validation is host-owned.
  Future<Project> openProject({
    required Uri sourceLocation,
    required ProviderBinding provider,
    void Function()? validateSelection,
  }) {
    _requireOpen();
    final opening = _openProject(sourceLocation, provider, validateSelection);
    _projectOpens.add(opening);
    opening.then(
      (_) => _projectOpens.remove(opening),
      onError: (Object _, StackTrace _) => _projectOpens.remove(opening),
    );
    return opening;
  }

  Future<Project> _openProject(
    Uri sourceLocation,
    ProviderBinding provider,
    void Function()? validateSelection,
  ) async {
    _validateProjectProvider(provider);
    validateSelection?.call();
    final backing = await ProjectProviderServiceClient(
      provider.requestChannel,
    ).prepareSource(sourceLocation);
    _requireOpen();
    _validateProjectProvider(provider);
    validateSelection?.call();
    if (backing.sourceLocation != sourceLocation) {
      throw StateError('Project backing must retain the selected source.');
    }
    // Immutable backing is accepted only after both exact bindings settle live.
    // SQLite work and publication are synchronous: no generation can interleave.
    final database = ProjectDatabase.open(backing);
    try {
      final project = database.openProject(
        sourceLocation: backing.sourceLocation,
        nextProjectId: _ids.nextProjectId,
      );
      final current = store.project(project.id);
      if (current != null) {
        if (_projectDatabases[project.id]?.path != database.path ||
            current.sourceLocation != project.sourceLocation) {
          throw StateError('This Project identity is already open elsewhere.');
        }
        database.close();
        return current;
      }
      final graph = database.loadProductGraph();
      final evidence = database.loadExecutionRestoreSet(graph.runRecords);
      final sessions = {
        for (final session in graph.sessions) session.id: session,
      };
      final records = {
        for (final record in graph.runRecords) record.id: record,
      };
      final recovered = <RunId, RecoveredRunEvidence>{};
      for (final activity in [...evidence.terminal, ...evidence.unsealed]) {
        final session = sessions[activity.sessionId];
        if (session == null ||
            store.runRecord(activity.runId) != null ||
            _runActivities.containsKey(activity.runId) ||
            _checkpointSessions.containsKey(activity.runId) ||
            _recoveredRuns.containsKey(activity.runId) ||
            recovered.containsKey(activity.runId)) {
          throw StateError(
            'Invalid or conflicting restored Run activity ${activity.runId}.',
          );
        }
        recovered[activity.runId] = RecoveredRunEvidence._(
          session: session,
          activity: activity,
          terminalRecord: records[activity.runId],
        );
      }
      // Both restore sets are validated before either is published. These final
      // synchronous mutations cannot interleave with another lifecycle operation.
      store.publishRestoredProject(
        project: project,
        tasks: graph.tasks,
        environments: graph.environments,
        sessions: graph.sessions,
        authorities: graph.authorities,
        runRecords: graph.runRecords,
      );
      for (final activity in evidence.terminal) {
        _runActivities[activity.runId] = activity;
      }
      _recoveredRuns.addAll(recovered);
      _projectDatabases[project.id] = database;
      return project;
    } on Object {
      database.close();
      rethrow;
    }
  }

  void _requireOpen() {
    if (_closing != null) throw StateError('Product lifecycle is closing.');
  }

  void _retainEnvironment(Environment environment) {
    _requireOpen();
    store._validateEnvironmentReplacement(environment);
    final task = store.task(environment.taskId)!;
    (_projectDatabases[task.projectId] ??
            _temporaryProjectDatabases[task.projectId])
        ?.updateEnvironmentState(environment);
    store.replaceEnvironment(environment);
  }

  /// A terminal record and its public evidence commit as one durable unit before
  /// live publication. Explicitly volatile Projects retain both only in memory.
  void retainTerminalRun(RunRecord record, RunActivitySnapshot activity) {
    _requireOpen();
    store._validateTerminalRun(record);
    validateTerminalRunActivity(record, activity);
    if (_runActivities.containsKey(record.id)) {
      throw StateError('Run activity ${record.id} is already published.');
    }
    if (_recoveredRuns.containsKey(record.id) ||
        (_checkpointSessions.containsKey(record.id) &&
            _checkpointSessions[record.id] != record.sessionId)) {
      throw StateError('Run ${record.id} is not this live Session execution.');
    }
    databaseForSession(record.sessionId)?.insertTerminalRun(record, activity);
    store.publishTerminalRun(record);
    _runActivities[record.id] = activity;
    _checkpointSessions.remove(record.id);
  }

  /// Mandatory core execution checkpoint, independent of UI observation.
  /// Returning acknowledges a committed transaction only for durable Projects;
  /// explicitly volatile Projects do not acquire durable or temporary backing.
  void checkpointRunActivity(Session session, RunActivitySnapshot activity) {
    validateSessionInput(session);
    if (activity.sessionId != session.id ||
        store.runRecord(activity.runId) != null ||
        _recoveredRuns.containsKey(activity.runId) ||
        (_checkpointSessions.containsKey(activity.runId) &&
            _checkpointSessions[activity.runId] != session.id)) {
      throw StateError('Run activity does not belong to this live Session.');
    }
    final database = databaseForSession(session.id);
    if (database == null) {
      validatePartialRunActivity(activity);
    } else {
      database.checkpointRunActivity(activity);
    }
    _checkpointSessions[activity.runId] = session.id;
  }

  /// Resolves semantic Session scope without resolving a strategy or Environment.
  /// Durable-only access returns null for an explicitly volatile Project, never
  /// missing or closed storage. Opt-in temporary storage shares the same schema
  /// and lifetime but does not change the Project's durability.
  ProjectDatabase? databaseForSession(
    SessionId sessionId, {
    ProjectStorageAccessMode accessMode = ProjectStorageAccessMode.durable,
  }) {
    _requireOpen();
    final session = store.session(sessionId);
    if (session == null) {
      throw StateError('Session $sessionId is not published.');
    }
    final task = store.task(session.taskId);
    final project = task == null ? null : store.project(task.projectId);
    if (project == null) {
      throw StateError(
        'The Session does not belong to a published Project graph.',
      );
    }
    return _databaseForProject(project, accessMode);
  }

  /// Resolves published Environment scope without Session or provider authority.
  ProjectDatabase? databaseForEnvironment(
    EnvironmentId environmentId, {
    ProjectStorageAccessMode accessMode = ProjectStorageAccessMode.durable,
  }) {
    _requireOpen();
    final environment = store.environment(environmentId);
    if (environment == null || environment.providerState == null) {
      throw StateError('Environment $environmentId is not published.');
    }
    final task = store.task(environment.taskId);
    final project = task == null ? null : store.project(task.projectId);
    if (project == null) {
      throw StateError(
        'The Environment does not belong to a published Project graph.',
      );
    }
    return _databaseForProject(project, accessMode);
  }

  /// Returns only an already-open backing, without creating temporary storage.
  ProjectDatabase? existingDatabaseForProject(Project project) {
    _requireOpen();
    if (!identical(store.project(project.id), project)) {
      throw ArgumentError('Existing backing requires the canonical Project.');
    }
    return _projectDatabases[project.id] ??
        _temporaryProjectDatabases[project.id];
  }

  ProjectDatabase? _databaseForProject(
    Project project,
    ProjectStorageAccessMode accessMode,
  ) {
    final durable = _projectDatabases[project.id];
    if (durable != null || accessMode == ProjectStorageAccessMode.durable) {
      return durable;
    }
    return _temporaryProjectDatabases.putIfAbsent(project.id, () {
      final tasks = store.tasksFor(project.id);
      final taskIds = tasks.map((task) => task.id).toSet();
      final sessions = [
        for (final task in tasks) ...store.sessionsForTask(task.id),
      ];
      return ProjectDatabase.openTemporary(
        project: project,
        tasks: tasks,
        environments: store._environments.values.where(
          (environment) => taskIds.contains(environment.taskId),
        ),
        sessions: sessions,
        authorities: [
          for (final session in sessions)
            (
              session.id,
              store.requireSessionAuthority(session.id).environmentId,
            ),
        ],
      );
    });
  }

  /// Stops admission immediately, drains accepted provider calls, then releases
  /// owned databases. Open failures remain with callers, not shutdown cleanup.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    presentationPreferences._close();
    await Future.wait([
      for (final opening in _projectOpens.toList())
        opening.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    ]);
    await closeResources([
      for (final database in _projectDatabases.values)
        () async => database.close(),
      for (final database in _temporaryProjectDatabases.values)
        () async => database.close(),
    ]);
    _projectDatabases.clear();
    _temporaryProjectDatabases.clear();
  }

  /// Explicitly volatile construction for development and deterministic fixtures.
  Project createProject(Uri sourceLocation) {
    _requireOpen();
    final Project project = Project(
      id: _ids.nextProjectId(),
      sourceLocation: sourceLocation,
    );
    store.publishProject(project);
    return project;
  }

  Session createSession({
    required TaskId taskId,
    required OrchestrationStrategyId strategyId,
    EnvironmentId? environmentId,
    ResolvedOrchestrationStrategy? resolvedStrategy,
  }) {
    _requireOpen();
    final task = store.task(taskId);
    if (task == null) {
      throw StateError('Task $taskId is not published.');
    }
    final ResolvedOrchestrationStrategy strategy =
        resolvedStrategy ?? strategyResolver.resolve(strategyId);
    validateResolvedStrategy(strategyId, strategy);
    final Environment environment = store._requireSessionEnvironment(
      taskId: taskId,
      environmentId: environmentId,
    );
    final Session session = Session(
      id: _ids.nextSessionId(),
      taskId: taskId,
      strategyId: strategyId,
    );
    validateResolvedStrategy(strategyId, strategy);
    if (store.session(session.id) != null) {
      throw StateError('Session ${session.id} is already published.');
    }
    (_projectDatabases[task.projectId] ??
            _temporaryProjectDatabases[task.projectId])
        ?.insertSessionWithAuthority(session, environment.id);
    store._publishSession(session, environment);
    return session;
  }

  ResolvedOrchestrationStrategy resolveSessionStrategy(SessionId sessionId) {
    final Session? session = store.session(sessionId);
    if (session == null) {
      throw StateError('Session $sessionId is not published.');
    }
    return strategyResolver.resolve(session.strategyId);
  }

  /// Validates input authority without resolving a strategy, opening storage, or
  /// materializing an Environment. Retained semantic records alone are not live
  /// authority after this lifecycle starts closing.
  void validateSessionInput(Session session) {
    _requireOpen();
    if (!identical(store.session(session.id), session)) {
      throw ArgumentError('Session input requires the canonical Session.');
    }
    final task = store.task(session.taskId);
    final authority = store.sessionAuthority(session.id);
    if (task == null ||
        store.project(task.projectId) == null ||
        authority == null ||
        authority.sessionId != session.id ||
        authority.taskId != task.id) {
      throw StateError('Session input requires a published Project graph.');
    }
  }

  /// Observes existing orchestration ownership, including materialization and
  /// retired-backend waiting Runs. This does not schedule or start execution.
  bool hasSessionExecution(Session session) {
    validateSessionInput(session);
    return _sessionExecutions.containsKey(session.id);
  }

  /// Called only by the native Run owner; the release follows its drained close,
  /// not plugin retirement or the lifetime of a presentation.
  void Function() retainSessionExecution(Session session) {
    validateSessionInput(session);
    _sessionExecutions.update(
      session.id,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    var released = false;
    return () {
      if (released) return;
      released = true;
      final count = _sessionExecutions[session.id]!;
      if (count == 1) {
        _sessionExecutions.remove(session.id);
      } else {
        _sessionExecutions[session.id] = count - 1;
      }
    };
  }

  /// Checks canonical selection in this lifecycle's registry without replacing
  /// the supplied binding. Matching semantic IDs or contribution objects is not
  /// sufficient to establish registration ownership.
  void validateResolvedStrategy(
    OrchestrationStrategyId strategyId,
    ResolvedOrchestrationStrategy strategy,
  ) {
    strategy.validateBinding();
    if (strategy.strategyId != strategyId) {
      throw ArgumentError(
        'Session and resolved strategy identities must match.',
      );
    }
    final canonical = strategyResolver.resolve(strategyId);
    if (!canonical.binding.isSameRegistration(strategy.binding)) {
      throw ArgumentError(
        'Resolved strategy belongs to another lifecycle registry.',
      );
    }
  }

  Future<TaskCreationResult> createTask({
    required ProjectId projectId,
    required String title,
    ProviderId? providerId,
  }) async {
    _requireOpen();
    final Project? project = store.project(projectId);
    if (project == null) {
      throw StateError('Project $projectId is not published.');
    }
    final ResolvedEnvironmentProvider resolved = environmentRuntime
        .resolveProvider(providerId: providerId);
    // Capture once, before calling the provider. Never look up a replacement
    // owner after establishment returns, even when its semantic ID is unchanged.
    final owner = captureEstablishmentOwner?.call(resolved.binding);
    owner?.validate();
    final Task task = Task(
      id: _ids.nextTaskId(),
      projectId: project.id,
      title: title,
    );
    final Environment provisional = Environment(
      id: _ids.nextEnvironmentId(),
      taskId: task.id,
      role: EnvironmentRole.primary,
      providerId: resolved.binding.provider.id,
      providerState: null,
    );
    final EnvironmentProviderResult established = await resolved.provider
        .establish(
          LocalEnvironment(project: project, task: task, value: provisional),
        );
    _requireOpen();
    if (!identical(store.project(projectId), project)) {
      throw StateError('The selected Project is no longer canonical.');
    }
    resolved.binding.endpointAs<CapabilityEndpoint>();
    owner?.validate();
    final Environment finalized = Environment(
      id: provisional.id,
      taskId: provisional.taskId,
      role: provisional.role,
      providerId: provisional.providerId,
      providerState: established.providerState,
    );
    final materialization = environmentRuntime._materialization(
      finalized,
      resolved,
    );
    store._validateTaskWithPrimaryEnvironment(task, finalized);
    final initialState = established.initialState;
    if (initialState != null && owner == null) {
      throw StateError(
        'Initial plugin state requires a captured backend owner.',
      );
    }
    final database = initialState == null
        ? (_projectDatabases[project.id] ??
              _temporaryProjectDatabases[project.id])
        : _databaseForProject(
            project,
            ProjectStorageAccessMode.durableOrTemporary,
          )!;
    if (initialState?.schema case final schema?) {
      // Owner-version preparation has its own transaction. An unused schema may
      // remain after failure; no Task, Environment, or semantic row exists yet.
      database!.ensurePluginSchema(owner!.pluginId.value, [
        schema,
      ], definitionsOnly: true);
    }
    // Establishment may already have external effects. There is no general
    // provider release contract to roll them back if this transaction fails.
    // Admission, synchronous SQL, and coherent publication cannot interleave
    // with provider retirement, Project close, or another lifecycle operation.
    resolved.binding.endpointAs<CapabilityEndpoint>();
    owner?.validate();
    database?.insertTaskWithPrimaryEnvironment(
      task,
      finalized,
      initialInserts: [
        for (final insert
            in initialState?.inserts ?? <EnvironmentInitialInsert>[])
          insert.toRelationalStatement(),
      ],
    );
    store.publishTaskWithPrimaryEnvironment(task, finalized);
    environmentRuntime._materializations[finalized.id] = materialization;
    return TaskCreationResult(task: task, environment: finalized);
  }
}

EnvironmentProvider _generatedProviderForBinding(ProviderBinding binding) =>
    GeneratedEnvironmentProvider(
      providerId: binding.provider.id,
      service: EnvironmentProviderServiceClient(binding.requestChannel),
    );
