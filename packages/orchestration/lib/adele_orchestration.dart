/// Public provider-neutral ADELE orchestration strategy execution API.
library;

import 'dart:async';

import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';

import 'session_feedback.dart';
import 'src/historical_run.dart';
import 'src/model.dart';
import 'src/run.dart';
import 'src/tool.dart';

export 'package:adele_model_tool/adele_model_tool.dart'
    show
        ToolOutcome,
        ToolOutcomeDisposition,
        ToolFailureKind,
        EffectCertainty,
        ToolId,
        EffectDescription,
        EffectTarget,
        FileSystemScope,
        ToolEffect,
        EffectUncertainty,
        ToolProgress,
        ToolProgressKind;
export 'package:adele_product/adele_product.dart'
    show OrchestrationStrategyId, ProjectId, RunId, SessionId, Session;

export 'session_feedback.dart';
export 'src/activity.dart';
export 'src/context.dart';
export 'src/historical_run.dart';
export 'src/model.dart';
export 'src/run.dart';
export 'src/run_model_preference.dart';
export 'src/tool.dart';

final ExtensionPoint<OrchestrationStrategyContribution>
orchestrationStrategyContributions =
    ExtensionPoint<OrchestrationStrategyContribution>(
      'dev.adele.extension.orchestration-strategies',
    );

final class OrchestrationStrategyContribution {
  const OrchestrationStrategyContribution({
    required this.strategyId,
    required this.materialize,
    this.displayName,
    this.feedbackTarget,
  });

  final OrchestrationStrategyId strategyId;

  /// Optional human-readable label, independent of frontend availability.
  /// Consumers use [strategyId] when no label is supplied.
  final String? displayName;

  /// Opt-in Session feedback, captured without materializing an execution.
  /// The host supplies the canonical Session and retains this exact registration.
  final SessionFeedbackTarget Function(Session)? feedbackTarget;

  /// Constructs an execution without starting Run or model/tool work. The host
  /// keeps execution disabled until the application enters the returned execution.
  final FutureOr<OrchestrationExecution> Function(
    OrchestrationStrategyHostContext,
  )
  materialize;
}

abstract interface class OrchestrationExecution {
  Future<void> start();

  Future<void> resolveApproval(ToolApprovalResolution resolution);

  /// Idempotently releases this execution after active advancement settles.
  /// Prevents subsequent advancement without resolving approvals, changing Run
  /// evidence, or deleting strategy-owned Session state. Cleanup remains valid
  /// after binding retirement; repeated calls share completion or failure.
  Future<void> close();
}

final class OrchestrationStrategyHostContext {
  OrchestrationStrategyHostContext({
    required this.session,
    required this.host,
    this.expectedFeedback,
  }) {
    if (session.id != host.sessionId) {
      throw ArgumentError('Host and Session identities must match.');
    }
    if (expectedFeedback != null &&
        expectedFeedback!.sessionId != session.id.value) {
      throw ArgumentError('Expected feedback must belong to this Session.');
    }
  }

  final Session session;
  final OrchestrationExecutionHost host;

  /// If supplied, materialization must claim this exact accepted occurrence or
  /// fail without substituting another input. Null preserves ordinary input.
  final SessionFeedbackReceipt? expectedFeedback;
}

/// Owns execution authority and retained approvals, not strategy sequencing.
/// Implementations validate the retained strategy binding on execution operations
/// and serialize them with lifecycle changes. Failure cleanup remains possible
/// after retirement, but must not discard an active operation's terminal evidence.
abstract interface class OrchestrationExecutionHost {
  RunId get id;
  SessionId get sessionId;
  RunState get state;

  /// With [forHistoricalRead], also check that this advance can still receive
  /// evidence for its canonical Session. This check grants no read by itself.
  void validateBinding({bool forHistoricalRead = false});
  void start();
  void complete();
  void fail(Object error);

  /// Reads terminal or recovered interrupted evidence from this host's canonical
  /// Session, only during an active strategy operation. The current Run and live
  /// nonterminal Runs are ineligible. Unknown, foreign and missing evidence share
  /// an `unavailable` failure; valid empty evidence succeeds. Interrupted history
  /// preserves its last observed state without a terminal record. Reads grant no
  /// replay, approval or execution authority.
  Future<HistoricalRunEvidence> readHistoricalRun(RunId runId);

  /// Requires capacity for another model invocation in the running Run, without
  /// consuming or reserving it. A strategy can check before processing proposals
  /// that need a continuation. [invokeModel] enforces the same host limit even
  /// if the strategy skips this check. Exhaustion fails the Run.
  Future<void> requireModelInvocationAvailable();

  Future<StrategyModelTurn> invokeModel(StrategyInferenceMaterial material);

  Future<StrategyToolResult> processProposal({
    required StrategyToolSnapshot tools,
    required ProviderToolProposal proposal,
  });

  /// Applies the exact resolution supplied to the current host-issued resume.
  /// A strategy cannot authorize itself by constructing another resolution.
  Future<SemanticToolOutcomeInput> resolveApproval(
    ToolApprovalResolution resolution,
  );
}

/// Opaque host-owned tool materialization retained for one model turn.
abstract interface class StrategyToolSnapshot {}

final class StrategyModelTurn {
  StrategyModelTurn.settled({
    required this.tools,
    required Iterable<ModelOutputItem> output,
    ModelSettlement this.settlement = ModelSettlement.completed,
    this.incompleteReason,
    ModelTerminalMetadata? metadata,
  }) : output = List<ModelOutputItem>.unmodifiable(output),
       metadata = metadata ?? ModelTerminalMetadata(),
       failure = null {
    if ((settlement == ModelSettlement.incomplete) !=
        (incompleteReason != null)) {
      throw const FormatException(
        'Only incomplete settlement requires an incomplete reason.',
      );
    }
  }

  StrategyModelTurn.failed({
    required this.tools,
    required Iterable<ModelOutputItem> output,
    required Object error,
  }) : output = List<ModelOutputItem>.unmodifiable(output),
       settlement = null,
       incompleteReason = null,
       metadata = null,
       failure = error;

  final StrategyToolSnapshot tools;
  final List<ModelOutputItem> output;
  final ModelSettlement? settlement;
  final ModelIncompleteReason? incompleteReason;
  final ModelTerminalMetadata? metadata;
  final Object? failure;
}

sealed class StrategyToolResult {
  const StrategyToolResult();
}

final class StrategyToolContinuation extends StrategyToolResult {
  const StrategyToolContinuation(this.item);

  final SemanticModelInputItem item;
}

final class StrategyToolWaiting extends StrategyToolResult {
  const StrategyToolWaiting();
}

final class OrchestrationStrategyResolver {
  const OrchestrationStrategyResolver(this._registry);

  final ExtensionRegistry _registry;

  ResolvedOrchestrationStrategy resolve(OrchestrationStrategyId strategyId) {
    final List<ExtensionBinding<OrchestrationStrategyContribution>> matches =
        <ExtensionBinding<OrchestrationStrategyContribution>>[
          for (final ExtensionBinding<OrchestrationStrategyContribution> binding
              in _registry.discover(orchestrationStrategyContributions))
            if (binding.value.strategyId == strategyId) binding,
        ];
    if (matches.isEmpty) {
      throw OrchestrationStrategyUnavailable(strategyId);
    }
    if (matches.length > 1) {
      throw AmbiguousOrchestrationStrategy(
        strategyId,
        matches.map(
          (ExtensionBinding<OrchestrationStrategyContribution> binding) =>
              binding.id,
        ),
      );
    }
    return ResolvedOrchestrationStrategy._(strategyId, matches.single);
  }
}

/// Retains the exact registration binding; it never retargets a replacement.
final class ResolvedOrchestrationStrategy {
  const ResolvedOrchestrationStrategy._(this.strategyId, this.binding);

  final OrchestrationStrategyId strategyId;
  final ExtensionBinding<OrchestrationStrategyContribution> binding;

  OrchestrationStrategyContribution get contribution => binding.value;

  void validateBinding() => binding.validate();

  /// Validates before allocation and after asynchronous settlement. A rejected
  /// allocation is closed without replacing the validation failure. Callers also
  /// guard the returned execution's entrypoints with this exact binding.
  Future<OrchestrationExecution> materialize(
    OrchestrationStrategyHostContext context,
  ) async {
    void validateContext() {
      validateBinding();
      if (context.session.strategyId != strategyId) {
        throw ArgumentError('Session and contribution strategies must match.');
      }
      if (context.session.id != context.host.sessionId) {
        throw ArgumentError('Host and Session identities must match.');
      }
      context.host.validateBinding();
    }

    validateContext();
    final OrchestrationExecution execution = await contribution.materialize(
      context,
    );
    try {
      validateContext();
    } on Object {
      try {
        await execution.close();
      } on Object {
        // A newly allocated stale execution must not mask validation failure.
      }
      rethrow;
    }
    return execution;
  }
}

final class OrchestrationStrategyUnavailable implements Exception {
  const OrchestrationStrategyUnavailable(this.strategyId);

  final OrchestrationStrategyId strategyId;

  @override
  String toString() =>
      'OrchestrationStrategyUnavailable: Strategy $strategyId is unavailable.';
}

final class AmbiguousOrchestrationStrategy implements Exception {
  AmbiguousOrchestrationStrategy(
    this.strategyId,
    Iterable<ExtensionId> extensionIds,
  ) : extensionIds = List<ExtensionId>.unmodifiable(
        List<ExtensionId>.of(extensionIds)
          ..sort((ExtensionId a, ExtensionId b) => a.value.compareTo(b.value)),
      );

  final OrchestrationStrategyId strategyId;
  final List<ExtensionId> extensionIds;

  @override
  String toString() =>
      'AmbiguousOrchestrationStrategy: Strategy $strategyId is contributed by '
      '${extensionIds.join(', ')}.';
}
