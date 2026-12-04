import 'dart:convert';

import 'openai_sse.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';

typedef SiwcProbeResult = ({String requestedModel, String? effectiveModel});

/// A single development probe, not a provider profile or cached model catalog.
/// Select the first visible slug in server order unless [model] is supplied.
/// An explicit [model] must match a visible slug exactly.
Future<SiwcProbeResult> runSiwcProbe(
  SiwcHttp http,
  SiwcSession session, {
  String? model,
  DateTime Function() now = DateTime.now,
  void Function(String)? onDiagnostic,
}) async {
  if (!session.planAuthorized) throw SiwcFailure.permission;
  final bearer = session.accessToken;
  final expiry = session.expiresAt;
  if (bearer == null || expiry == null) throw SiwcFailure.credentialRejected;
  void checkExpiry() {
    if (!expiry.isAfter(now())) throw SiwcFailure.credentialRejected;
  }

  checkExpiry();
  if (model != null && !_safeModel(model, session)) {
    onDiagnostic?.call(
      'Probe: stage=selection condition=invalid-requested-model',
    );
    throw SiwcFailure.unsupported;
  }
  onDiagnostic?.call('Probe: stage=discovery.http condition=request-start');
  final catalog = await http.getJson(
    Uri.parse('$siwcResource/models'),
    bearer: bearer,
  );
  final models = catalog['models'];
  if (models is! List<Object?>) {
    // Describe only known fields/types, never enumerate arbitrary keys or IDs.
    // An unexpected envelope is evidence to investigate, not a fallback.
    if (onDiagnostic != null) {
      final data = catalog['data'];
      final first = data is List && data.isNotEmpty ? data.first : null;
      onDiagnostic(
        'Probe: stage=catalog condition=models-not-array '
        'models=${_fieldKind(catalog, 'models')} data=${_fieldKind(catalog, 'data')} '
        'objectIsList=${catalog['object'] == 'list'} '
        'entries=${data is List ? data.length : 0} '
        'firstId=${_fieldKind(first, 'id')} firstObjectIsModel=${first is Map && first['object'] == 'model'} '
        'firstVisibility=${_fieldKind(first, 'visibility')} firstSlug=${_fieldKind(first, 'slug')}',
      );
    }
    throw SiwcFailure.malformedResponse;
  }
  String? selected;
  var visible = 0;
  for (var index = 0; index < models.length; index++) {
    final entry = models[index];
    if (entry is! Map<String, Object?> || entry['visibility'] is! String) {
      onDiagnostic?.call(
        'Probe: stage=catalog.entry condition=${entry is Map ? 'invalid-visibility' : 'not-object'} '
        'index=$index visibility=${_fieldKind(entry, 'visibility')} slug=${_fieldKind(entry, 'slug')} id=${_fieldKind(entry, 'id')}',
      );
      throw SiwcFailure.malformedResponse;
    }
    if (entry['visibility'] != 'list') continue;
    visible++;
    final slug = entry['slug'];
    if (slug is! String || !_safeModel(slug, session)) {
      onDiagnostic?.call(
        'Probe: stage=catalog.entry condition=invalid-visible-slug index=$index slug=${_fieldKind(entry, 'slug')}',
      );
      throw SiwcFailure.malformedResponse;
    }
    if (model == null || model == slug) selected ??= slug;
  }
  onDiagnostic?.call(
    'Probe: stage=discovery condition=catalog-validated entries=${models.length} visible=$visible',
  );
  if (selected == null) {
    onDiagnostic?.call(
      'Probe: stage=selection condition=${visible == 0 ? 'no-visible-model' : 'requested-model-not-visible'}',
    );
    throw SiwcFailure.unsupported;
  }
  onDiagnostic?.call(
    'Probe: stage=selection condition=selected model=$selected',
  );

  checkExpiry(); // Discovery can outlive the token; never send it again then.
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
    consume: (stream) => _completionModel(stream, session, onDiagnostic),
  );
  return (requestedModel: selected, effectiveModel: effective);
}

String _fieldKind(Object? object, String key) {
  if (object is! Map || !object.containsKey(key)) return 'absent';
  return switch (object[key]) {
    null => 'null',
    String() => 'string',
    List() => 'array',
    Map() => 'object',
    bool() => 'boolean',
    num() => 'number',
    _ => 'other',
  };
}

// Both discovery and the terminal can reflect credentials or identity fields in
// a syntactically valid identifier. Never rewrite or publish such a value.
final _slugPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
bool _safeModel(String value, SiwcSession session) =>
    _slugPattern.hasMatch(value) &&
    !<String>[
      ?session.accessToken,
      ?session.refreshToken,
      session.idToken,
      session.registration.hostId,
      session.registration.clientId,
      session.registration.subject,
      ?session.registration.email,
    ].any((sensitive) => sensitive.isNotEmpty && value.contains(sensitive));

Future<String?> _completionModel(
  Stream<List<int>> bytes,
  SiwcSession session,
  void Function(String)? onDiagnostic,
) async {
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
  bool observeItem(Object? item, String stage) {
    final evidence = _itemText(item, (condition) => fail(stage, condition));
    if (evidence.index > text.index) text = evidence;
    return evidence == _ItemText.nonblank;
  }

  try {
    await for (final line in lines) {
      for (final data in decoder.addLine(line)) {
        final Object? event;
        try {
          event = jsonDecode(data);
        } on FormatException {
          if (data.trim() == '[DONE]') fail('sse_framing', 'premature_done');
          fail('sse_event', 'invalid_json');
        }
        if (event is! Map<String, Object?>) fail('sse_event', 'not_object');
        final type = event['type'];
        if (type is! String) fail('sse_event', 'invalid_type');
        seen?.add(_recognizedEvents.lookup(type) ?? 'other');
        final response = event['response'];
        switch (type) {
          case 'response.output_item.done':
            observeItem(event['item'], 'completed_item');
          case 'response.completed':
            if (response is! Map<String, Object?>) {
              fail('terminal', 'invalid_response');
            }
            if (response.containsKey('status') &&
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
                if (observeItem(item, 'terminal_output')) break;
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
            if (model == null) return null;
            if (model is! String || !_safeModel(model, session)) {
              fail('terminal', 'invalid_model');
            }
            return model;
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
_ItemText _itemText(Object? item, Never Function(String condition) malformed) {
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
