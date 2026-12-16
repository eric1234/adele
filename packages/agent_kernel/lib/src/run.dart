import 'dart:async';

import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart'
    show
        RunState,
        RunInterruptionResolution,
        ToolApprovalResolution,
        InvalidRunOperation;

import 'identifiers.dart';
import 'model.dart';
import 'tool.dart';

export 'package:adele_orchestration/adele_orchestration.dart'
    show
        RunState,
        RunInterruptionResolution,
        ToolApprovalResolution,
        InvalidRunOperation;

sealed class RunInterruption {
  const RunInterruption(this.id);

  final RunInterruptionId id;

  bool accepts(RunInterruptionResolution resolution);
}

final class ToolApprovalInterruption extends RunInterruption {
  const ToolApprovalInterruption({
    required RunInterruptionId id,
    required this.invocation,
    required this.effects,
  }) : super(id);

  final ToolInvocation invocation;
  final EffectDescription effects;

  ToolInvocationId get toolInvocationId => invocation.id;
  ToolId get toolId => invocation.toolId;
  Map<String, Object?> get canonicalArguments => invocation.canonicalArguments;

  @override
  bool accepts(RunInterruptionResolution resolution) =>
      resolution is ToolApprovalResolution &&
      resolution.interruptionId == id &&
      resolution.toolInvocationId == invocation.id;
}

final class ResolvedRunInterruption {
  const ResolvedRunInterruption._({
    required this.interruption,
    required this.resolution,
  });

  final RunInterruption interruption;
  final RunInterruptionResolution resolution;
}

sealed class ToolPolicyGateResult {
  const ToolPolicyGateResult({required this.invocation, required this.effects});

  final ToolInvocation invocation;
  final EffectDescription effects;
}

final class ToolExecutionAllowed extends ToolPolicyGateResult {
  const ToolExecutionAllowed._({
    required super.invocation,
    required super.effects,
  });
}

final class ToolExecutionStart {
  ToolExecutionStart._(ToolExecutionAllowed allowed)
    : invocation = allowed.invocation,
      effects = allowed.effects;

  final ToolInvocation invocation;
  final EffectDescription effects;
  bool _eventsRead = false;

  Stream<ToolExecutionEvent> events() {
    if (_eventsRead) throw ToolExecutionAlreadyStarted(invocation.id);
    _eventsRead = true;
    return dispatchToolExecution(invocation, effects);
  }
}

final class ToolExecutionDenied extends ToolPolicyGateResult {
  const ToolExecutionDenied._({
    required super.invocation,
    required super.effects,
    required this.outcome,
  });

  final ToolOutcome outcome;
}

final class ToolApprovalRequired extends ToolPolicyGateResult {
  const ToolApprovalRequired._({
    required super.invocation,
    required super.effects,
    required this.interruption,
  });

  final ToolApprovalInterruption interruption;
}

/// Applies effect preflight and policy without defining workflow sequencing.
final class ToolPolicyGate {
  const ToolPolicyGate();

  Future<ToolPolicyGateResult> evaluate({
    required ToolInvocation invocation,
    required ToolPolicy policy,
    required RunInterruptionId interruptionId,
  }) async {
    final EffectDescription effects;
    try {
      effects = await invocation.tool.executable.describe(
        invocation.arguments,
        invocation.context,
      );
    } on Object catch (error) {
      throw ToolEffectDescriptionFailed(error);
    }
    final ToolPolicyDecision decision;
    try {
      decision = await policy.evaluate(
        ToolPolicyInput(
          invocation: invocation,
          effects: effects,
          context: invocation.context,
        ),
      );
    } on Object catch (error) {
      throw ToolPolicyEvaluationFailed(cause: error, effects: effects);
    }
    return switch (decision) {
      ToolPolicyDecision.allow => ToolExecutionAllowed._(
        invocation: invocation,
        effects: effects,
      ),
      ToolPolicyDecision.deny => ToolExecutionDenied._(
        invocation: invocation,
        effects: effects,
        outcome: ToolOutcome(
          disposition: ToolOutcomeDisposition.policyDenied,
          effectCertainty: EffectCertainty.knownNotOccurred,
          modelContent: 'Tool invocation denied by policy.',
        ),
      ),
      ToolPolicyDecision.ask => ToolApprovalRequired._(
        invocation: invocation,
        effects: effects,
        interruption: ToolApprovalInterruption(
          id: interruptionId,
          invocation: invocation,
          effects: effects,
        ),
      ),
    };
  }

  ToolExecutionAllowed approve(ResolvedRunInterruption resolved) {
    final RunInterruption interruption = resolved.interruption;
    final RunInterruptionResolution resolution = resolved.resolution;
    if (interruption is! ToolApprovalInterruption ||
        resolution is! ToolApprovalResolution ||
        !resolution.approved ||
        !interruption.accepts(resolution)) {
      throw const InvalidRunOperation(
        'Only an approved, resolved tool interruption authorizes execution.',
      );
    }
    return ToolExecutionAllowed._(
      invocation: interruption.invocation,
      effects: interruption.effects,
    );
  }
}

sealed class ToolPolicyGateException implements Exception {
  const ToolPolicyGateException(this.cause);

  final Object cause;
}

final class ToolEffectDescriptionFailed extends ToolPolicyGateException {
  const ToolEffectDescriptionFailed(super.cause);
}

final class ToolPolicyEvaluationFailed extends ToolPolicyGateException {
  const ToolPolicyEvaluationFailed({
    required Object cause,
    required this.effects,
  }) : super(cause);

  final EffectDescription effects;
}

sealed class ExecutionEvent {
  const ExecutionEvent();
}

final class RunStarted extends ExecutionEvent {
  const RunStarted();
}

final class RunWaiting extends ExecutionEvent {
  RunWaiting(Iterable<RunInterruptionId> interruptionIds)
    : interruptionIds = List<RunInterruptionId>.unmodifiable(interruptionIds);

  final List<RunInterruptionId> interruptionIds;
}

final class RunResumed extends ExecutionEvent {
  const RunResumed();
}

final class RunCompleted extends ExecutionEvent {
  const RunCompleted();
}

final class RunFailed extends ExecutionEvent {
  const RunFailed(this.error);

  final Object error;
}

final class RunCancelled extends ExecutionEvent {
  const RunCancelled();
}

final class ModelInvocationStarted extends ExecutionEvent {
  const ModelInvocationStarted(this.invocationId);

  final ModelInvocationId invocationId;
}

final class ModelOutputObserved extends ExecutionEvent {
  const ModelOutputObserved({required this.invocationId, required this.item});

  final ModelInvocationId invocationId;
  final ModelOutputItem item;
}

final class ModelObservationObserved extends ExecutionEvent {
  const ModelObservationObserved({
    required this.invocationId,
    required this.observation,
  });

  final ModelInvocationId invocationId;
  final ModelObservation observation;
}

final class ModelInvocationSettled extends ExecutionEvent {
  ModelInvocationSettled({
    required this.invocationId,
    required this.settlement,
    required this.incompleteReason,
    required this.metadata,
  }) {
    if ((settlement == ModelSettlement.incomplete) !=
        (incompleteReason != null)) {
      throw const FormatException(
        'Only incomplete settlement requires an incomplete reason.',
      );
    }
  }

  final ModelInvocationId invocationId;
  final ModelSettlement settlement;
  final ModelIncompleteReason? incompleteReason;
  final ModelTerminalMetadata metadata;
}

final class ModelInvocationFailed extends ExecutionEvent {
  const ModelInvocationFailed({
    required this.invocationId,
    required this.error,
    this.semanticTerminalMetadata,
  });

  final ModelInvocationId invocationId;
  final Object error;
  final ModelTerminalMetadata? semanticTerminalMetadata;
}

final class ToolInvocationPrepared extends ExecutionEvent {
  const ToolInvocationPrepared(
    this.invocation, {
    this.modelInvocationId,
    this.proposalSequence,
  });

  final ToolInvocation invocation;
  // Absent for directly prepared, non-model kernel invocations.
  final ModelInvocationId? modelInvocationId;
  final int? proposalSequence;
}

final class ToolProposalRejected extends ExecutionEvent {
  const ToolProposalRejected({
    required this.modelInvocationId,
    required this.proposalSequence,
    required this.proposal,
    required this.failure,
  });

  final ModelInvocationId modelInvocationId;
  final int proposalSequence;
  final ProviderToolProposal proposal;
  final ToolProposalFailure failure;
}

final class ToolPolicyFailed extends ExecutionEvent {
  const ToolPolicyFailed({required this.invocationId, required this.effects});

  final ToolInvocationId invocationId;
  final EffectDescription effects;
}

final class ToolPolicyEvaluated extends ExecutionEvent {
  const ToolPolicyEvaluated({
    required this.invocationId,
    required this.decision,
    required this.effects,
  });

  final ToolInvocationId invocationId;
  final ToolPolicyDecision decision;
  final EffectDescription effects;
}

final class RunInterrupted extends ExecutionEvent {
  const RunInterrupted(this.interruption);

  final RunInterruption interruption;
}

final class RunInterruptionResolved extends ExecutionEvent {
  const RunInterruptionResolved({
    required this.interruption,
    required this.resolution,
  });

  final RunInterruption interruption;
  final RunInterruptionResolution resolution;
}

final class ToolExecutionStarted extends ExecutionEvent {
  const ToolExecutionStarted(this.invocationId);

  final ToolInvocationId invocationId;
}

final class ToolProgressObserved extends ExecutionEvent {
  const ToolProgressObserved({
    required this.invocationId,
    required this.progress,
  });

  final ToolInvocationId invocationId;
  final ToolProgress progress;
}

final class ToolExecutionCompleted extends ExecutionEvent {
  const ToolExecutionCompleted({
    required this.invocationId,
    required this.outcome,
  });

  final ToolInvocationId invocationId;
  final ToolOutcome outcome;
}

final class ToolInvocationCompleted extends ExecutionEvent {
  const ToolInvocationCompleted({
    required this.invocationId,
    required this.outcome,
  });

  final ToolInvocationId invocationId;
  final ToolOutcome outcome;
}

final class ExecutionEventRecord {
  const ExecutionEventRecord({required this.sequence, required this.event});

  final int sequence;
  final ExecutionEvent event;
}

/// A deterministic in-memory observation journal, not durable event storage.
final class RunJournal {
  final List<ExecutionEventRecord> _records = <ExecutionEventRecord>[];
  final StreamController<void> _changes = StreamController<void>.broadcast();
  bool _notificationPending = false;
  int _nextSequence = 1;

  /// Async coalesced invalidation only. Recording never invokes observers;
  /// callback errors are handled by their subscription Zones, not execution.
  Stream<void> get changes => _changes.stream;
  int get lastSequence => _nextSequence - 1;

  List<ExecutionEventRecord> get records =>
      List<ExecutionEventRecord>.unmodifiable(_records);

  /// Captures only the unread suffix without copying the accumulated journal.
  List<ExecutionEventRecord> recordsAfter(int sequence) =>
      List<ExecutionEventRecord>.unmodifiable(
        _records.getRange(sequence, _records.length),
      );

  ExecutionEventRecord _record(ExecutionEvent event) {
    final ExecutionEventRecord record = ExecutionEventRecord(
      sequence: _nextSequence++,
      event: event,
    );
    _records.add(record);
    if (!_notificationPending && _changes.hasListener) {
      _notificationPending = true;
      scheduleMicrotask(() {
        _notificationPending = false;
        _changes.add(null);
      });
    }
    return record;
  }
}

final class AgentRun {
  AgentRun({required this.id, required this.sessionId})
    : journal = RunJournal();

  final RunId id;
  final SessionId sessionId;
  final RunJournal journal;
  final Map<RunInterruptionId, RunInterruption> _interruptions =
      <RunInterruptionId, RunInterruption>{};
  final Set<ToolInvocationId> _startedToolInvocations = <ToolInvocationId>{};
  RunState _state = RunState.created;
  Object? _failure;

  RunState get state => _state;
  Object? get failure => _failure;
  Map<RunInterruptionId, RunInterruption> get interruptions =>
      Map<RunInterruptionId, RunInterruption>.unmodifiable(_interruptions);

  void start() {
    _requireState(RunState.created, 'start');
    _state = RunState.running;
    journal._record(const RunStarted());
  }

  ExecutionEventRecord record(ExecutionEvent event) {
    if (_state != RunState.running && _state != RunState.waiting) {
      throw InvalidRunOperation(
        'Cannot record execution activity while Run $id is $_state.',
      );
    }
    if (event is RunStarted ||
        event is RunWaiting ||
        event is RunResumed ||
        event is RunCompleted ||
        event is RunFailed ||
        event is RunCancelled ||
        event is RunInterrupted ||
        event is RunInterruptionResolved) {
      throw InvalidRunOperation(
        'Run lifecycle and interruption events are recorded by Run itself.',
      );
    }
    if (event case ToolInvocationPrepared(:final invocation)) {
      _validateInvocationContext(invocation);
    }
    return journal._record(event);
  }

  ToolExecutionStart startToolExecution(ToolExecutionAllowed allowed) {
    _requireState(RunState.running, 'start tool execution');
    final ToolInvocation invocation = allowed.invocation;
    _validateInvocationContext(invocation);
    if (_startedToolInvocations.contains(invocation.id)) {
      throw ToolExecutionAlreadyStarted(invocation.id);
    }
    invocation.tool.executable.validateBinding();
    _startedToolInvocations.add(invocation.id);
    return ToolExecutionStart._(allowed);
  }

  void interrupt(RunInterruption interruption) {
    if (_state != RunState.running && _state != RunState.waiting) {
      throw InvalidRunOperation('Cannot interrupt Run $id while $_state.');
    }
    if (_interruptions.containsKey(interruption.id)) {
      throw InvalidRunOperation(
        'Run $id already has interruption ${interruption.id}.',
      );
    }
    if (interruption is ToolApprovalInterruption) {
      _validateInvocationContext(interruption.invocation);
    }
    _interruptions[interruption.id] = interruption;
    journal._record(RunInterrupted(interruption));
    if (_state == RunState.running) {
      _state = RunState.waiting;
      journal._record(RunWaiting(_interruptions.keys));
    }
  }

  ResolvedRunInterruption resolveInterruption(
    RunInterruptionResolution resolution,
  ) {
    _requireState(RunState.waiting, 'resolve an interruption');
    final RunInterruption? interruption =
        _interruptions[resolution.interruptionId];
    if (interruption == null || !interruption.accepts(resolution)) {
      throw InvalidRunOperation(
        'Resolution does not match interruption ${resolution.interruptionId}.',
      );
    }
    _interruptions.remove(interruption.id);
    journal._record(
      RunInterruptionResolved(
        interruption: interruption,
        resolution: resolution,
      ),
    );
    if (_interruptions.isEmpty) {
      _state = RunState.running;
      journal._record(const RunResumed());
    }
    return ResolvedRunInterruption._(
      interruption: interruption,
      resolution: resolution,
    );
  }

  void complete() {
    _requireState(RunState.running, 'complete');
    _state = RunState.completed;
    journal._record(const RunCompleted());
  }

  void fail(Object error) {
    if (_state != RunState.running && _state != RunState.waiting) {
      throw InvalidRunOperation('Cannot fail Run $id while $_state.');
    }
    _failure = error;
    _interruptions.clear();
    _state = RunState.failed;
    journal._record(RunFailed(error));
  }

  void cancel() {
    if (_state != RunState.created &&
        _state != RunState.running &&
        _state != RunState.waiting) {
      throw InvalidRunOperation('Cannot cancel Run $id while $_state.');
    }
    _interruptions.clear();
    _state = RunState.cancelled;
    journal._record(const RunCancelled());
  }

  void _requireState(RunState expected, String operation) {
    if (_state != expected) {
      throw InvalidRunOperation(
        'Cannot $operation Run $id while $_state; expected $expected.',
      );
    }
  }

  void _validateInvocationContext(ToolInvocation invocation) {
    if (invocation.context.runId != id ||
        invocation.context.sessionId != sessionId) {
      throw InvalidRunOperation(
        'Tool invocation ${invocation.id} belongs to '
        '${invocation.context.runId}/${invocation.context.sessionId}, not '
        '$id/$sessionId.',
      );
    }
  }
}
