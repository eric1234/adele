import 'dart:async';

import 'package:openai_model_provider_backend/src/openai_response_observations.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';

const cacheComparisonModel = 'gpt-6.3-astra';
const _apiOutputLimit = 256;
final _responseId = RegExp(r'^resp_[A-Za-z0-9_-]+$');

/// Each caller supplies its own authorization and owns cancellation of the
/// dedicated HTTP client. No reference or prior response crosses pair runs.
Future<void> runCachePair(
  SiwcHttp http, {
  required bool apiKey,
  SiwcProbeSessionId? probeId,
  required String Function() authorize,
  required Future<void> Function()? validate,
  required bool Function(String) containsPrivateValue,
  required bool Function(String) safeModelId,
  required Future<void> cancelled,
  required void Function(String) onDiagnostic,
  required Timer Function(Duration, void Function()) startTimer,
}) async {
  final text = [
    for (var day = 1; day <= 160; day++)
      'Day $day: The boat crossed the lake under a clear sky.',
    'What crossed the lake? Reply with just one word.',
  ].join('\n');
  final body = {
    'model': cacheComparisonModel,
    'input': [
      {'role': 'user', 'content': text},
    ],
    'reasoning': {'effort': 'low'},
    'store': false,
    'stream': true,
    if (apiKey) 'max_output_tokens': _apiOutputLimit,
  };

  final sinceBaseline = Stopwatch();
  Future<_Completion> send(String? baseline) async {
    authorize();
    final repeat = baseline != null;
    final timing = repeat
        ? ' validated_baseline_to_repeat_start_ms=${sinceBaseline.elapsedMilliseconds}'
        : '';
    final mode = probeId == null ? '' : 'mode=siwc_session_id_header ';
    final prefix =
        'Cache: ${apiKey ? 'route=api_key ' : ''}$mode'
        'attempt=${repeat ? 2 : 1} comparison_requested=$repeat$timing';
    int? status;
    var submitting = false;
    var fieldRejected = false;
    final _Completion result;
    try {
      result = await http.postBoundProbe(
        apiKey: apiKey,
        probeId: probeId,
        authorize: () {
          final token = authorize();
          submitting = true;
          return token;
        },
        validate: validate,
        body: {
          ...body,
          if (repeat)
            'prompt_cache_options': {'comparison_response_id': baseline},
        },
        onStatus: (value) => status = value,
        onComparisonRejected: () => fieldRejected = true,
        consume: (stream) => readProbeText(
          stream,
          safeModelId: safeModelId,
          strict: true,
          checkResponseId: apiKey,
          project: (response, model) =>
              _Completion(response, model, containsPrivateValue, probeId),
        ),
      );
    } on SiwcFailure catch (failure) {
      if (!submitting) rethrow;
      final outcome = switch (status ?? 0) {
        >= 400 && < 500 =>
          fieldRejected ? 'comparison_rejected' : 'request_rejected',
        _ => failure.name,
      };
      onDiagnostic(
        '$prefix http=${status ?? 'unknown'} status=$outcome '
        'completed=false usage=unknown diagnostic=not_observed',
      );
      rethrow;
    }
    onDiagnostic('$prefix http=$status ${result.facts}');
    if (!result.expectedModel) throw SiwcFailure.unsupported;
    if (!result.validUsage || (apiKey && result.output! > _apiOutputLimit)) {
      throw SiwcFailure.incomplete;
    }
    authorize();
    return result;
  }

  final first = await send(null);
  if (first.id == null) throw SiwcFailure.malformedResponse;
  if (first.output! >= 500) throw SiwcFailure.incomplete;
  sinceBaseline.start();
  final ready = Completer<void>();
  final timer = startTimer(const Duration(seconds: 15), ready.complete);
  try {
    await Future.any([
      ready.future,
      cancelled.then<void>((_) => throw SiwcFailure.cancelled),
    ]);
  } finally {
    timer.cancel();
  }
  // send checks the original grant again before opening the repeat connection.
  final second = await send(first.id);
  if (first.output! + second.output! >= 1000) throw SiwcFailure.incomplete;
}

// Keep no response, generated text or reasoning. The only string copied from
// the wire is the private, bounded ID; never interpolate it into a report.
final class _Completion {
  _Completion(
    Map<String, Object?> response,
    String? model,
    bool Function(String) containsPrivateValue,
    SiwcProbeSessionId? probeId,
  ) : expectedModel = model == cacheComparisonModel {
    final rawId = response['id'];
    id =
        rawId is String &&
            rawId.length <= 256 &&
            _responseId.hasMatch(rawId) &&
            !containsPrivateValue(rawId) &&
            !(probeId?.reflectedIn(rawId) ?? false)
        ? rawId
        : null;
    final observed = openAiResponseObservations(response);
    final diagnostic =
        observed['promptCacheDiagnosticType'] ??
        (response.containsKey('prompt_cache_diagnostics')
            ? 'unrecognized'
            : 'omitted');
    final miss = diagnostic == 'cache_miss'
        ? ' reason=${observed['promptCacheDiagnosticReason'] ?? 'unrecognized'}'
              ' reusable=${observed['comparisonReusableTokens'] ?? 'unknown'}'
              ' missed=${observed['cacheMissedTokens'] ?? 'unknown'}'
        : '';

    var invalid = false;
    Map<String, Object?>? object(Object? value) {
      if (value == null) return null;
      if (value is Map<String, Object?>) return value;
      invalid = true;
      return null;
    }

    int? count(Object? value) {
      if (value == null) return null;
      if (value is int && value >= 0 && value <= 0x7fffffff) return value;
      invalid = true;
      return null;
    }

    final usage = object(response['usage']);
    final presence = response['usage'] == null
        ? 'absent'
        : usage == null
        ? 'invalid'
        : 'present';
    final details = object(usage?['input_tokens_details']);
    final ttl = object(details?['cache_write_tokens_details']);
    final input = count(usage?['input_tokens']);
    final out = count(usage?['output_tokens']);
    output = out;
    final total = count(usage?['total_tokens']);
    final reasoning = count(
      object(usage?['output_tokens_details'])?['reasoning_tokens'],
    );
    final read = count(details?['cached_tokens']);
    final write = count(details?['cache_write_tokens']);
    final short = count(ttl?['ttl_30m_tokens']);
    final long = count(ttl?['ttl_12h_tokens']);
    final knownWrites = (short ?? 0) + (long ?? 0);
    // Post-response guards, not a spending cap. Cache counters are optional.
    validUsage =
        !invalid &&
        input != null &&
        input >= 2000 &&
        input <= 3000 &&
        out != null &&
        out > 0 &&
        (reasoning == null || reasoning <= out) &&
        (total == null || total == input + out) &&
        (read ?? 0) + (write ?? knownWrites) <= input &&
        (write == null ||
            (knownWrites <= write &&
                (short == null || long == null || knownWrites == write)));
    final returnedKey = probeId == null
        ? ''
        : ' returned_key=${probeId.classify(response['prompt_cache_key'])}';
    facts =
        'completed=true expected_model=$expectedModel '
        'usage=$presence '
        'input=${input ?? 'unknown'} output=${out ?? 'unknown'} '
        'reasoning=${reasoning ?? 'unknown'} cached=${read ?? 'unknown'} '
        'writes=${write ?? 'unknown'} writes_30m=${short ?? 'unknown'} '
        'writes_12h=${long ?? 'unknown'} diagnostic=$diagnostic$miss$returnedKey';
  }

  final bool expectedModel;
  late final String? id;
  late final int? output;
  late final bool validUsage;
  late final String facts;
}
