import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart'
    show adelePluginBackendJsonMaxNodes;
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

part 'model_provider_replay.dart';

/// An opaque live Session routing identity, without provider state or authority.
final class ModelProviderRoutingAffinity {
  ModelProviderRoutingAffinity() : _id = _newAffinityId();

  final String _id;
}

/// One live Run's model adapter; never reuse it for another Run or Session.
/// Provider state remains private to this exact binding and selected model;
/// only the routing identity may be shared by fresh adapters for one Session.
final class ModelProviderCapabilityAdapter implements ModelPort {
  /// Without [routingAffinity], a standalone Run receives a fresh identity.
  ModelProviderCapabilityAdapter(
    this._binding, {
    required String selectedModel,
    this.maxOutputTokens,
    this.reasoningEffort,
    this.toolChoice = ModelProviderToolChoice.auto,
    Map<String, Object?> providerOptions = const <String, Object?>{},
    ModelProviderRoutingAffinity? routingAffinity,
  }) : selectedModel = _requireNonEmpty(selectedModel, 'Selected model'),
       providerOptions = _freezeJsonMap(providerOptions),
       _routingAffinity = routingAffinity ?? ModelProviderRoutingAffinity();

  final ProviderBinding _binding;
  final String selectedModel;
  final int? maxOutputTokens;
  final ModelReasoningEffort? reasoningEffort;
  final ModelProviderToolChoice toolChoice;
  final Map<String, Object?> providerOptions;
  final ModelProviderRoutingAffinity _routingAffinity;
  ModelProviderNativeEnvelope? _affinityState;
  int _invocationCount = 0;
  final _scopes = Expando<String>();

  /// Called only after the host seals this Run's exact terminal snapshot.
  /// Selections always start with the first invocation. A gap or owner change
  /// therefore ends eligibility even if a later invocation opts back in.
  void retainReplayOrigin(Session session, RunActivitySnapshot snapshot) {
    String? scope;
    var coveredModels = 0;
    for (final model in snapshot.models) {
      final metadata = model.metadata;
      final current = metadata == null ? null : _scopes[metadata];
      if (current == null || (scope != null && current != scope)) break;
      scope = current;
      coveredModels++;
    }
    if (scope != null &&
        (snapshot.state != RunState.completed ||
            coveredModels == snapshot.models.length)) {
      _origins[snapshot] = (
        session: session,
        registration: _binding.registrationIdentity,
        model: selectedModel,
        scope: scope,
        coveredModels: coveredModels,
      );
    }
  }

  ProviderDescriptor get provider => _binding.provider;
  int get invocationCount => _invocationCount;

  @override
  Stream<ModelEvent> invoke(
    SemanticModelRequest request, {
    Session? session,
    Map<HistoricalExchange, RunActivitySnapshot> exchanges = const {},
  }) {
    late final StreamController<ModelEvent> controller;
    StreamSubscription<ModelProviderEvent>? subscription;
    Completer<void>? transportCancellation;
    bool transportCancellationStarted = false;
    bool transportSetupComplete = false;
    bool consumerPaused = false;
    bool adapterCloseInitiated = false;
    bool semanticTerminal = false;
    bool settled = false;

    Future<void> requestTransportCancellation() {
      final Completer<void> cancellation = transportCancellation ??=
          Completer<void>();
      if (transportCancellationStarted) return cancellation.future;
      final StreamSubscription<ModelProviderEvent>? current = subscription;
      if (current == null) {
        if (transportSetupComplete) cancellation.complete();
        return cancellation.future;
      }
      transportCancellationStarted = true;
      current.cancel().then(
        cancellation.complete,
        onError: cancellation.completeError,
      );
      return cancellation.future;
    }

    void containSettledTransportCancellation() {
      unawaited(
        requestTransportCancellation().then<void>(
          (_) {},
          onError: (_, _) {
            // Semantic terminal is authoritative; cleanup cannot replace it.
          },
        ),
      );
    }

    void closeAdapterStream() {
      adapterCloseInitiated = true;
      unawaited(controller.close());
    }

    void fail(Object error, StackTrace stackTrace) {
      if (settled) return;
      settled = true;
      controller.add(
        ModelInvocationFailedEvent(
          invocationId: request.invocationId,
          error: error,
          stackTrace: stackTrace,
        ),
      );
      closeAdapterStream();
    }

    controller = StreamController<ModelEvent>(
      sync: true,
      onListen: () {
        try {
          final invocation = ++_invocationCount;
          // Consume before dispatch: cancellation, encoding/transport failure
          // or a missing terminal must not reuse an older turn's state.
          final state = _affinityState;
          _affinityState = null;
          final ModelProviderService client = ModelProviderServiceClient(
            _binding.streamChannel,
          );
          final StreamSubscription<ModelProviderEvent> created = client
              .invoke(
                _toProviderRequest(request, this, session, exchanges, state),
              )
              .listen(
                (ModelProviderEvent event) {
                  if (settled || semanticTerminal) return;
                  try {
                    switch (event.kind) {
                      case ModelProviderEventKind.observation:
                        controller.add(
                          ModelObservationEvent(
                            invocationId: request.invocationId,
                            observation: _toModelObservation(
                              event.observation!,
                            ),
                          ),
                        );
                      case ModelProviderEventKind.output:
                        controller.add(
                          ModelOutputItemCompleted(
                            invocationId: request.invocationId,
                            item: _toModelOutput(event.output!),
                          ),
                        );
                      case ModelProviderEventKind.terminal:
                        final ModelTerminalEvent terminal = _toModelTerminal(
                          request.invocationId,
                          event.terminal!,
                        );
                        if (terminal is ModelInvocationSettledEvent) {
                          _scopes[terminal.metadata] =
                              event.terminal!.replayScope;
                        }
                        // Only the latest invocation can supply the next hint.
                        if (invocation == _invocationCount) {
                          _affinityState = event.terminal!.affinityState;
                        }
                        semanticTerminal = true;
                        settled = true;
                        controller.add(terminal);
                        containSettledTransportCancellation();
                        closeAdapterStream();
                    }
                  } on Object catch (error, stackTrace) {
                    containSettledTransportCancellation();
                    fail(error, stackTrace);
                  }
                },
                onError: (Object error, StackTrace stackTrace) {
                  if (semanticTerminal) {
                    settled = true;
                    closeAdapterStream();
                  } else {
                    fail(error, stackTrace);
                  }
                },
                onDone: () {
                  if (settled) return;
                  if (!semanticTerminal) {
                    fail(
                      const ModelInvocationContractException(
                        'The provider stream ended without semantic terminal.',
                      ),
                      StackTrace.current,
                    );
                    return;
                  }
                  settled = true;
                  closeAdapterStream();
                },
              );
          subscription = created;
          transportSetupComplete = true;
          if (transportCancellation != null) {
            requestTransportCancellation();
          } else if (consumerPaused) {
            created.pause();
          }
        } on Object catch (error, stackTrace) {
          transportSetupComplete = true;
          fail(error, stackTrace);
          if (transportCancellation != null) requestTransportCancellation();
        }
      },
      onPause: () {
        consumerPaused = true;
        subscription?.pause();
      },
      onResume: () {
        consumerPaused = false;
        subscription?.resume();
      },
      onCancel: () async {
        if (adapterCloseInitiated) return;
        settled = true;
        await requestTransportCancellation();
      },
    );
    return controller.stream;
  }
}

ModelProviderRequest _toProviderRequest(
  SemanticModelRequest request,
  ModelProviderCapabilityAdapter adapter,
  Session? session,
  Map<HistoricalExchange, RunActivitySnapshot> exchanges,
  ModelProviderNativeEnvelope? affinityState,
) => ModelProviderRequest(
  model: adapter.selectedModel,
  instructions: renderInferenceInstructions(request.context),
  input: request.context.input.map(_toProviderInput).toList(growable: false),
  historicalReplay: _historicalReplay(
    adapter,
    session,
    exchanges,
    request.context.input,
  ),
  tools: request.tools.tools
      .map(
        (MaterializedTool tool) => ModelProviderTool(
          name: tool.modelDefinition.alias,
          description: tool.modelDefinition.description,
          argumentsSchema: tool.modelDefinition.argumentsSchema,
        ),
      )
      .toList(growable: false),
  toolChoice: adapter.toolChoice,
  maxOutputTokens: adapter.maxOutputTokens,
  reasoningEffort: adapter.reasoningEffort,
  providerOptions: adapter.providerOptions,
  // Invocation-native reuse needs explicit Session/Run ownership and
  // compatibility policy; canonical semantic replay remains authoritative.
  nativeState: null,
  affinity: ModelProviderAffinity(
    id: adapter._routingAffinity._id,
    state: affinityState,
  ),
);

String _newAffinityId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

ModelProviderInput _toProviderInput(
  SemanticModelInputItem item,
) => switch (item) {
  SemanticNativeInput(:final providerItemId, :final providerNativeMetadata) =>
    ModelProviderInput(
      kind: ModelProviderInputKind.nativeItem,
      itemId: providerItemId,
      message: null,
      toolProposal: null,
      toolOutcome: null,
      nativeMetadata: _toProviderNativeEnvelope(providerNativeMetadata),
    ),
  SemanticMessageInput(
    :final role,
    :final content,
    :final providerItemId,
    :final providerNativeMetadata,
  ) =>
    ModelProviderInput(
      kind: ModelProviderInputKind.message,
      itemId: providerItemId,
      message: ModelProviderMessage(
        role: switch (role) {
          SemanticMessageRole.user => ModelProviderMessageRole.user,
          SemanticMessageRole.assistant => ModelProviderMessageRole.assistant,
        },
        content: <ModelProviderContent>[
          ModelProviderContent(
            kind: ModelProviderContentKind.text,
            text: content,
          ),
        ],
      ),
      toolProposal: null,
      toolOutcome: null,
      nativeMetadata: _toProviderNativeEnvelope(providerNativeMetadata),
    ),
  SemanticToolProposalInput(
    :final proposal,
    :final providerItemId,
    :final providerNativeMetadata,
  ) =>
    ModelProviderInput(
      kind: ModelProviderInputKind.toolProposal,
      itemId: providerItemId,
      message: null,
      toolProposal: ModelProviderToolProposal(
        callId: proposal.providerCallId,
        name: proposal.alias,
        arguments: proposal.arguments,
      ),
      toolOutcome: null,
      nativeMetadata: _toProviderNativeEnvelope(providerNativeMetadata),
    ),
  SemanticToolOutcomeInput(:final providerCallId, :final outcome) =>
    ModelProviderInput(
      kind: ModelProviderInputKind.toolOutcome,
      itemId: null,
      message: null,
      toolProposal: null,
      toolOutcome: ModelProviderToolOutcome(
        callId: providerCallId,
        status: switch (outcome.disposition) {
          ToolOutcomeDisposition.success =>
            ModelProviderToolOutcomeStatus.success,
          ToolOutcomeDisposition.userRejected ||
          ToolOutcomeDisposition.policyDenied =>
            ModelProviderToolOutcomeStatus.rejected,
          ToolOutcomeDisposition.failure =>
            ModelProviderToolOutcomeStatus.failed,
          ToolOutcomeDisposition.cancelled =>
            ModelProviderToolOutcomeStatus.cancelled,
          ToolOutcomeDisposition.indeterminate =>
            ModelProviderToolOutcomeStatus.indeterminate,
        },
        content: outcome.modelContent,
      ),
      nativeMetadata: null,
    ),
  SemanticToolProposalFailureInput(:final failure) => ModelProviderInput(
    kind: ModelProviderInputKind.toolOutcome,
    itemId: null,
    message: null,
    toolProposal: null,
    toolOutcome: ModelProviderToolOutcome(
      callId: failure.providerCallId,
      status: ModelProviderToolOutcomeStatus.failed,
      content: failure.message,
    ),
    nativeMetadata: null,
  ),
};

ModelProviderNativeEnvelope? _toProviderNativeEnvelope(
  ModelNativeEnvelope? envelope,
) => envelope == null
    ? null
    : ModelProviderNativeEnvelope(
        kind: envelope.kind,
        compatibility: envelope.compatibility,
        data: envelope.data,
      );

ModelNativeEnvelope? _toKernelNativeEnvelope(
  ModelProviderNativeEnvelope? envelope,
) => envelope == null
    ? null
    : ModelNativeEnvelope(
        kind: envelope.kind,
        compatibility: envelope.compatibility,
        data: envelope.data,
      );

ModelObservation _toModelObservation(ModelProviderObservation observation) =>
    ModelTextDeltaObservation(
      observation.textDelta,
      providerItemId: observation.itemId,
    );

ModelOutputItem _toModelOutput(ModelProviderOutput output) =>
    switch (output.kind) {
      ModelProviderOutputKind.nativeItem => ModelNativeOutput(
        providerItemId: output.itemId,
        providerNativeMetadata: _toKernelNativeEnvelope(output.nativeMetadata)!,
        presentation: switch (output.nativePresentation) {
          final presentation? => ModelNativePresentation(
            kind: presentation.kind,
            compactText: presentation.compactText,
            data: presentation.data,
          ),
          null => null,
        },
      ),
      ModelProviderOutputKind.text => ModelTextOutput(
        output.text!,
        providerItemId: output.itemId,
        providerNativeMetadata: _toKernelNativeEnvelope(output.nativeMetadata),
      ),
      ModelProviderOutputKind.toolProposal => ModelToolProposalOutput(
        _toProviderToolProposal(output.toolProposal!),
        providerItemId: output.itemId,
        providerNativeMetadata: _toKernelNativeEnvelope(output.nativeMetadata),
      ),
    };

ProviderToolProposal _toProviderToolProposal(ModelProviderToolProposal call) =>
    ProviderToolProposal(
      providerCallId: call.callId,
      alias: call.name,
      arguments: call.arguments,
    );

ModelTerminalEvent _toModelTerminal(
  ModelInvocationId invocationId,
  ModelProviderTerminal terminal,
) {
  if (terminal.settlement == ModelProviderSettlement.failed) {
    final ModelProviderFailure failure = terminal.failure!;
    return ModelInvocationFailedEvent(
      invocationId: invocationId,
      error: ModelFailure(
        kind: _toModelFailureKind(failure.kind),
        providerCode: failure.providerCode,
        providerMessage: failure.providerMessage,
        providerDetails: failure.providerDetails,
      ),
      semanticTerminalMetadata: _toTerminalMetadata(terminal),
    );
  }
  return ModelInvocationSettledEvent(
    invocationId: invocationId,
    settlement: switch (terminal.settlement) {
      ModelProviderSettlement.completed => ModelSettlement.completed,
      ModelProviderSettlement.incomplete => ModelSettlement.incomplete,
      ModelProviderSettlement.refused => ModelSettlement.refused,
      ModelProviderSettlement.failed => throw StateError('Handled above.'),
    },
    incompleteReason: terminal.incompleteReason == null
        ? null
        : _toModelIncompleteReason(terminal.incompleteReason!),
    metadata: _toTerminalMetadata(terminal),
  );
}

ModelTerminalMetadata _toTerminalMetadata(ModelProviderTerminal terminal) =>
    ModelTerminalMetadata(
      effectiveModel: terminal.effectiveModel,
      providerResponseId: terminal.responseId,
      providerRequestId: terminal.requestId,
      providerStopReason: terminal.providerStopReason,
      usage: terminal.usage == null
          ? null
          : ModelUsage(
              inputTokens: terminal.usage!.inputTokens,
              outputTokens: terminal.usage!.outputTokens,
              cacheReadTokens: terminal.usage!.cacheReadTokens,
              cacheWriteTokens: terminal.usage!.cacheWriteTokens,
              providerDetails: terminal.usage!.providerDetails,
            ),
      providerNativeState: _toKernelNativeEnvelope(terminal.nativeState),
    );

ModelFailureKind _toModelFailureKind(
  ModelProviderFailureKind kind,
) => switch (kind) {
  ModelProviderFailureKind.invalidRequest => ModelFailureKind.invalidRequest,
  ModelProviderFailureKind.unsupportedRequest =>
    ModelFailureKind.unsupportedRequest,
  ModelProviderFailureKind.authentication => ModelFailureKind.authentication,
  ModelProviderFailureKind.permission => ModelFailureKind.permission,
  ModelProviderFailureKind.rateLimited => ModelFailureKind.rateLimited,
  ModelProviderFailureKind.unavailable => ModelFailureKind.unavailable,
  ModelProviderFailureKind.capacity => ModelFailureKind.capacity,
  ModelProviderFailureKind.transport => ModelFailureKind.transport,
  ModelProviderFailureKind.malformedResponse =>
    ModelFailureKind.malformedResponse,
  ModelProviderFailureKind.providerFailure => ModelFailureKind.providerFailure,
  ModelProviderFailureKind.unknown => ModelFailureKind.unknown,
};

ModelIncompleteReason _toModelIncompleteReason(
  ModelProviderIncompleteReason reason,
) => switch (reason) {
  ModelProviderIncompleteReason.outputLimit =>
    ModelIncompleteReason.outputLimit,
  ModelProviderIncompleteReason.contextLimit =>
    ModelIncompleteReason.contextLimit,
  ModelProviderIncompleteReason.other => ModelIncompleteReason.other,
};

String _requireNonEmpty(String value, String label) {
  if (value.trim().isEmpty) throw FormatException('$label must not be empty.');
  return value;
}

const int _jsonMaxDepth = 64;

Map<String, Object?> _freezeJsonMap(Map<String, Object?> source) =>
    _freezeJsonValue(source, 0, HashSet<Object>.identity())!
        as Map<String, Object?>;

Object? _freezeJsonValue(Object? value, int depth, Set<Object> active) {
  if (value == null || value is bool || value is String || value is int) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw const FormatException('Structured values require finite doubles.');
    }
    return value;
  }
  if (depth >= _jsonMaxDepth) {
    throw const FormatException('Structured value exceeds maximum depth 64.');
  }
  if (value is List<Object?>) {
    if (!active.add(value)) {
      throw const FormatException('Cyclic structured value.');
    }
    try {
      return List<Object?>.unmodifiable(
        value.map((Object? item) => _freezeJsonValue(item, depth + 1, active)),
      );
    } finally {
      active.remove(value);
    }
  }
  if (value is Map<String, Object?>) {
    if (!active.add(value)) {
      throw const FormatException('Cyclic structured value.');
    }
    try {
      return Map<String, Object?>.unmodifiable(
        value.map(
          (String key, Object? item) => MapEntry<String, Object?>(
            key,
            _freezeJsonValue(item, depth + 1, active),
          ),
        ),
      );
    } finally {
      active.remove(value);
    }
  }
  throw FormatException('Unsupported structured value: ${value.runtimeType}.');
}
