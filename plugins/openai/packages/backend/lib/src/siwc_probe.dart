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
    throw SiwcFailure.unsupported;
  }
  final catalog = await http.getJson(
    Uri.parse('$siwcResource/models'),
    bearer: bearer,
  );
  final models = catalog['models'];
  if (models is! List<Object?>) throw SiwcFailure.malformedResponse;
  String? selected;
  for (final entry in models) {
    if (entry is! Map<String, Object?> || entry['visibility'] is! String) {
      throw SiwcFailure.malformedResponse;
    }
    if (entry['visibility'] != 'list') continue;
    final slug = entry['slug'];
    if (slug is! String || !_safeModel(slug, session)) {
      throw SiwcFailure.malformedResponse;
    }
    if (model == null || model == slug) selected ??= slug;
  }
  if (selected == null) throw SiwcFailure.unsupported;

  checkExpiry(); // Discovery can outlive the token; never send it again then.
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
    consume: (stream) => _completionModel(stream, session),
  );
  return (requestedModel: selected, effectiveModel: effective);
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
) async {
  final decoder = OpenAiSseRecordDecoder();
  final lines = bytes.transform(utf8.decoder).transform(const LineSplitter());
  var sawAssistantText = false;
  try {
    await for (final line in lines) {
      for (final data in decoder.addLine(line)) {
        final Object? event = jsonDecode(data);
        if (event is! Map<String, Object?> || event['type'] is! String) {
          throw SiwcFailure.malformedResponse;
        }
        final response = event['response'];
        switch (event['type']) {
          case 'response.output_item.done':
            if (_hasAssistantText(event['item'])) sawAssistantText = true;
          case 'response.completed':
            if (response is! Map<String, Object?> ||
                (response.containsKey('status') &&
                    response['status'] != 'completed') ||
                response['error'] != null ||
                response['incomplete_details'] != null) {
              throw SiwcFailure.malformedResponse;
            }
            // When supplied, the terminal's own output supersedes earlier items.
            if (response.containsKey('output')) {
              final output = response['output'];
              if (output is! List<Object?>) throw SiwcFailure.malformedResponse;
              sawAssistantText = output.any(_hasAssistantText);
            }
            if (!sawAssistantText) throw SiwcFailure.incomplete;
            final model = response['model'];
            if (model == null) return null;
            if (model is! String || !_safeModel(model, session)) {
              throw SiwcFailure.malformedResponse;
            }
            return model;
          case 'response.incomplete':
            throw SiwcFailure.incomplete;
          case 'response.failed':
            throw siwcServiceFailure(
                  response is Map<String, Object?> ? response['error'] : null,
                ) ??
                SiwcFailure.providerFailure;
          case 'error':
            throw siwcServiceFailure(event['error'] ?? event) ??
                SiwcFailure.providerFailure;
          // Partial text is never evidence; retain no generated content.
        }
      }
    }
  } on FormatException {
    // Includes invalid UTF-8, JSON, or a framing sentinel before completion.
    throw SiwcFailure.malformedResponse;
  }
  throw SiwcFailure.malformedResponse; // No complete, framed terminal at EOF.
}

// Called only on items in authoritative completion events, never deltas.
bool _hasAssistantText(Object? item) {
  if (item is! Map<String, Object?> || item['type'] is! String) {
    throw SiwcFailure.malformedResponse;
  }
  if (item['type'] != 'message' ||
      item['role'] != 'assistant' ||
      (item.containsKey('status') && item['status'] != 'completed')) {
    return false;
  }
  final content = item['content'];
  if (content is! List<Object?>) throw SiwcFailure.malformedResponse;
  var hasText = false;
  for (final part in content) {
    if (part is! Map<String, Object?> || part['type'] is! String) {
      throw SiwcFailure.malformedResponse;
    }
    if (part['type'] != 'output_text') continue;
    final text = part['text'];
    if (text is! String) throw SiwcFailure.malformedResponse;
    if (text.trim().isNotEmpty) hasText = true;
  }
  return hasText;
}
