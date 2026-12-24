import 'dart:convert';

import 'openai_sse.dart';
import 'siwc_catalog_projection.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';

typedef SiwcProbeResult = ({String requestedModel, String? effectiveModel});

/// Fresh, account-bound selection for the development controls, not a catalog
/// service. [model] must match exactly; [preferredModel] only breaks the
/// default choice of first visible slug in server order.
Future<String> selectSiwcProbeModel(
  SiwcHttp http,
  SiwcSession session, {
  String? model,
  String? preferredModel,
  DateTime Function() now = DateTime.now,
  void Function(String)? onDiagnostic,
}) async {
  final bearer = session.requirePlanAccessToken(now());
  if (model != null && !session.safeModelId(model)) {
    onDiagnostic?.call(
      'Probe: stage=selection condition=invalid-requested-model',
    );
    throw SiwcFailure.unsupported;
  }
  onDiagnostic?.call('Probe: stage=discovery.http condition=request-start');
  final response = await http.getJson(
    Uri.parse('$siwcResource/models'),
    bearer: bearer,
  );
  final catalog = projectSiwcCatalog(
    response,
    session,
    onDiagnostic: onDiagnostic,
  );
  final selected = selectSiwcCatalogModel(
    catalog,
    model: model,
    preferredModel: preferredModel,
    onDiagnostic: onDiagnostic,
  );
  onDiagnostic?.call(
    'Probe: stage=selection condition=selected model=$selected',
  );

  return selected;
}

/// The original single, text-only control; no provider, tools or continuation.
Future<SiwcProbeResult> runSiwcProbe(
  SiwcHttp http,
  SiwcSession session, {
  String? model,
  DateTime Function() now = DateTime.now,
  void Function(String)? onDiagnostic,
}) async {
  final selected = await selectSiwcProbeModel(
    http,
    session,
    model: model,
    now: now,
    onDiagnostic: onDiagnostic,
  );
  // Discovery can outlive the token; never send it again then.
  final bearer = session.requirePlanAccessToken(now());
  onDiagnostic?.call('Probe: stage=inference.http condition=request-start');
  final effective = await http.postStream(
    Uri.parse('$siwcResource/responses'),
    bearer: bearer,
    body: {
      'model': selected,
      'input': const [
        {'role': 'user', 'content': 'Say exactly: Hello, world!'},
      ],
      'store': false,
      'stream': true,
    },
    consume: (stream) => readProbeText(
      stream,
      safeModelId: session.safeModelId,
      onDiagnostic: onDiagnostic,
      project: (_, model) => model,
    ),
  );
  return (requestedModel: selected, effectiveModel: effective);
}

/// Only project evidence at the validated semantic terminal. A repeat must
/// additionally reject mixed refusals, partial items and ambiguous JSON.
Future<T> readProbeText<T>(
  Stream<List<int>> bytes, {
  required bool Function(String) safeModelId,
  required T Function(Map<String, Object?> response, String? model) project,
  bool strict = false,
  bool checkResponseId = false,
  void Function(String)? onDiagnostic,
}) async {
  final decoder = OpenAiSseRecordDecoder();
  final seen = onDiagnostic == null ? null : <String>{};
  Never fail(
    String stage,
    String condition, [
    SiwcFailure failure = SiwcFailure.malformedResponse,
  ]) {
    onDiagnostic?.call('Probe: stage=$stage condition=$condition');
    throw failure;
  }

  final lines = bytes
      .handleError((Object error) {
        onDiagnostic?.call('Probe: stage=sse_stream condition=interrupted');
        if (error is FormatException) throw SiwcFailure.malformedResponse;
        throw error;
      })
      .transform(utf8.decoder)
      .transform(const LineSplitter());
  var text = _ItemText.noItems;
  String? responseId;
  bool observeItem(Object? item, String stage) {
    final evidence = _itemText(
      item,
      (condition) => fail(stage, condition),
      strict: strict,
    );
    if (strict && item is Map<String, Object?>) {
      if (item['status'] != null && item['status'] != 'completed') {
        fail(stage, 'partial_item', SiwcFailure.incomplete);
      }
      if (item['type'] != 'reasoning' && evidence != _ItemText.nonblank) {
        fail(stage, 'not_text_only', SiwcFailure.incomplete);
      }
    }
    if (evidence.index > text.index) text = evidence;
    return evidence == _ItemText.nonblank;
  }

  try {
    await for (final line in lines) {
      for (final data in decoder.addLine(line)) {
        final Object? event;
        try {
          event = strict ? decodeSiwcJson(data) : jsonDecode(data);
        } on FormatException {
          if (data.trim() == '[DONE]') fail('sse_framing', 'premature_done');
          fail('sse_event', 'invalid_json');
        }
        if (event is! Map<String, Object?>) fail('sse_event', 'not_object');
        final type = event['type'];
        if (type is! String) fail('sse_event', 'invalid_type');
        final part = event['part'];
        if (strict &&
            (type.startsWith('response.refusal.') ||
                (part is Map<String, Object?> && part['type'] == 'refusal'))) {
          fail('sse_event', 'refusal', SiwcFailure.incomplete);
        }
        seen?.add(_recognizedEvents.lookup(type) ?? 'other');
        final response = event['response'];
        if (checkResponseId &&
            response is Map<String, Object?> &&
            response.containsKey('id')) {
          final id = response['id'];
          if (id is! String ||
              id.length > 256 ||
              (responseId != null && id != responseId)) {
            fail('sse_event', 'invalid_response_id');
          }
          responseId = id;
        }
        switch (type) {
          case 'response.output_item.done':
            observeItem(event['item'], 'completed_item');
          case 'response.completed':
            if (response is! Map<String, Object?>) {
              fail('terminal', 'invalid_response');
            }
            if ((strict || response.containsKey('status')) &&
                response['status'] != 'completed') {
              fail('terminal', 'invalid_status');
            }
            if (response['error'] != null) fail('terminal', 'error_present');
            if (response['incomplete_details'] != null) {
              fail('terminal', 'incomplete_details_present');
            }
            // When supplied, the terminal's own output supersedes earlier items.
            final hasOutput = response.containsKey('output');
            if (hasOutput) {
              final output = response['output'];
              if (output is! List<Object?>) fail('terminal', 'invalid_output');
              text = _ItemText.noItems;
              for (final item in output) {
                if (observeItem(item, 'terminal_output') && !strict) break;
              }
            }
            if (text != _ItemText.nonblank) {
              final source = hasOutput ? 'terminal_output' : 'completed_item';
              fail(
                'terminal',
                'no_nonblank_text source=$source reason=${text.name}',
                SiwcFailure.incomplete,
              );
            }
            final model = response['model'];
            if (model == null) return project(response, null);
            if (model is! String || !safeModelId(model)) {
              fail('terminal', 'invalid_model');
            }
            return project(response, model);
          case 'response.incomplete':
            fail('terminal', 'response_incomplete', SiwcFailure.incomplete);
          case 'response.failed':
            fail(
              'terminal',
              'response_failed',
              siwcServiceFailure(
                    response is Map<String, Object?> ? response['error'] : null,
                  ) ??
                  SiwcFailure.providerFailure,
            );
          case 'error':
            fail(
              'sse_event',
              'error_event',
              siwcServiceFailure(event['error'] ?? event) ??
                  SiwcFailure.providerFailure,
            );
          // Partial text is never evidence; retain no generated content.
        }
      }
    }
    fail(
      'sse_framing',
      decoder.hasPendingData ? 'unterminated_event' : 'premature_eof',
    );
  } on FormatException {
    fail('sse_framing', 'invalid_utf8');
  } finally {
    if (seen != null) {
      final events = seen.isEmpty ? 'none' : seen.join(',');
      onDiagnostic!('Probe: stage=sse_events condition=summary seen=$events');
    }
  }
}

// Lookup returns the fixed label, never the provider-supplied value. Presence
// only: repeating an event, or inventing new event names, cannot grow the set.
const _recognizedEvents = {
  'response.created',
  'response.in_progress',
  'response.output_item.added',
  'response.content_part.added',
  'response.output_text.delta',
  'response.output_text.done',
  'response.content_part.done',
  'response.output_item.done',
  'response.completed',
  'response.incomplete',
  'response.failed',
  'error',
};

// For mixed items retain only the furthest evidence of completed text.
enum _ItemText {
  noItems,
  nonMessage,
  nonAssistant,
  notCompleted,
  emptyContent,
  noOutputText,
  refusalOnly,
  blankOutputText,
  nonblank,
}

// Called only on items in authoritative completion events, never deltas.
_ItemText _itemText(
  Object? item,
  Never Function(String condition) malformed, {
  required bool strict,
}) {
  if (item is! Map<String, Object?>) malformed('item_not_object');
  if (item['type'] is! String) malformed('invalid_item_type');
  if (item['type'] != 'message') return _ItemText.nonMessage;
  if (item['role'] != 'assistant') return _ItemText.nonAssistant;
  if (item.containsKey('status') && item['status'] != 'completed') {
    return _ItemText.notCompleted;
  }
  final content = item['content'];
  if (content is! List<Object?>) malformed('invalid_content');
  if (content.isEmpty) return _ItemText.emptyContent;
  var evidence = _ItemText.refusalOnly;
  for (final part in content) {
    if (part is! Map<String, Object?>) malformed('part_not_object');
    final type = part['type'];
    if (type is! String) malformed('invalid_part_type');
    if (type != 'output_text') {
      if (strict) return _ItemText.noOutputText;
      if (type != 'refusal' && evidence == _ItemText.refusalOnly) {
        evidence = _ItemText.noOutputText;
      }
      continue;
    }
    final text = part['text'];
    if (text is! String) malformed('invalid_text');
    if (text.trim().isNotEmpty) {
      evidence = _ItemText.nonblank;
    } else if (evidence != _ItemText.nonblank) {
      evidence = _ItemText.blankOutputText;
    }
  }
  return evidence;
}
