/// Common plugin-facing model-provider capability contract.
library;

import 'package:adele_capabilities/adele_capabilities.dart' as capabilities;
import 'package:adele_contract/adele_contract.dart';

part 'adele_model_provider.g.dart';

final capabilities.CapabilityKey modelProviderCapability =
    capabilities.CapabilityKey(
      id: capabilities.CapabilityId('dev.adele.model.provider'),
      majorVersion: 1,
    );

enum ModelProviderMessageRole { user, assistant }

enum ModelProviderInputKind { message, toolProposal, toolOutcome, nativeItem }

enum ModelProviderContentKind { text }

enum ModelProviderToolOutcomeStatus {
  success,
  rejected,
  failed,
  cancelled,
  indeterminate,
}

enum ModelProviderToolChoice { auto, none }

/// Requested reasoning effort, not a guarantee of provider/model support.
enum ModelReasoningEffort { none, minimal, low, medium, high, xhigh, max }

enum ModelProviderEventKind { observation, output, terminal }

enum ModelProviderObservationKind { textDelta }

enum ModelProviderOutputKind { text, toolProposal, nativeItem }

enum ModelProviderSettlement { completed, incomplete, refused, failed }

enum ModelProviderIncompleteReason { outputLimit, contextLimit, other }

enum ModelProviderFailureKind {
  invalidRequest,
  unsupportedRequest,
  authentication,
  permission,
  rateLimited,
  unavailable,
  capacity,
  transport,
  malformedResponse,
  providerFailure,
  unknown,
}

@AdeleValue('modelProvider.nativeEnvelope')
final class ModelProviderNativeEnvelope {
  ModelProviderNativeEnvelope({
    required this.kind,
    required Map<String, Object?> compatibility,
    required Map<String, Object?> data,
  }) : compatibility = adeleSnapshotJsonMap(compatibility),
       data = adeleSnapshotJsonMap(data) {
    _requireNonEmpty(kind, 'Native state kind');
  }

  final String kind;
  final Map<String, Object?> compatibility;
  final Map<String, Object?> data;
}

/// Provider-selected display data, separate from opaque native replay state.
@AdeleValue('modelProvider.nativePresentation')
final class ModelProviderNativePresentation {
  ModelProviderNativePresentation({
    required this.kind,
    required this.compactText,
    required Map<String, Object?> data,
  }) : data = adeleSnapshotJsonMap(data) {
    _requireNonEmpty(kind, 'Native presentation kind');
    _requireNonEmpty(compactText, 'Native presentation compact text');
  }

  final String kind;
  final String compactText;
  final Map<String, Object?> data;
}

@AdeleValue('modelProvider.content')
final class ModelProviderContent {
  ModelProviderContent({required this.kind, required this.text}) {
    if (kind == ModelProviderContentKind.text && text.isEmpty) {
      throw const FormatException('Text content must not be empty.');
    }
  }

  final ModelProviderContentKind kind;
  final String text;
}

@AdeleValue('modelProvider.message')
final class ModelProviderMessage {
  ModelProviderMessage({
    required this.role,
    required List<ModelProviderContent> content,
  }) : content = List<ModelProviderContent>.unmodifiable(content) {
    if (content.isEmpty) {
      throw const FormatException('A message requires content.');
    }
  }

  final ModelProviderMessageRole role;
  final List<ModelProviderContent> content;
}

@AdeleValue('modelProvider.toolProposal')
final class ModelProviderToolProposal {
  ModelProviderToolProposal({
    required this.callId,
    required this.name,
    required Map<String, Object?> arguments,
  }) : arguments = adeleSnapshotJsonMap(arguments) {
    _requireNonEmpty(callId, 'Provider call ID');
    _requireNonEmpty(name, 'Tool name');
  }

  final String callId;
  final String name;
  final Map<String, Object?> arguments;
}

@AdeleValue('modelProvider.toolOutcome')
final class ModelProviderToolOutcome {
  ModelProviderToolOutcome({
    required this.callId,
    required this.status,
    required this.content,
  }) {
    _requireNonEmpty(callId, 'Provider call ID');
    _requireNonEmpty(content, 'Tool outcome content');
  }

  final String callId;
  final ModelProviderToolOutcomeStatus status;
  final String content;
}

@AdeleValue('modelProvider.input')
final class ModelProviderInput {
  ModelProviderInput({
    required this.kind,
    required this.message,
    required this.toolProposal,
    required this.toolOutcome,
    required this.itemId,
    required this.nativeMetadata,
  }) {
    final int payloads =
        (message == null ? 0 : 1) +
        (toolProposal == null ? 0 : 1) +
        (toolOutcome == null ? 0 : 1);
    final bool nativeMatches =
        kind == ModelProviderInputKind.nativeItem && nativeMetadata != null;
    if ((nativeMatches ? 1 : 0) + payloads != 1 ||
        (kind == ModelProviderInputKind.message) != (message != null) ||
        (kind == ModelProviderInputKind.toolProposal) !=
            (toolProposal != null) ||
        (kind == ModelProviderInputKind.toolOutcome) != (toolOutcome != null) ||
        (kind == ModelProviderInputKind.nativeItem) != nativeMatches) {
      throw const FormatException(
        'Input kind must match exactly one input payload.',
      );
    }
    _requireOptionalNonEmpty(itemId, 'Provider item ID');
  }

  final ModelProviderInputKind kind;
  final ModelProviderMessage? message;
  final ModelProviderToolProposal? toolProposal;
  final ModelProviderToolOutcome? toolOutcome;
  final String? itemId;
  final ModelProviderNativeEnvelope? nativeMetadata;
}

@AdeleValue('modelProvider.tool')
final class ModelProviderTool {
  ModelProviderTool({
    required this.name,
    required this.description,
    required Map<String, Object?> argumentsSchema,
  }) : argumentsSchema = adeleSnapshotJsonMap(argumentsSchema) {
    _requireNonEmpty(name, 'Tool name');
    _requireNonEmpty(description, 'Tool description');
  }

  final String name;
  final String description;
  final Map<String, Object?> argumentsSchema;
}

/// Ephemeral Session routing/cache locality with separate Run-local state.
///
/// The caller supplies a secure opaque [id] for one live Session execution owner,
/// retaining it across that Session's Runs. Each new Run starts with null [state]
/// and retains returned state only with its exact provider binding and model.
/// State must not cross Run boundaries even when the routing identity is shared.
/// A standalone single-Run caller may allocate its own fresh routing identity.
/// Providers may ignore this hint: it grants no authority, supplies no input,
/// and does not guarantee cache residency. Neither identity nor state belongs in
/// durable storage, history, terminal execution evidence, or ordinary logs.
@AdeleValue('modelProvider.affinity')
final class ModelProviderAffinity {
  ModelProviderAffinity({required this.id, required this.state}) {
    _requireNonEmpty(id, 'Model request affinity ID');
  }

  final String id;
  final ModelProviderNativeEnvelope? state;
}

/// Candidate native additions to one historical exchange (a whole completed
/// conversation or the resolved prefix of a failed or cancelled Run). Only the
/// originating provider can decide whether its live submission still matches
/// [scope]. Reject incompatible exchanges as a unit, not item by item.
@AdeleValue('modelProvider.replay')
final class ModelProviderReplay {
  ModelProviderReplay({
    required this.scope,
    required List<ModelProviderReplayItem> items,
  }) : items = List.unmodifiable(items) {
    _requireNonEmpty(scope, 'Historical replay scope');
    if (items.isEmpty) throw const FormatException('Empty historical replay.');
  }

  final String scope;
  final List<ModelProviderReplayItem> items;
}

/// Insert an independent item before [inputIndex] (possibly the end), or
/// attach identity/metadata to that portable assistant output. Never replaces
/// text, arguments, call correlation, user input, or a tool outcome.
@AdeleValue('modelProvider.replayItem')
final class ModelProviderReplayItem {
  ModelProviderReplayItem({
    required this.inputIndex,
    required this.independent,
    required this.itemId,
    required this.nativeMetadata,
  }) {
    _requireOptionalNonEmpty(itemId, 'Historical provider item ID');
    if (inputIndex < 0 ||
        (nativeMetadata == null && (independent || itemId == null))) {
      throw const FormatException('Invalid historical replay item.');
    }
  }

  final int inputIndex;
  final bool independent;
  final String? itemId;
  final ModelProviderNativeEnvelope? nativeMetadata;
}

@AdeleValue('modelProvider.request')
final class ModelProviderRequest {
  ModelProviderRequest({
    required this.model,
    required this.instructions,
    required List<ModelProviderInput> input,
    required List<ModelProviderReplay> historicalReplay,
    required List<ModelProviderTool> tools,
    required this.toolChoice,
    required this.maxOutputTokens,
    required this.reasoningEffort,
    required Map<String, Object?> providerOptions,
    required this.nativeState,
    required this.affinity,
  }) : input = List<ModelProviderInput>.unmodifiable(input),
       historicalReplay = List.unmodifiable(historicalReplay),
       tools = List<ModelProviderTool>.unmodifiable(tools),
       providerOptions = adeleSnapshotJsonMap(providerOptions) {
    _requireNonEmpty(model, 'Selected model');
    if (maxOutputTokens != null && maxOutputTokens! <= 0) {
      throw const FormatException('Maximum output tokens must be positive.');
    }
    var next = 0;
    for (final replay in historicalReplay) {
      for (final item in replay.items) {
        final index = item.inputIndex;
        if (index < next || index > input.length) {
          throw const FormatException('Invalid historical replay ordering.');
        }
        next = index;
        if (item.independent) continue;
        final base = index < input.length ? input[index] : null;
        if (base == null ||
            base.itemId != null ||
            base.nativeMetadata != null ||
            (base.message?.role != ModelProviderMessageRole.assistant &&
                base.toolProposal == null)) {
          throw const FormatException('Invalid historical attachment target.');
        }
        next++;
      }
    }
  }

  final String model;
  final String instructions;
  final List<ModelProviderInput> input;
  final List<ModelProviderReplay> historicalReplay;

  /// Use only after capturing the actual submission context. Providers without
  /// explicit support use [input] unchanged.
  List<ModelProviderInput> inputWithReplay(
    bool Function(ModelProviderReplay) eligible,
  ) {
    if (historicalReplay.isEmpty) return input;
    final result = <ModelProviderInput>[];
    var next = 0;
    for (final replay in historicalReplay) {
      if (!eligible(replay)) continue;
      for (final item in replay.items) {
        result.addAll(input.getRange(next, item.inputIndex));
        next = item.inputIndex;
        final base = item.independent ? null : input[next++];
        result.add(
          ModelProviderInput(
            kind: base?.kind ?? ModelProviderInputKind.nativeItem,
            message: base?.message,
            toolProposal: base?.toolProposal,
            toolOutcome: null,
            itemId: item.itemId,
            nativeMetadata: item.nativeMetadata,
          ),
        );
      }
    }
    result.addAll(input.getRange(next, input.length));
    return List.unmodifiable(result);
  }

  final List<ModelProviderTool> tools;
  final ModelProviderToolChoice toolChoice;
  final int? maxOutputTokens;

  /// Null leaves effort unspecified; [ModelReasoningEffort.none] is explicit.
  /// Providers must honor an explicit effort or fail, never silently substitute.
  final ModelReasoningEffort? reasoningEffort;

  final Map<String, Object?> providerOptions;
  final ModelProviderNativeEnvelope? nativeState;
  final ModelProviderAffinity? affinity;
}

@AdeleValue('modelProvider.observation')
final class ModelProviderObservation {
  ModelProviderObservation({
    required this.kind,
    required this.textDelta,
    required this.itemId,
  }) {
    if (kind == ModelProviderObservationKind.textDelta) {
      if (textDelta.isEmpty) {
        throw const FormatException('Text delta must not be empty.');
      }
    }
    _requireOptionalNonEmpty(itemId, 'Provider item ID');
  }

  final ModelProviderObservationKind kind;
  final String textDelta;
  final String? itemId;
}

@AdeleValue('modelProvider.output')
final class ModelProviderOutput {
  ModelProviderOutput({
    required this.kind,
    required this.text,
    required this.toolProposal,
    required this.itemId,
    required this.nativeMetadata,
    required this.nativePresentation,
  }) {
    final bool textMatches =
        kind == ModelProviderOutputKind.text && text != null;
    final bool proposalMatches =
        kind == ModelProviderOutputKind.toolProposal && toolProposal != null;
    final bool nativeMatches =
        kind == ModelProviderOutputKind.nativeItem && nativeMetadata != null;
    if ((textMatches ? 1 : 0) +
                (proposalMatches ? 1 : 0) +
                (nativeMatches ? 1 : 0) !=
            1 ||
        (text != null && !textMatches) ||
        (toolProposal != null && !proposalMatches) ||
        (kind == ModelProviderOutputKind.nativeItem) != nativeMatches) {
      throw const FormatException(
        'Output kind must match exactly one output payload.',
      );
    }
    if (text != null && text!.isEmpty) {
      throw const FormatException('Completed text must not be empty.');
    }
    if (nativePresentation != null &&
        kind != ModelProviderOutputKind.nativeItem) {
      throw const FormatException(
        'Only native output may include native presentation.',
      );
    }
    _requireOptionalNonEmpty(itemId, 'Provider item ID');
  }

  final ModelProviderOutputKind kind;
  final String? text;
  final ModelProviderToolProposal? toolProposal;
  final String? itemId;
  final ModelProviderNativeEnvelope? nativeMetadata;
  final ModelProviderNativePresentation? nativePresentation;
}

@AdeleValue('modelProvider.failure')
final class ModelProviderFailure {
  ModelProviderFailure({
    required this.kind,
    required this.providerCode,
    required this.providerMessage,
    required Map<String, Object?> providerDetails,
  }) : providerDetails = adeleSnapshotJsonMap(providerDetails) {
    _requireOptionalNonEmpty(providerCode, 'Provider failure code');
    _requireOptionalNonEmpty(providerMessage, 'Provider failure message');
  }

  final ModelProviderFailureKind kind;
  final String? providerCode;
  final String? providerMessage;
  final Map<String, Object?> providerDetails;
}

@AdeleValue('modelProvider.usage')
final class ModelProviderUsage {
  ModelProviderUsage({
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required Map<String, Object?> providerDetails,
  }) : providerDetails = adeleSnapshotJsonMap(providerDetails) {
    for (final int? count in <int?>[
      inputTokens,
      outputTokens,
      cacheReadTokens,
      cacheWriteTokens,
    ]) {
      if (count != null && count < 0) {
        throw const FormatException('Usage counts must not be negative.');
      }
    }
  }

  final int? inputTokens;
  final int? outputTokens;
  final int? cacheReadTokens;
  final int? cacheWriteTokens;
  final Map<String, Object?> providerDetails;
}

@AdeleValue('modelProvider.terminal')
final class ModelProviderTerminal {
  ModelProviderTerminal({
    required this.settlement,
    required this.incompleteReason,
    required this.failure,
    required this.providerStopReason,
    required this.usage,
    required this.effectiveModel,
    required this.responseId,
    required this.requestId,
    required this.nativeState,
    required this.affinityState,
    required this.replayScope,
  }) {
    _requireOptionalNonEmpty(replayScope, 'Historical replay scope');
    if (replayScope != null &&
        settlement != ModelProviderSettlement.completed &&
        settlement != ModelProviderSettlement.refused) {
      throw const FormatException(
        'Unsettled output cannot opt into historical replay.',
      );
    }
    if ((settlement == ModelProviderSettlement.failed) != (failure != null)) {
      throw const FormatException(
        'Only failed settlement requires a failure classification.',
      );
    }
    if ((settlement == ModelProviderSettlement.incomplete) !=
        (incompleteReason != null)) {
      throw const FormatException(
        'Only incomplete settlement requires an incomplete reason.',
      );
    }
    _requireOptionalNonEmpty(providerStopReason, 'Provider stop reason');
    _requireOptionalNonEmpty(effectiveModel, 'Effective model');
    _requireOptionalNonEmpty(responseId, 'Provider response ID');
    _requireOptionalNonEmpty(requestId, 'Provider request ID');
  }

  final ModelProviderSettlement settlement;
  final ModelProviderIncompleteReason? incompleteReason;
  final ModelProviderFailure? failure;
  final String? providerStopReason;
  final ModelProviderUsage? usage;
  final String? effectiveModel;
  final String? responseId;
  final String? requestId;
  final ModelProviderNativeEnvelope? nativeState;

  /// Private turn state for the next request in the same Run, not the next Run.
  ///
  /// This is not native conversation continuation or terminal execution evidence.
  /// A caller that supplied affinity retains this value only in its Run adapter;
  /// null clears it. A new Run starts null even with the same Session routing ID.
  final ModelProviderNativeEnvelope? affinityState;

  /// Explicit opt-in for this invocation's output items only. An opaque,
  /// nonsecret live compatibility label, not a credential or continuation.
  /// Keep out of activity, durable evidence, strategy results and logs.
  final String? replayScope;
}

@AdeleValue('modelProvider.event')
final class ModelProviderEvent {
  ModelProviderEvent({
    required this.kind,
    required this.observation,
    required this.output,
    required this.terminal,
  }) {
    final int payloads =
        (observation == null ? 0 : 1) +
        (output == null ? 0 : 1) +
        (terminal == null ? 0 : 1);
    if (payloads != 1 ||
        (kind == ModelProviderEventKind.observation) != (observation != null) ||
        (kind == ModelProviderEventKind.output) != (output != null) ||
        (kind == ModelProviderEventKind.terminal) != (terminal != null)) {
      throw const FormatException(
        'Event kind must match exactly one category payload.',
      );
    }
  }

  final ModelProviderEventKind kind;
  final ModelProviderObservation? observation;
  final ModelProviderOutput? output;
  final ModelProviderTerminal? terminal;
}

@AdeleService('modelProvider')
abstract interface class ModelProviderService {
  @AdeleMethod('invoke')
  Stream<ModelProviderEvent> invoke(ModelProviderRequest request);
}

/// Contract/backend failure only; provider API outcomes use failed terminals.
@AdeleFailure('modelProvider.contractFailure')
final class ModelProviderContractFailure implements Exception {
  const ModelProviderContractFailure({
    required this.code,
    required this.message,
    required this.details,
  });

  final String code;
  final String message;
  final Map<String, Object?> details;

  @override
  String toString() => 'ModelProviderContractFailure($code): $message';
}

void _requireNonEmpty(String value, String label) {
  if (value.trim().isEmpty) throw FormatException('$label must not be empty.');
}

void _requireOptionalNonEmpty(String? value, String label) {
  if (value != null) _requireNonEmpty(value, label);
}
