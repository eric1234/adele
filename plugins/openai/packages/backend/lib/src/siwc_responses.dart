part of '../openai_model_provider_backend.dart';

// One per provider and selected binding. Routing shares the lifetime of replay
// ownership, not its scope or any Run-local comparison state.
final class _SiwcOwner {
  final replay = OpenAiReplayOwner();
  late final _random = Random.secure();
  late final _routing = Hmac(
    sha256,
    List.generate(32, (_) => _random.nextInt(256)),
  );

  static final _route = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  _SiwcSessionId? sessionId(String? route, String model) {
    if (route == null || route.length != 36 || !_route.hasMatch(route)) {
      return null;
    }
    final input = jsonEncode([route.toLowerCase(), model]);
    final bytes = _routing.convert(utf8.encode(input)).bytes.sublist(0, 16);
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return _SiwcSessionId(hex);
  }
}

final class _SiwcSessionId {
  _SiwcSessionId(this._hex);
  final String _hex;
  late final value =
      '${_hex.substring(0, 8)}-${_hex.substring(8, 12)}-'
      '${_hex.substring(12, 16)}-${_hex.substring(16, 20)}-${_hex.substring(20)}';

  bool reflectedIn(String text) {
    if (text.length < _hex.length) return false;
    final lower = text.toLowerCase();
    return lower.contains(_hex) || lower.contains(value);
  }
}

// Acquisition, protected validation and the submission fence use fixed local
// classifications. No token response, exception text or account is forwarded.
_OpenAiRequestException _siwcAuthorizationFailure(SiwcFailure failure) =>
    _OpenAiRequestException(
      switch (failure) {
        SiwcFailure.permission ||
        SiwcFailure.notAuthorized => ModelProviderFailureKind.permission,
        SiwcFailure.rateLimited => ModelProviderFailureKind.rateLimited,
        SiwcFailure.hostIdentity ||
        SiwcFailure.notConfigured ||
        SiwcFailure.missingLocally ||
        SiwcFailure.invalidStoredState ||
        SiwcFailure.storageUnavailable ||
        SiwcFailure.recoveryRequired ||
        SiwcFailure.reconciliationRequired ||
        SiwcFailure.staleConfiguration ||
        SiwcFailure.staleObservation ||
        SiwcFailure.generationRetired ||
        SiwcFailure.settlementUnconfirmed ||
        SiwcFailure.temporary ||
        SiwcFailure.busy ||
        SiwcFailure.refreshTooEarly => ModelProviderFailureKind.unavailable,
        SiwcFailure.network ||
        SiwcFailure.deadline => ModelProviderFailureKind.transport,
        SiwcFailure.malformedResponse =>
          ModelProviderFailureKind.malformedResponse,
        _ => ModelProviderFailureKind.authentication,
      },
      'siwc_${failure.name}',
      'The SIWC session could not authorize this request.',
    );

final _identifier = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]{0,255}$');

String? _siwcIdentifier(String? id, SiwcSession session) =>
    id != null && _identifier.hasMatch(id) && !session.containsPrivateValue(id)
    ? id
    : null;

String? _siwcStopReason(String? reason) => switch (reason) {
  'completed' ||
  'refusal' ||
  'failed' ||
  'max_output_tokens' ||
  'content_filter' ||
  null => reason,
  _ => 'unknown',
};

/// Never redact an ID, argument or replay item into a different semantic value.
/// Fail the stream before publishing a reflected private field. Only inspect
/// data that would cross the boundary (including decoded JSON arguments).
final class _SiwcOutputGuard {
  _SiwcOutputGuard(this.session, this.sessionId);
  final SiwcSession session;
  final _SiwcSessionId? sessionId;
  String _deltaTail = '';

  bool _private(Object? value) => switch (value) {
    String() =>
      session.containsPrivateValue(value) ||
          sessionId?.reflectedIn(value) == true,
    Map<String, Object?>() => value.entries.any(
      (e) => _private(e.key) || _private(e.value),
    ),
    List<Object?>() => value.any(_private),
    _ => false,
  };

  void validate(ModelProviderEvent event) {
    final delta = event.observation?.textDelta;
    if (delta != null) {
      // A provider may split a reflected value across text observations. Fence
      // the completing delta without buffering normal observations for replay.
      final text = '$_deltaTail$delta';
      if (_private(text)) throw _reflection;
      final overlap = max(
        session.privateValueOverlap,
        (sessionId?.value.length ?? 0) - 1,
      );
      final start = text.length - overlap;
      _deltaTail = start > 0 ? text.substring(start) : text;
    }
    final output = event.output;
    final proposal = output?.toolProposal;
    if (_private(event.observation?.itemId) ||
        _private(output?.text) ||
        _private(output?.itemId) ||
        _private(proposal?.name) ||
        _private(proposal?.callId) ||
        _private(proposal?.arguments) ||
        _private(output?.nativeMetadata?.data)) {
      throw _reflection;
    }
  }

  static const _reflection = _OpenAiResponseException(
    'private_response_value',
    'The SIWC response contained private session data.',
  );
}

// A detail message is not a code. Only allowlisted, structured code/parameter
// values can appear in a failure; the message always comes from this plugin.
ModelProviderFailure _siwcServiceError(
  Map<String, Object?>? error, {
  int? status,
}) {
  final code = error?['code'];
  final kind = switch (siwcServiceFailure(error)) {
    SiwcFailure.rateLimited => ModelProviderFailureKind.rateLimited,
    SiwcFailure.permission => ModelProviderFailureKind.permission,
    SiwcFailure.credentialRejected => ModelProviderFailureKind.authentication,
    SiwcFailure.temporary => ModelProviderFailureKind.unavailable,
    SiwcFailure.unsupported => ModelProviderFailureKind.unsupportedRequest,
    _ => switch (code) {
      'unsupported_parameter' ||
      'unsupported_value' ||
      'model_not_found' => ModelProviderFailureKind.unsupportedRequest,
      'invalid_api_key' ||
      'invalid_token' ||
      'token_expired' => ModelProviderFailureKind.authentication,
      'rate_limit_exceeded' => ModelProviderFailureKind.rateLimited,
      _ => null,
    },
  };
  final fallback = switch (status ?? 0) {
    400 || 422 => ModelProviderFailureKind.invalidRequest,
    401 => ModelProviderFailureKind.authentication,
    403 => ModelProviderFailureKind.permission,
    404 => ModelProviderFailureKind.unsupportedRequest,
    429 => ModelProviderFailureKind.rateLimited,
    408 || >= 500 => ModelProviderFailureKind.unavailable,
    _ => ModelProviderFailureKind.providerFailure,
  };
  final param = error?['param'];
  return ModelProviderFailure(
    kind: kind ?? fallback,
    providerCode: kind != null
        ? code as String
        : status != null
        ? 'http_$status'
        : 'provider_error',
    providerMessage: status == null
        ? 'SIWC generation failed.'
        : 'SIWC rejected the request with HTTP $status.',
    providerDetails: {
      if (status == null) 'status': HttpStatus.ok, // Stream already opened.
      if (const {
        'model',
        'instructions',
        'input',
        'tools',
        'tool_choice',
        'parallel_tool_calls',
        'include',
        'reasoning',
        'reasoning.effort',
        'reasoning.summary',
        'service_tier',
      }.contains(param))
        'param': param,
    },
  );
}

_HttpFailure _siwcHttpFailure(
  int status,
  _BoundedBody body,
  String? requestId,
) {
  Object? decoded;
  if (!body.truncated) {
    try {
      decoded = jsonDecode(body.text);
    } on FormatException {
      // The known HTTP status remains authoritative even without usable JSON.
    }
  }
  final envelope = decoded is Map<String, Object?> ? decoded : null;
  final error = envelope?['error'];
  final failure = _siwcServiceError(
    error is Map<String, Object?> ? error : null,
    status: status,
  );
  return _HttpFailure(
    failure.kind,
    failure.providerCode!,
    failure.providerMessage!,
    {
      'status': status,
      'requestId': ?requestId,
      'bodyShape': error is Map<String, Object?>
          ? 'error'
          : envelope?.containsKey('detail') == true
          ? 'detail'
          : 'other',
      ...failure.providerDetails,
      if (body.truncated) 'responseBodyTruncated': true,
    },
  );
}
