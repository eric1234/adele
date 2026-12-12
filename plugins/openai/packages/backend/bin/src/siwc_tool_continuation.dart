import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_catalog_projection.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

const _preferredModel = 'gpt-6.2-sol';
const _echo = 'adele_validation_echo';
const _value = 'adele-validation';
final _tools = [
  ModelProviderTool(
    name: _echo,
    description: 'Return a local validation receipt.',
    argumentsSchema: const {
      'type': 'object',
      'properties': {
        'value': {
          'type': 'string',
          'enum': [_value],
        },
      },
      'required': ['value'],
      'additionalProperties': false,
    },
  ),
  ModelProviderTool(
    name: 'adele_validation_ping',
    description: 'Check validation readiness without generating a receipt.',
    argumentsSchema: const {
      'type': 'object',
      'properties': <String, Object?>{},
      'additionalProperties': false,
    },
  ),
];

/// Owns one bounded provider-level proof, not a general-purpose tool executor.
final class SiwcToolContinuation {
  SiwcToolContinuation({SiwcHttp? catalogHttp}) : _catalogHttp = catalogHttp;

  final SiwcHttp? _catalogHttp;
  SiwcModelCatalog? _catalog;
  OpenAiModelProvider? _provider;
  SiwcFailure? _stopped;
  final _stopSignal = Completer<void>();

  void cancel() => _stop(SiwcFailure.cancelled);

  void _stop(SiwcFailure reason) {
    if (_stopped != null) return;
    _stopped = reason;
    _stopSignal.complete();
    _catalog?.close();
    _provider?.close();
  }

  Future<void> run(
    SiwcAuthBinding authorization, {
    required void Function(String) onDiagnostic,
    String? model,
    HttpClient? httpClient,
    Duration deadline = const Duration(minutes: 3),
  }) async {
    var stage = 'discovery';
    void report(String condition) =>
        onDiagnostic('Tool validation: stage=$stage condition=$condition');
    Never reject(String condition, SiwcFailure failure) {
      report(condition);
      throw failure;
    }

    void checkActive() {
      if (_stopped case final reason?) throw reason;
    }

    final timer = Timer(deadline, () => _stop(SiwcFailure.deadline));
    try {
      checkActive();
      final session = await Future.any([
        authorization.acquire(),
        _stopSignal.future.then<SiwcSession>((_) => throw _stopped!),
      ]);
      checkActive();
      final catalog = _catalog = SiwcModelCatalog(
        authorization,
        http: _catalogHttp,
      );
      final snapshot = await catalog.listModels();
      checkActive();
      authorization.accessToken(session);
      final selected = selectSiwcCatalogModel(
        snapshot,
        model: model,
        preferredModel: _preferredModel,
        onDiagnostic: onDiagnostic,
      );
      checkActive();
      final provider = _provider = OpenAiModelProvider.siwc(
        authorization: authorization,
        httpClient: httpClient,
      );
      // OpenAI's reasoning guide demonstrates medium with this exact Sol. A
      // different advertised slug is not evidence for that effort or summaries.
      final effort = selected == _preferredModel
          ? ModelReasoningEffort.medium
          : null;
      final input = [
        ModelProviderInput(
          kind: ModelProviderInputKind.message,
          message: _message(
            ModelProviderMessageRole.user,
            'Validate tool continuation.',
          ),
          toolProposal: null,
          toolOutcome: null,
          itemId: null,
          nativeMetadata: null,
        ),
      ];
      Future<List<ModelProviderOutput>> invoke(
        ModelProviderToolChoice choice,
      ) async {
        checkActive();
        report(
          'request-start requested=$selected effort=${effort?.name ?? 'unspecified'}',
        );
        final request = ModelProviderRequest(
          historicalReplay: const [],
          model: selected,
          instructions:
              'First call $_echo with value "$_value". Do not call other tools. '
              'After receiving tool results, reply with exactly the receipt text from each result, '
              'one per line in call order, without formatting or further calls.',
          input: input,
          tools: _tools,
          toolChoice: choice,
          maxOutputTokens: null,
          reasoningEffort: effort,
          providerOptions: const {},
          nativeState: null,
          affinity: null,
        );
        final outputs = <ModelProviderOutput>[];
        ModelProviderTerminal? terminal;
        var retainedSize = 0;
        await for (final event in provider.invoke(request)) {
          checkActive();
          if (terminal != null) {
            reject('event-after-terminal', SiwcFailure.malformedResponse);
          }
          if (event.terminal case final t?) terminal = t;
          if (event.output case final output?) {
            // Ignore deltas; cap completed items retained for this tiny proof.
            retainedSize +=
                (output.text?.length ?? 0) +
                (output.itemId?.length ?? 0) +
                jsonEncode(output.nativeMetadata?.data).length;
            if (output.toolProposal case final p?) {
              retainedSize +=
                  p.name.length +
                  p.callId.length +
                  jsonEncode(p.arguments).length;
            }
            if (outputs.length >= 32 || retainedSize > 1024 * 1024) {
              reject('output-limit', SiwcFailure.incomplete);
            }
            outputs.add(output);
          }
        }
        checkActive();
        if (terminal == null) {
          reject('missing-terminal', SiwcFailure.incomplete);
        }
        if (terminal.settlement != ModelProviderSettlement.completed) {
          final failure = terminal.failure;
          reject(
            _terminalEvidence(terminal, session),
            siwcServiceFailure({'code': failure?.providerCode}) ??
                (failure == null
                    ? SiwcFailure.incomplete
                    : SiwcFailure.providerFailure),
          );
        }
        final effective = terminal.effectiveModel;
        if (effective == null) {
          reject('model-not-reported', SiwcFailure.incomplete);
        }
        if (!session.safeModelId(effective)) {
          reject('invalid-model', SiwcFailure.malformedResponse);
        }
        report('completed service-reported=$effective');
        return outputs;
      }

      stage = 'proposal';
      final outputs = await invoke(ModelProviderToolChoice.auto);
      final proposals = outputs.map((o) => o.toolProposal).nonNulls;
      final receipts = <String>[];
      var native = 0;
      var encrypted = 0;
      if (proposals.isEmpty) reject('no-proposal', SiwcFailure.incomplete);
      final seen = <String>{};
      for (final proposal in proposals) {
        if (proposal.name != _echo ||
            proposal.arguments.length != 1 ||
            proposal.arguments['value'] != _value ||
            !seen.add(proposal.callId)) {
          reject('unexpected-proposal', SiwcFailure.malformedResponse);
        }
      }
      input.addAll(outputs.map(_replay));
      for (final output in outputs.where(
        (o) => o.kind == ModelProviderOutputKind.nativeItem,
      )) {
        native++;
        final item = output.nativeMetadata!.data['item'];
        if (item case {
          'type': 'reasoning',
          'encrypted_content': final String content,
        } when content.isNotEmpty) {
          encrypted++;
        }
      }
      for (final proposal in proposals) {
        // Deterministic per actual call, not a marker supplied to the model
        // by the initial prompt, schema or tool arguments.
        final digest = sha256.convert(
          utf8.encode('${proposal.callId}:$_value'),
        );
        final receipt = 'ADELE-${digest.toString().substring(0, 16)}';
        receipts.add(receipt);
        input.add(
          ModelProviderInput(
            kind: ModelProviderInputKind.toolOutcome,
            toolOutcome: ModelProviderToolOutcome(
              callId: proposal.callId,
              status: ModelProviderToolOutcomeStatus.success,
              content: receipt,
            ),
            message: null,
            toolProposal: null,
            itemId: null,
            nativeMetadata: null,
          ),
        );
      }
      report(
        'validated proposals=${receipts.length} native-items=$native encrypted-reasoning=$encrypted',
      );
      stage = 'continuation';
      final finalOutputs = await invoke(ModelProviderToolChoice.none);
      if (finalOutputs.any((o) => o.toolProposal != null)) {
        reject('unexpected-proposal', SiwcFailure.incomplete);
      }
      // A completed commentary/preamble is replayable but is not a final
      // answer. Older models may legitimately return an unphased message.
      final answer = finalOutputs
          .where(
            (o) => switch (o.nativeMetadata?.data['phase']) {
              null || 'final_answer' => true,
              _ => false,
            },
          )
          .map((o) => o.text)
          .nonNulls
          .join()
          .trim();
      if (answer != receipts.join('\n')) {
        reject('outcome-not-confirmed', SiwcFailure.incomplete);
      }
      report(
        'outcome-confirmed invocations=2 outcomes=${receipts.length} '
        'native-items-replayed=$native encrypted-reasoning-replayed=$encrypted',
      );
    } catch (_) {
      // Closing discovery or an active invocation is cancellation, not merely
      // timing out its Future and leaving the work running.
      if (_stopped case final reason?) {
        report(reason.name);
        throw reason;
      }
      rethrow;
    } finally {
      timer.cancel();
      _provider?.close();
      _provider = null;
      _catalog?.close();
      _catalog = null;
    }
  }
}

// These fields are classified/sanitized by the actual SIWC provider. Do not
// print arbitrary details, service messages, output, native items or arguments.
String _terminalEvidence(ModelProviderTerminal terminal, SiwcSession session) {
  final failure = terminal.failure;
  final details = failure?.providerDetails;
  final status = details?['status'];
  return [
    terminal.settlement.name,
    if (failure != null) 'kind=${failure.kind.name}',
    for (final entry in {
      'code': failure?.providerCode,
      'param': details?['param'],
      'transport-stage': details?['transportStage'],
      'request-id': terminal.requestId,
    }.entries)
      if (session.safeModelId(entry.value)) '${entry.key}=${entry.value}',
    if (status is int && status >= 100 && status <= 599) 'status=$status',
    if (details?['httpAttemptCount'] case final int attempts)
      'http-attempts=$attempts',
    if (details?['transportRetryCount'] case final int retries)
      'transport-retries=$retries',
  ].join(' ');
}

ModelProviderMessage _message(ModelProviderMessageRole role, String text) =>
    ModelProviderMessage(
      role: role,
      content: [
        ModelProviderContent(kind: ModelProviderContentKind.text, text: text),
      ],
    );

ModelProviderInput _replay(ModelProviderOutput o) => ModelProviderInput(
  kind: switch (o.kind) {
    ModelProviderOutputKind.text => ModelProviderInputKind.message,
    ModelProviderOutputKind.nativeItem => ModelProviderInputKind.nativeItem,
    ModelProviderOutputKind.toolProposal => ModelProviderInputKind.toolProposal,
  },
  message: o.text == null
      ? null
      : _message(ModelProviderMessageRole.assistant, o.text!),
  toolProposal: o.toolProposal,
  toolOutcome: null,
  itemId: o.itemId,
  nativeMetadata: o.nativeMetadata,
);
