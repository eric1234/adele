import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/model_provider_host.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/resource_cleanup.dart';
import 'package:adele_desktop/core/run_id_source.dart';
import 'package:adele_desktop/core/tool_authorization_policy_composer.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_product/adele_product.dart' show RunTerminalState;
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'pending_tool_approval.dart';

/// Presentation classification, independent of observed state and live occupancy.
enum SessionRunActivityStatus { live, terminal, interrupted }

enum SessionFeedbackRunAdmissionState {
  preparing,
  associated,
  started,
  failedBeforeAssociation,
  uncertain,
}

/// Owner-local admission evidence. Durable strategy association remains
/// authoritative across owner loss, even without terminal Run history.
final class SessionFeedbackRunAdmission {
  SessionFeedbackRunAdmission._(this.receipt, this.runId);

  final SessionFeedbackReceipt receipt;
  final RunId runId;
  final Completer<void> _preparationSettled = Completer<void>();
  SessionFeedbackRunAdmissionState _state =
      SessionFeedbackRunAdmissionState.preparing;
  Object? _failure;

  SessionFeedbackRunAdmissionState get state => _state;
  Object? get failure => _failure;
  Future<void> get preparationSettled => _preparationSettled.future;
}

/// Window-local execution and evidence, without strategy-owned Session state.
final class SessionExecutionController extends ChangeNotifier {
  SessionExecutionController({
    required AdeleRuntime runtime,
    required this.session,
    this.directModel,
    this.strategy,
    RunIdSource? runIds,
    this.onChanged,
    this.onActivityChanged,
  }) : _runtime = runtime,
       _runIds = runIds ?? runtime.runIds {
    if (!identical(runtime.store.session(session.id), session)) {
      throw ArgumentError('Execution requires a canonical Session.');
    }
    if (strategy case final binding?) {
      runtime.lifecycle.validateResolvedStrategy(session.strategyId, binding);
    }
  }

  final AdeleRuntime _runtime;
  final Session session;

  /// Optional explicit native selection when no contributor expresses a
  /// preference. Normal application composition supplies no direct model.
  final RunModelPreference? directModel;
  final ResolvedOrchestrationStrategy? strategy;
  final RunIdSource _runIds;
  // Reuse only an opaque routing ID, and only across compatible Run routes.
  (ProviderBinding, String, ModelProviderRoutingAffinity)? _lastRoute;
  final ApplicationExitExecutionFence _applicationExitFence =
      ApplicationExitExecutionFence();
  final VoidCallback? onChanged;
  final VoidCallback? onActivityChanged;
  final ValueNotifier<int> _activityChanges = ValueNotifier(0);
  final Map<RunId, RunActivitySnapshot> _activity = {};
  // Scheduling/startup can fail before a materialized Run actually starts.
  final Map<RunId, RunState> _preparationStates = {};
  final Map<(String, String), SessionFeedbackRunAdmission> _feedbackRuns = {};
  RunActivitySource? _activitySource;
  StreamSubscription<void>? _activitySubscription;
  bool _activityUpdateScheduled = false;
  SessionOrchestrationRun? _currentRun;
  SessionOrchestrationRun? _ownedExecution;
  Future<void>? _activeRunFuture;
  Future<void>? _closing;
  bool _closed = false;
  bool _running = false;
  bool _advancing = false;
  int _revision = 0;
  int _sessionStateRevision = 0;
  RunId? _latestRunId;
  ResolvedOrchestrationStrategy? _capturedStrategy;
  ProviderBinding? _capturedProvider;
  PendingToolApproval? _pendingApproval;
  ToolApprovalInterruption? _pendingInterruption;
  Object? _failure;
  Object? _releaseFailure;

  Listenable get activityChanges => _activityChanges;
  SessionOrchestrationRun? get currentRun => _currentRun;
  List<RunActivitySnapshot> get activitySnapshots => List.unmodifiable(
    {
      for (final recovered in _runtime.lifecycle.recoveredRunsForSession(
        session.id,
      ))
        recovered.runId: ?retainedActivityForRun(recovered.runId),
      for (final activity in _runtime.lifecycle.runActivitiesForSession(
        session.id,
      ))
        activity.runId: ?retainedActivityForRun(activity.runId),
      ..._activity,
    }.values,
  );
  RunActivitySnapshot? activityForRun(RunId runId) =>
      _closed ? null : _activity[runId] ?? retainedActivityForRun(runId);

  /// Historical evidence never creates an execution or subscribes to one.
  RunActivitySnapshot? retainedActivityForRun(RunId runId) {
    if (_closed) return null;
    final state = _terminalStateForRun(runId);
    final activity = _runtime.lifecycle.runActivity(runId);
    if (state != null) {
      return activity?.runId == runId &&
              activity?.sessionId == session.id &&
              activity?.state == state
          ? activity
          : null;
    }
    final recovered = _runtime.lifecycle.recoveredRun(runId);
    return recovered?.status == RecoveredRunStatus.interrupted &&
            identical(recovered?.session, session) &&
            recovered?.activity.runId == runId &&
            recovered?.activity.sessionId == session.id
        ? recovered!.activity
        : null;
  }

  /// Never feeds admission, pending approval, or [stateForRun]'s live semantics.
  SessionRunActivityStatus? activityStatusForRun(RunId runId) {
    if (_closed) return null;
    if (_preparationStates.containsKey(runId)) {
      return SessionRunActivityStatus.live;
    }
    final activity = _activity[runId];
    if (activity != null) {
      return switch (activity.state) {
        RunState.completed ||
        RunState.failed ||
        RunState.cancelled => SessionRunActivityStatus.terminal,
        _ => SessionRunActivityStatus.live,
      };
    }
    if (retainedActivityForRun(runId) == null) return null;
    return _terminalStateForRun(runId) != null
        ? SessionRunActivityStatus.terminal
        : SessionRunActivityStatus.interrupted;
  }

  RunState? _terminalStateForRun(RunId runId) {
    final record = _runtime.store.runRecord(runId);
    if (record == null || record.sessionId != session.id) return null;
    return switch (record.state) {
      RunTerminalState.completed => RunState.completed,
      RunTerminalState.failed => RunState.failed,
      RunTerminalState.cancelled => RunState.cancelled,
    };
  }

  RunState? stateForRun(RunId runId) => _closed
      ? null
      : _preparationStates[runId] ??
            _activity[runId]?.state ??
            _terminalStateForRun(runId);
  bool ownsScheduledRun(RunId runId) =>
      !_closed &&
      (_preparationStates.containsKey(runId) || _activity.containsKey(runId));

  /// Synchronous lookup must precede availability and occupancy checks. A stale
  /// strategy or closed owner cannot erase a previous scheduling admission.
  SessionFeedbackRunAdmission? feedbackRunFor(SessionFeedbackReceipt receipt) {
    if (receipt.sessionId != session.id.value) {
      throw ArgumentError('Expected feedback must belong to this Session.');
    }
    return _feedbackRuns[(receipt.submissionId, receipt.occurrenceId)];
  }

  Future<void>? get activeRunFuture => _activeRunFuture;
  bool get isRunning => _running;
  bool get isAdvancing => _advancing;
  bool get isClosed => _closed;
  int get revision => _revision;

  /// Changes only when strategy-owned association/history may have committed.
  int get sessionStateRevision => _sessionStateRevision;
  RunId? get latestRunId => _latestRunId;
  ResolvedOrchestrationStrategy? get capturedStrategy =>
      _capturedStrategy ?? strategy;
  bool get canStart =>
      !_closed && !_running && !_advancing && unavailableReason == null;
  PendingToolApproval? get pendingApproval => _pendingApproval;
  Object? get failure => _failure;

  String? get unavailableReason => _unavailableReason(
    checkDirect:
        !_closed &&
        !_running &&
        !_advancing &&
        _runtime.runModelPreferences.resolve() == null,
  );

  static const _configureModelPreset =
      'Configure a Model Preset in Global Settings before starting a Run.';

  String? _unavailableReason({required bool checkDirect}) {
    if (_closed) return 'Model execution is unavailable: window is closing.';
    if (_releaseFailure != null) {
      return 'Session execution is unavailable: its previous execution could '
          'not be released.';
    }
    if (checkDirect && directModel == null) return _configureModelPreset;
    try {
      if (!_running &&
          !_advancing &&
          _runtime.lifecycle.hasSessionExecution(session)) {
        return 'A Run is already active.';
      }
      _runtime.lifecycle.validateResolvedStrategy(
        session.strategyId,
        (_running || _advancing ? _capturedStrategy : strategy) ??
            _runtime.lifecycle.resolveSessionStrategy(session.id),
      );
    } on Object {
      return 'Session execution is unavailable: its strategy is not available.';
    }
    try {
      if (checkDirect) {
        _resolveProvider(directModel!);
      } else if (_running || _advancing) {
        _capturedProvider?.streamChannel;
      }
    } on Object {
      return 'Model execution is unavailable: the selected provider is not '
          'available. Check its configuration and backend activation.';
    }
    if (_runtime.configuredMaxModelInvocations == null) {
      return ModelInvocationLimitUnavailable.message;
    }
    return null;
  }

  String? get failureMessage {
    if (_failure case final ModelInvocationLimitReached limit
        when identical(limit, _currentRun?.run.failure)) {
      return '${limit.summary}\n\n'
          'You can start another Run in this Session. If you are working with '
          'a conversational agent, send a message such as "Continue" to ask '
          'it to carry on.\n\n'
          'If this happens frequently, increase Maximum Model Invocations per '
          'Run under Global Settings → Agents → Execution, then restart ADELE.';
    }
    final message = switch (_failure) {
      null => null,
      ModelFailure(:final kind) => 'Run failed: model ${kind.name}.',
      InvalidRunOperation(:final message) => 'Run failed: $message',
      RunModelPreferenceFailure(:final kind) => switch (kind) {
        RunModelPreferenceFailureKind.malformed =>
          'Run failed: malformed model preference.',
        RunModelPreferenceFailureKind.unavailable =>
          'Run failed: model preference contribution unavailable.',
        RunModelPreferenceFailureKind.failed =>
          'Run failed: could not read the model preference.',
        RunModelPreferenceFailureKind.ambiguous =>
          'Run failed: conflicting model preference contributions.',
      },
      ProviderUnavailable(stale: false) =>
        'Run failed: the configured model provider is not registered.',
      ProviderUnavailable() =>
        'Run failed: the selected model provider was retired.',
      ProviderEndpointUnavailable() =>
        'Run failed: the selected model provider endpoint is unavailable.',
      _ =>
        'Run failed. Check strategy, model and Task Environment availability.',
    };
    if (message == null) return null;
    final runId = _latestRunId;
    final activity = runId == null ? null : activityForRun(runId);
    if (activity == null || activity.state != RunState.failed) return message;

    // Remote strategy failures lose the original model exception. Activity keeps
    // its safe fields, but does not prove which invocation caused the Run to fail.
    ModelInvocationActivity? lastFailed;
    for (final model in activity.models) {
      if (model.failure != null &&
          model.terminalSequence != null &&
          (lastFailed == null ||
              model.terminalSequence! > lastFailed.terminalSequence!)) {
        lastFailed = model;
      }
    }
    final failure = lastFailed?.failure;
    if (failure == null) return message;
    final code = failure.providerCode;
    return '$message\nLast failed model invocation: ${failure.kind}'
        '${code == null ? '' : ' (provider code: $code)'}.\n'
        '${failure.message}';
  }

  /// Acceptance locks synchronously. Completion reports scheduling, not Run end.
  /// An expected service binding constrains, but never selects, the core choice.
  Future<RunId> startRun({
    ResolvedOrchestrationStrategy? expectedStrategy,
    SessionFeedbackReceipt? expectedFeedback,
  }) async {
    if (expectedFeedback != null) {
      final retained = feedbackRunFor(expectedFeedback);
      if (retained != null) return retained.runId;
    }
    return _scheduleRun(
      expectedStrategy: expectedStrategy,
      expectedFeedback: expectedFeedback,
    );
  }

  /// Explicit retry is safe only when this owner never entered materialization.
  /// A missing durable association after attempted materialization is not proof
  /// of rollback and cannot authorize this operation.
  Future<RunId> retryFeedbackRun({
    required SessionFeedbackReceipt receipt,
    required ResolvedOrchestrationStrategy expectedStrategy,
  }) async {
    final retained = feedbackRunFor(receipt);
    if (retained == null) {
      throw StateError(
        'There is no proven failed feedback admission to retry.',
      );
    }
    if (retained.state !=
        SessionFeedbackRunAdmissionState.failedBeforeAssociation) {
      return retained.runId;
    }
    return _scheduleRun(
      expectedStrategy: expectedStrategy,
      expectedFeedback: receipt,
    );
  }

  RunId _scheduleRun({
    ResolvedOrchestrationStrategy? expectedStrategy,
    SessionFeedbackReceipt? expectedFeedback,
  }) {
    if (_closed || _running || _advancing) {
      throw StateError(unavailableReason ?? 'A Run is already active.');
    }
    // Snapshot registrations, not plugin data. Nothing calls a contributor
    // until this Run has its ID, feedback admission and execution occupancy.
    final preference = _runtime.runModelPreferences.resolve();
    final unavailable = _unavailableReason(checkDirect: preference == null);
    if (unavailable != null) throw StateError(unavailable);
    final selectedStrategy =
        strategy ?? _runtime.lifecycle.resolveSessionStrategy(session.id);
    if (expectedStrategy != null) {
      _runtime.lifecycle.validateResolvedStrategy(
        session.strategyId,
        expectedStrategy,
      );
      if (!selectedStrategy.binding.isSameRegistration(
        expectedStrategy.binding,
      )) {
        throw StateError(
          'The Run strategy differs from the captured service binding.',
        );
      }
    }
    final runId = _runIds.nextRunId();
    if (ownsScheduledRun(runId) ||
        _runtime.store.runRecord(runId) != null ||
        _runtime.lifecycle.recoveredRun(runId) != null) {
      throw StateError('A fresh Run identity is required.');
    }
    _capturedStrategy = selectedStrategy;
    _capturedProvider = preference == null
        ? _runtime.registry.resolveExact(
            modelProviderCapability,
            directModel!.providerId,
          )
        : null;
    final releasePreparation = _runtime.lifecycle.retainSessionExecution(
      session,
    );
    final admission = expectedFeedback == null
        ? null
        : SessionFeedbackRunAdmission._(expectedFeedback, runId);
    if (admission != null) {
      _feedbackRuns[(
            admission.receipt.submissionId,
            admission.receipt.occurrenceId,
          )] =
          admission;
    }
    _latestRunId = runId;
    _preparationStates[runId] = RunState.created;
    _failure = null;
    _currentRun = null;
    _running = true;
    _advancing = true;
    _activeRunFuture = Future<void>.microtask(
      () => _advance(
        runId: runId,
        feedbackAdmission: admission,
        preference: preference,
        releasePreparation: releasePreparation,
      ),
    );
    refresh();
    return runId;
  }

  bool resolveApproval(PendingToolApproval approval, {required bool approved}) {
    final interruption = _pendingInterruption;
    if (_closed ||
        _advancing ||
        !_running ||
        !identical(approval, _pendingApproval) ||
        interruption == null ||
        (approved && approval.hasUnsafeAuthorityText)) {
      return false;
    }
    _advancing = true;
    _activeRunFuture = Future<void>.microtask(
      () => _advance(
        resolution: ToolApprovalResolution(
          interruptionId: interruption.id,
          toolInvocationId: interruption.toolInvocationId,
          approved: approved,
        ),
      ),
    );
    refresh();
    return true;
  }

  ProviderBinding _resolveProvider(RunModelPreference selection) {
    final binding = _runtime.registry.resolveExact(
      modelProviderCapability,
      selection.providerId,
    );
    if (binding.provider.serviceId != modelProviderServiceId) {
      throw ProviderEndpointUnavailable(binding.provider.id);
    }
    try {
      binding.streamChannel;
    } on InvalidProviderRegistration {
      throw ProviderEndpointUnavailable(binding.provider.id);
    } on StateError {
      throw ProviderEndpointUnavailable(binding.provider.id);
    }
    return binding;
  }

  ModelProviderCapabilityAdapter _runAdapter(RunModelPreference selection) {
    final binding = _capturedProvider!;
    final selectedModel = selection.modelId;
    final previous = _lastRoute;
    final affinity =
        previous != null &&
            previous.$1.isSameRegistration(binding) &&
            previous.$2 == selectedModel
        ? previous.$3
        : ModelProviderRoutingAffinity();
    _lastRoute = (binding, selectedModel, affinity);
    return ModelProviderCapabilityAdapter(
      binding,
      selectedModel: selectedModel,
      reasoningEffort: selection.reasoningEffort,
      routingAffinity: affinity,
    );
  }

  Future<void> _advance({
    RunId? runId,
    ToolApprovalResolution? resolution,
    SessionFeedbackRunAdmission? feedbackAdmission,
    ResolvedRunModelPreference? preference,
    void Function()? releasePreparation,
  }) async {
    SessionOrchestrationRun? execution;
    var materializationAttempted = false;
    try {
      _applicationExitFence.throwIfInterrupted();
      if (resolution == null) {
        // Terminal execution may retain backend mutation guards until close.
        await _ownedExecution?.close();
        _ownedExecution = null;
        _applicationExitFence.throwIfInterrupted();
        RunModelPreference? captured;
        if (preference != null) {
          if (_closed) throw StateError('Session execution owner is closed.');
          captured = await preference.captureRun(session, runId!);
          _applicationExitFence.throwIfInterrupted();
          if (_closed) throw StateError('Session execution owner is closed.');
        }
        final selection = captured ?? directModel;
        if (selection == null) {
          throw const InvalidRunOperation(_configureModelPreset);
        }
        // With no contributor, admission already pinned the direct binding.
        if (preference != null) _capturedProvider = _resolveProvider(selection);
        final adapter = _runAdapter(selection);
        final tools = await buildModelToolCatalogForSession(
          sessionId: session.id,
          environmentRuntime: _runtime.lifecycle.environmentRuntime,
          extensions: _runtime.extensions,
        );
        _applicationExitFence.throwIfInterrupted();
        execution = await createSessionOrchestrationRun(
          lifecycle: _runtime.lifecycle,
          maxModelInvocations: _runtime.maxModelInvocations,
          sessionId: session.id,
          runId: runId!,
          resolvedStrategy: _capturedStrategy,
          expectedFeedback: feedbackAdmission?.receipt,
          onMaterializationAttempt: () => materializationAttempted = true,
          contextComposer: _runtime.contextComposer,
          model: adapter,
          toolCatalog: tools,
          policy: ToolAuthorizationPolicyComposer(
            extensions: _runtime.extensions,
            plugins: _runtime.plugins,
            lifecycle: _runtime.lifecycle,
            session: session,
            runId: runId,
          ),
          applicationExitFence: _applicationExitFence,
        );
        _ownedExecution = execution;
        _applicationExitFence.throwIfInterrupted();
        if (feedbackAdmission != null) {
          feedbackAdmission._state =
              SessionFeedbackRunAdmissionState.associated;
          feedbackAdmission._preparationSettled.complete();
        }
        if (!_closed) {
          _currentRun = execution;
          _sessionStateRevision++;
          _observeActivity(execution.activity);
          refresh();
        }
        await execution.start();
        if (feedbackAdmission != null &&
            execution.run.state != RunState.created) {
          feedbackAdmission._state = SessionFeedbackRunAdmissionState.started;
        }
      } else {
        execution = _currentRun!;
        await execution.resolveApproval(resolution);
      }
      if (!_closed) _inspectRun(execution.run);
    } on Object catch (error) {
      if (feedbackAdmission != null) {
        feedbackAdmission._failure = error;
        feedbackAdmission._state = execution != null
            ? execution.run.state == RunState.created
                  ? SessionFeedbackRunAdmissionState.associated
                  : SessionFeedbackRunAdmissionState.started
            : materializationAttempted
            ? SessionFeedbackRunAdmissionState.uncertain
            : SessionFeedbackRunAdmissionState.failedBeforeAssociation;
      }
      if (!_closed) {
        final run = execution?.run;
        if ((run == null || run.state == RunState.created) && runId != null) {
          _preparationStates[runId] = RunState.failed;
        }
        // The core Run owner alone establishes execution outcomes. A checkpoint
        // failure can leave factual nonterminal state without permission to advance.
        // Remote advancement can throw after the host has already failed the Run.
        _failure = switch (run?.failure) {
          final ModelInvocationLimitReached limit => limit,
          _ => error,
        };
        _pendingApproval = null;
        _pendingInterruption = null;
        _running = false;
      }
    } finally {
      // A materialized execution holds its own lease through drained close.
      // A failed preparation has no such owner to release its reservation.
      releasePreparation?.call();
      if (!_running || _closed) {
        try {
          await execution?.close();
          if (identical(_ownedExecution, execution)) _ownedExecution = null;
        } on Object catch (error) {
          _releaseFailure ??= error;
          if (!_closed) _failure ??= error;
        }
      }
      if (!_closed) {
        if (_activitySource case final source?) _captureActivity(source);
        if (!_running) {
          _detachActivity();
          _sessionStateRevision++;
        }
        _advancing = false;
      }
      if (feedbackAdmission != null &&
          !feedbackAdmission._preparationSettled.isCompleted) {
        feedbackAdmission._preparationSettled.complete();
      }
      _activeRunFuture = null;
      refresh();
    }
  }

  void _observeActivity(RunActivitySource source) {
    _activitySource = source;
    _activitySubscription = source.changes.listen((_) {
      if (_closed ||
          !identical(_activitySource, source) ||
          _activityUpdateScheduled) {
        return;
      }
      _activityUpdateScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _activityUpdateScheduled = false;
        if (_closed) return;
        if (_activitySource case final current?) _captureActivity(current);
      });
      SchedulerBinding.instance.ensureVisualUpdate();
    });
    _captureActivity(source);
  }

  void _captureActivity(RunActivitySource source) {
    final snapshot = source.snapshot;
    if (snapshot.state != RunState.created) {
      for (final admission in _feedbackRuns.values) {
        if (admission.runId == snapshot.runId) {
          admission._state = SessionFeedbackRunAdmissionState.started;
        }
      }
    }
    if (identical(_activity[snapshot.runId], snapshot)) return;
    _activity[snapshot.runId] = snapshot;
    if (_preparationStates[snapshot.runId] != RunState.failed) {
      _preparationStates.remove(snapshot.runId);
    }
    _notify(() => _activityChanges.value++);
    _notify(onActivityChanged);
    refresh();
  }

  void refresh() {
    if (_closed) return;
    _revision++;
    _notify(notifyListeners);
    _notify(onChanged);
  }

  /// External feedback acceptance changes canonical strategy state even when
  /// no Run is available or requested. Mounted consumers hydrate independently.
  void notifySessionStateChanged() {
    if (_closed) return;
    _sessionStateRevision++;
    refresh();
  }

  void _notify(VoidCallback? callback) {
    if (_closed) return;
    try {
      callback?.call();
    } on Object catch (error, stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'Session execution observation',
        ),
      );
    }
  }

  void _detachActivity() {
    final subscription = _activitySubscription;
    _activitySource = null;
    _activitySubscription = null;
    unawaited(subscription?.cancel());
  }

  void _inspectRun(AgentRun run) {
    _pendingApproval = null;
    _pendingInterruption = null;
    switch (run.state) {
      case RunState.waiting:
        if (run.interruptions.values.toList() case [
          final ToolApprovalInterruption interruption,
        ]) {
          _pendingInterruption = interruption;
          _pendingApproval = PendingToolApproval(interruption);
        } else {
          throw const InvalidRunOperation(
            'Expected exactly one tool approval while waiting.',
          );
        }
      case RunState.completed:
      case RunState.failed:
        _failure = run.failure;
        _running = false;
      case RunState.cancelled:
        _failure = const InvalidRunOperation('The Run was cancelled.');
        _running = false;
      case RunState.created:
      case RunState.running:
        throw InvalidRunOperation(
          'Run stopped advancing in unexpected state ${run.state.name}.',
        );
    }
  }

  /// Drains only active advancement; waiting approvals are never resolved here.
  Future<void> close() {
    _closed = true;
    _detachActivity();
    return _closing ??= closeResources([
      () async => await _activeRunFuture,
      () async => await _ownedExecution?.close(),
      () async {
        _activityChanges.dispose();
        super.dispose();
      },
    ]);
  }

  /// Deadline-only hard fence; normal close continues to drain cooperatively.
  void interruptForApplicationExit() {
    unawaited(close().catchError((Object _) {}));
    _applicationExitFence.interruptForApplicationExit();
  }
}
