part of 'model_provider_host.dart';

// Keyed by the exact sealed snapshot, not its reconstructible identifiers.
// No binding, adapter, execution handle or second copy of output survives here.
final _origins =
    Expando<
      ({
        Session session,
        Object registration,
        String model,
        String scope,
        int coveredModels,
      })
    >();

List<ModelProviderReplay> _historicalReplay(
  ModelProviderCapabilityAdapter adapter,
  Session? session,
  Map<HistoricalExchange, RunActivitySnapshot> exchanges,
  List<SemanticModelInputItem> input,
) {
  if (exchanges.isEmpty) return const [];
  final result = <ModelProviderReplay>[];
  final budget = _ReplayBudget();
  var index = 0;
  const invalid = InvalidRunOperation(
    'Historical exchange does not match its source.',
  );
  SemanticModelInputItem take() {
    if (index >= input.length) throw invalid;
    return input[index++];
  }

  for (final entry in exchanges.entries) {
    final (:runId, :inputIndex, :throughSequence) = entry.key;
    final snapshot = entry.value;
    final completed = snapshot.state == RunState.completed;
    final models = snapshot.models.takeWhile(
      (model) => model.startSequence <= throughSequence,
    );
    final count = models.length;
    if (snapshot.runId != runId ||
        index > inputIndex ||
        count == 0 ||
        (completed && count != snapshot.models.length)) {
      throw invalid;
    }
    index = inputIndex;
    final origin = _origins[snapshot];
    final eligible =
        origin != null &&
        identical(origin.session, session) &&
        identical(origin.registration, adapter._binding.registrationIdentity) &&
        origin.model == adapter.selectedModel &&
        origin.coveredModels >= count;
    final items = <ModelProviderReplayItem>[];
    // Terminal retention already validated unique occurrences, proposal
    // origins and tool changes across the *entire* snapshot, including suffix.
    final tools = {for (final t in snapshot.tools) t.proposalSequence: t};
    final rejected = {
      for (final r in snapshot.rejectedProposals) r.proposalSequence: r,
    };

    // Model starts are ordered. Require each batch to finish before the next
    // start and the last one to end exactly at the claimed occurrence.
    var end = snapshot.lifecycle.first.sequence;
    for (final model in models) {
      final answer = completed && identical(model, snapshot.models.last);
      final terminal = model.terminalSequence;
      if (model.startSequence <= end ||
          terminal == null ||
          terminal > throughSequence ||
          (model.settlement != ModelSettlement.completed &&
              !(answer && model.settlement == ModelSettlement.refused))) {
        throw invalid;
      }
      end = terminal;
      final start = index;
      // Native-only peers consume no portable position, including at turn end.
      for (final output in model.outputs) {
        final position = index;
        final String? id;
        final ModelNativeEnvelope? metadata;
        switch (output.item) {
          case final ModelNativeOutput item:
            id = item.providerItemId;
            metadata = item.providerNativeMetadata;
          case final ModelTextOutput item:
            final base = take();
            if (base is! SemanticMessageInput ||
                base.role != SemanticMessageRole.assistant ||
                base.content != item.content ||
                base.providerItemId != null ||
                base.providerNativeMetadata != null) {
              throw invalid;
            }
            id = item.providerItemId;
            metadata = item.providerNativeMetadata;
          case final ModelToolProposalOutput item:
            final base = take();
            if (base is! SemanticToolProposalInput ||
                base.providerItemId != null ||
                base.providerNativeMetadata != null ||
                base.proposal.alias != item.proposal.alias ||
                base.proposal.providerCallId != item.proposal.providerCallId ||
                jsonEncode(base.proposal.arguments) !=
                    jsonEncode(item.proposal.arguments)) {
              throw invalid;
            }
            id = item.providerItemId;
            metadata = item.providerNativeMetadata;
        }
        if (!eligible || (id == null && metadata == null)) continue;
        budget.charge(id);
        if (metadata != null) {
          budget.charge(metadata.kind);
          budget.charge(metadata.compatibility);
          budget.charge(metadata.data);
        }
        items.add(
          ModelProviderReplayItem(
            inputIndex: position,
            independent: output.item is ModelNativeOutput,
            itemId: id,
            nativeMetadata: _toProviderNativeEnvelope(metadata),
          ),
        );
      }
      final calls = <String>{};
      for (final output in model.outputs) {
        if (output.item case ModelToolProposalOutput(:final proposal)) {
          if (answer || !calls.add(proposal.providerCallId)) throw invalid;
          final reply = take();
          final tool = tools[output.sequence];
          final rejection = rejected[output.sequence];
          if (tool != null) {
            final outcome = tool.outcome;
            if (tool.preparedSequence <= end ||
                outcome == null ||
                reply is! SemanticToolOutcomeInput ||
                reply.providerCallId != proposal.providerCallId ||
                reply.outcome.modelContent != outcome.modelContent ||
                reply.outcome.disposition != outcome.disposition ||
                reply.outcome.effectCertainty != outcome.effectCertainty ||
                reply.outcome.failureKind != outcome.failureKind) {
              throw invalid;
            }
            end = tool.changes.last.sequence;
          } else {
            if (rejection == null ||
                rejection.sequence <= end ||
                reply is! SemanticToolProposalFailureInput ||
                reply.failure.providerCallId != proposal.providerCallId ||
                reply.failure.alias != proposal.alias ||
                reply.failure.kind != rejection.kind ||
                reply.failure.message != rejection.message) {
              throw invalid;
            }
            end = rejection.sequence;
          }
        }
      }
      if (answer ? index == start : calls.isEmpty) throw invalid;
    }
    if (end != throughSequence) throw invalid;
    if (eligible && items.isNotEmpty) {
      budget.charge(origin.scope);
      result.add(ModelProviderReplay(scope: origin.scope, items: items));
    }
  }
  return result;
}

// The portable read did not have to copy these values. Bound aggregate work
// before copying them; generated transport still checks the whole encoded
// request including escaping, fields, portable input, instructions and tools.
final class _ReplayBudget {
  int _nodes = adelePluginBackendJsonMaxNodes;
  int _bytes = maximumBackendHostFrameLength;

  void charge(Object? value) {
    if (value is String) _bytes -= value.length;
    if (--_nodes < 0 || _bytes < 0) {
      throw const ModelInvocationContractException(
        'Historical replay exceeds the inference transport limit.',
      );
    }
    if (value is Map<String, Object?>) {
      for (final entry in value.entries) {
        _bytes -= entry.key.length;
        charge(entry.value);
      }
    } else if (value is List<Object?>) {
      value.forEach(charge);
    }
  }
}
