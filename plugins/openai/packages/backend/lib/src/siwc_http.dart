import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'openai_endpoint.dart';

// Only these fixed classifications cross the development command boundary.
enum SiwcFailure implements Exception {
  cancelled,
  deadline,
  browser,
  listener,
  denied,
  invalidCallback,
  invalidGrant,
  invalidIdentity,
  malformedResponse,
  credentialRejected,
  rateLimited,
  temporary,
  permission,
  unsupported,
  incomplete,
  hostIdentity,
  providerFailure,
  invalidRefreshToken,
  tokenExpired,
  refreshTokenExpired,
  refreshTokenInvalidated,
  refreshTokenReused,
  invalidClient,
  refreshTooEarly,
  network,
  rotationUncertain,
  sessionChanged,
  busy,
  notAuthorized,
  notConfigured,
  missingLocally,
  authenticationRequired,
  signOutRequired,
  localOnlyRequired,
  invalidStoredState,
  recoveryRequired,
  reconciliationRequired,
  storageUnavailable,
  staleConfiguration,
  staleObservation,
  generationRetired,
  settlementUnconfirmed,
}

const siwcIssuer = 'https://auth.openai.com';
const siwcResource = 'https://api.openai.com/v1';
const siwcDynamicClientId = 'dynamic_agent_client';
final _issuedClient = RegExp(r'^[A-Za-z0-9._~-]{1,256}$');
bool validSiwcIssuedClient(String value) =>
    value != siwcDynamicClientId && _issuedClient.hasMatch(value);

final _discovery = Uri.parse('$siwcIssuer/.well-known/openid-configuration');
final siwcTokenEndpoint = Uri.parse('$siwcIssuer/api/accounts/oauth/token');
final _models = Uri.parse('$siwcResource/models');
final _responses = Uri.parse('$siwcResource/responses');

// The same failure can precede the stream or arrive in an SSE error event.
SiwcFailure? siwcServiceFailure(Object? error) =>
    switch (error is Map<String, Object?> ? error['code'] : null) {
      'subscription_sharing_usage_limit_exceeded' => SiwcFailure.rateLimited,
      'subscription_sharing_usage_unavailable' ||
      'subscription_sharing_user_unavailable' => SiwcFailure.temporary,
      'subscription_sharing_user_not_eligible' ||
      'chatpass_v2_scope_not_authorized' ||
      'chatpass_v2_invalid_authorization_context' => SiwcFailure.permission,
      'subscription_sharing_invalid_user' => SiwcFailure.credentialRejected,
      'subscription_sharing_unsupported_capability' ||
      'subscription_sharing_route_not_supported' => SiwcFailure.unsupported,
      _ => null,
    };

bool _trustedIssuerEndpoint(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'auth.openai.com' &&
    uri.port == 443 &&
    !uri.authority.contains('@') &&
    !uri.hasQuery &&
    !uri.hasFragment &&
    uri.path.isNotEmpty;

/// One opt-in developer pair. Only the transport can read the random UUIDv4.
final class SiwcProbeSessionId {
  SiwcProbeSessionId._(this._value);

  factory SiwcProbeSessionId.fresh() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return SiwcProbeSessionId._(
      '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}',
    );
  }

  final String _value;

  bool reflectedIn(String candidate) => candidate
      .toLowerCase()
      .replaceAll('-', '')
      .contains(_value.replaceAll('-', ''));

  String classify(Object? returned) {
    if (returned == null) return 'absent';
    if (returned is! String ||
        returned.isEmpty ||
        returned.length > 256 ||
        returned.codeUnits.any((c) => c < 0x21 || c > 0x7e)) {
      return 'invalid';
    }
    return returned == _value ? 'matches_header' : 'different';
  }
}

/// Bounded official SIWC HTTP operations, each with its own client. Never uses
/// the normal provider's configurable endpoint, retries, or credentials.
class SiwcHttp {
  SiwcHttp({void Function(String)? onProbeDiagnostic})
    : _route = _identity,
      _timeout = const Duration(seconds: 45),
      _onProbeDiagnostic = onProbeDiagnostic;

  SiwcHttp.forTesting(
    Uri Function(Uri) route, {
    Duration timeout = const Duration(seconds: 5),
    void Function(String)? onProbeDiagnostic,
  }) : _route = route,
       _timeout = timeout,
       _onProbeDiagnostic = onProbeDiagnostic;

  static Uri _identity(Uri uri) => uri;
  final Uri Function(Uri) _route;
  final Duration _timeout;
  final void Function(String)? _onProbeDiagnostic;
  final _operations = <Completer<void>>{};
  bool _closed = false;

  void close() {
    _closed = true;
    for (final operation in _operations) {
      if (!operation.isCompleted) operation.complete();
    }
  }

  Future<Uri> metadataEndpoint(String field) async {
    final metadata = await getJson(_discovery);
    if (metadata['issuer'] != siwcIssuer ||
        (field != 'jwks_uri' && field != 'revocation_endpoint')) {
      throw SiwcFailure.malformedResponse;
    }
    final raw = metadata[field];
    final uri = raw is String ? Uri.tryParse(raw) : null;
    if (uri == null || !_trustedIssuerEndpoint(uri)) {
      throw SiwcFailure.malformedResponse;
    }
    return uri;
  }

  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) {
    if (bearer == null ? !_trustedIssuerEndpoint(uri) : uri != _models) {
      throw SiwcFailure.unsupported;
    }
    return _request(
      'GET',
      uri,
      bearer: bearer,
      limit: bearer == null ? 128 * 1024 : 4 * 1024 * 1024,
      consume: _jsonObject,
    );
  }

  /// Account-bound discovery: borrow the bearer only after opening the exact
  /// connection. Cancelling one observation never closes another HTTP owner.
  Future<Map<String, dynamic>> getModels(
    String Function() authorize, {
    required Future<void> Function() validate,
    required Future<void> cancelled,
  }) => _request(
    'GET',
    _models,
    authorize: authorize,
    validate: validate,
    cancelled: cancelled,
    limit: 4 * 1024 * 1024,
    consume: _jsonObject,
  );

  Future<Map<String, dynamic>> postForm(Uri uri, Map<String, String> fields) {
    if (uri != siwcTokenEndpoint) throw SiwcFailure.unsupported;
    return _request('POST', uri, form: fields, consume: _jsonObject);
  }

  /// A rotating refresh token is submitted exactly once. Do not send scope:
  /// this grant renews the selected registration's existing permission.
  Future<Map<String, dynamic>> refresh(
    String refreshToken,
    String clientId,
  ) async {
    if (!validSiwcIssuedClient(clientId)) throw SiwcFailure.invalidClient;
    if (refreshToken.isEmpty ||
        refreshToken.codeUnits.any((unit) => unit < 0x21 || unit > 0x7e)) {
      throw SiwcFailure.invalidRefreshToken;
    }
    return _request(
      'POST',
      siwcTokenEndpoint,
      refreshGrant: true,
      form: {
        'grant_type': 'refresh_token',
        'client_id': clientId,
        'refresh_token': refreshToken,
        'resource': siwcResource,
      },
      consume: (bytes) async {
        final response = await _jsonObject(bytes);
        if (response.containsKey('error')) throw SiwcFailure.malformedResponse;
        return response;
      },
    );
  }

  Future<void> revoke(String refreshToken, String clientId) async {
    final uri = await metadataEndpoint('revocation_endpoint');
    await _request(
      'POST',
      uri,
      form: {
        'token': refreshToken,
        'token_type_hint': 'refresh_token',
        'client_id': clientId,
      },
      consume: (bytes) async {
        if (await bytes.any((chunk) => chunk.isNotEmpty)) {
          throw SiwcFailure.malformedResponse;
        }
      },
    );
  }

  Future<T> postStream<T>(
    Uri uri, {
    required String bearer,
    required Map<String, Object?> body,
    required Future<T> Function(Stream<List<int>>) consume,
  }) {
    if (uri != _responses) throw SiwcFailure.unsupported;
    return _request(
      'POST',
      uri,
      bearer: bearer,
      json: body,
      limit: 2 * 1024 * 1024,
      consume: consume,
    );
  }

  /// Single-attempt developer controls share only the official Responses POST.
  /// SIWC revalidates the grant; the key control uses a fixed bearer directly.
  Future<T> postBoundProbe<T>({
    required String Function() authorize,
    required Future<void> Function()? validate,
    required bool apiKey,
    SiwcProbeSessionId? probeId,
    required Map<String, Object?> body,
    required void Function(int) onStatus,
    required void Function() onComparisonRejected,
    required Future<T> Function(Stream<List<int>>) consume,
  }) => _request(
    'POST',
    apiKey ? Uri.parse(openAiDefaultResponsesEndpoint) : _responses,
    authorize: authorize,
    validate: validate,
    apiKeyProbe: apiKey,
    probeId: probeId,
    json: body,
    onStatus: onStatus,
    onComparisonRejected: onComparisonRejected,
    limit: 2 * 1024 * 1024,
    consume: consume,
  );

  Future<T> _request<T>(
    String method,
    Uri uri, {
    String? bearer,
    String Function()? authorize,
    Future<void> Function()? validate,
    void Function(int)? onStatus,
    void Function()? onComparisonRejected,
    Future<void>? cancelled,
    Map<String, String>? form,
    Map<String, Object?>? json,
    bool apiKeyProbe = false,
    SiwcProbeSessionId? probeId,
    bool refreshGrant = false,
    int limit = 128 * 1024,
    required Future<T> Function(Stream<List<int>>) consume,
  }) async {
    if (_closed) throw SiwcFailure.cancelled;
    if (probeId != null &&
        (apiKeyProbe ||
            validate == null ||
            authorize == null ||
            method != 'POST' ||
            uri != _responses ||
            json == null)) {
      throw SiwcFailure.unsupported;
    }
    final stop = Completer<void>();
    _operations.add(stop);
    final client = HttpClient()..connectionTimeout = _timeout;
    if (apiKeyProbe) client.findProxy = (_) => 'DIRECT';
    bool retired = false;
    final probe = uri == _models
        ? 'discovery'
        : uri == _responses
        ? 'inference'
        : null;
    final diagnostic = probe == null ? null : _onProbeDiagnostic;
    var inTransport = true;
    SiwcFailure? catalogStatus;
    void report(String stage, String condition) {
      if (diagnostic == null || retired || _closed) return;
      try {
        diagnostic('Probe: stage=$probe.$stage condition=$condition');
      } catch (_) {
        // Observing a probe must not change its result or expose sink errors.
      }
    }

    Stream<List<int>> bounded(HttpClientResponse res, int max, String stage) =>
        _bounded(res, max, onLimit: () => report(stage, 'size_limit'));

    Future<T> send() async {
      final req = await client.openUrl(method, _route(uri));
      if (_closed || retired) {
        req.abort();
        throw SiwcFailure.cancelled;
      }
      req.followRedirects = false;
      req.headers.set(
        HttpHeaders.acceptHeader,
        json == null ? 'application/json' : 'text/event-stream',
      );
      final String? authorization;
      try {
        if (validate != null) {
          await validate();
          if (_closed || retired) throw SiwcFailure.cancelled;
        }
        // No await between borrowing the current bearer and submission.
        authorization = authorize?.call() ?? bearer;
      } on Object {
        req.abort();
        rethrow;
      }
      if (authorization != null) {
        req.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $authorization',
        );
      }
      if (form != null) {
        req.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
        );
        req.write(Uri(queryParameters: form).query);
      } else if (json != null) {
        if (probeId != null) req.headers.set('session_id', probeId._value);
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(json)));
      }
      final res = await req.close();
      if (retired || _closed) throw SiwcFailure.cancelled;
      onStatus?.call(res.statusCode);
      inTransport = false;
      final type = diagnostic != null || json != null
          ? siwcContentTypeClass(res.headers)
          : null;
      if (diagnostic != null) {
        report(
          'http',
          'received status=${res.statusCode} '
              'content_type=$type',
        );
      }
      if (res.statusCode != 200) {
        report('http', json == null ? 'http_error' : 'error_before_stream');
        if (authorize != null && json == null) {
          final status = res.statusCode;
          // An unusable error body cannot turn a known HTTP rejection into a
          // malformed catalog or a transport failure. Never follow redirects.
          final fallback = catalogStatus = switch (status) {
            401 => SiwcFailure.credentialRejected,
            403 => SiwcFailure.permission,
            404 || 405 || 501 => SiwcFailure.unsupported,
            429 => SiwcFailure.rateLimited,
            408 || >= 500 => SiwcFailure.temporary,
            _ => SiwcFailure.providerFailure,
          };
          if (status >= 400 &&
              siwcContentTypeClass(res.headers) == 'application/json') {
            SiwcFailure? reason;
            try {
              final body = await _jsonObject(bounded(res, 16 * 1024, 'json'));
              reason = siwcServiceFailure(body['error']);
            } on Object {
              // The bounded error envelope is optional; status is not.
            }
            throw reason ?? fallback;
          }
          throw fallback;
        }
        if (refreshGrant) throw await _refreshFailure(res);
        // Only an explicit token-endpoint invalid_grant permits fresh browser
        // authorization against a still-tentative client. Never resend a code.
        if (uri == siwcTokenEndpoint &&
            (res.statusCode == 400 || res.statusCode == 401)) {
          final error = await _jsonObject(_bounded(res, 16 * 1024));
          if (_hasIssuedTokens(error)) throw SiwcFailure.malformedResponse;
          if (res.statusCode == 400 && error['error'] == 'invalid_grant') {
            throw SiwcFailure.invalidGrant;
          }
          if (error['error'] == 'invalid_client') {
            throw SiwcFailure.invalidClient;
          }
        }
        if (authorization != null &&
            res.statusCode >= 400 &&
            res.statusCode < 500 &&
            res.headers.contentType?.mimeType == 'application/json') {
          inTransport = true;
          final body = await _jsonObject(bounded(res, 16 * 1024, 'json'));
          inTransport = false;
          if (body['error']
              case {'param': 'prompt_cache_options.comparison_response_id'}
              when !retired &&
                  !_closed &&
                  (res.statusCode == 400 || res.statusCode == 422) &&
                  json?.containsKey('prompt_cache_options') == true) {
            onComparisonRejected?.call();
          }
          final failure = siwcServiceFailure(body['error']);
          if (diagnostic != null) {
            final service = failure ?? siwcServiceFailure(body['detail']);
            report(
              'json',
              'error_envelope error=${body.containsKey('error')} '
                  'detail=${body.containsKey('detail')} '
                  'service=${service?.name ?? 'unrecognized'}',
            );
          }
          if (failure != null) throw failure;
        }
        throw switch (res.statusCode) {
          401 => SiwcFailure.credentialRejected,
          403 => SiwcFailure.permission,
          429 => SiwcFailure.rateLimited,
          408 || >= 500 => SiwcFailure.temporary,
          _ => SiwcFailure.unsupported,
        };
      }
      if (json != null && type != 'text/event-stream') {
        if (type != 'missing') {
          report('http', 'unexpected_content_type');
          throw SiwcFailure.malformedResponse;
        }
        // SIWC can omit Content-Type on a Responses 200. Hand the bounded body
        // to the same SSE validator; absence is not evidence of completion.
        report('http', 'validating_untyped_stream');
      }
      // Discovery reads its JSON here; SSE consumer failures are not HTTP failures.
      inTransport = json == null;
      return consume(bounded(res, limit, json == null ? 'json' : 'http'));
    }

    try {
      return await Future.any([
        send(),
        stop.future.then<T>((_) => throw SiwcFailure.cancelled),
        if (cancelled != null)
          cancelled.then<T>((_) => throw SiwcFailure.cancelled),
      ]).timeout(
        _timeout,
        onTimeout: () => throw catalogStatus ?? SiwcFailure.deadline,
      );
    } on _InvalidJson catch (failure) {
      report('json', failure.condition);
      throw SiwcFailure.malformedResponse;
    } on SiwcFailure catch (failure) {
      if (inTransport && failure == SiwcFailure.deadline) {
        report('http', 'deadline');
      }
      rethrow;
    } on FormatException {
      if (inTransport) report('http', 'transport');
      throw SiwcFailure.malformedResponse;
    } catch (_) {
      if (inTransport) report('http', 'transport');
      throw refreshGrant || authorize != null
          ? SiwcFailure.network
          : SiwcFailure.temporary;
    } finally {
      retired = true;
      client.close(force: true);
      _operations.remove(stop);
    }
  }
}

Future<SiwcFailure> _refreshFailure(HttpClientResponse res) async {
  final status = res.statusCode;
  if (status != 400 && status != 401 && status != 429) {
    // A gateway error, redirect, or unexpected success status does not prove
    // that the upstream issuer rejected the rotating token before consuming it.
    return SiwcFailure.rotationUncertain;
  }
  final body = await _jsonObject(
    _bounded(res, 16 * 1024),
    allowEmpty: status == 429,
  );
  if (_hasIssuedTokens(body)) {
    return SiwcFailure.malformedResponse;
  }
  if (status == 429) return SiwcFailure.rateLimited;
  final error = body['error'];
  // RFC 6749 uses an error string. A structured error can supply an exact
  // code instead. Never infer revocation or expiry from descriptions or prose.
  final code = error is Map<String, dynamic> ? error['code'] : error;
  if (code == 'server_error' || code == 'temporarily_unavailable') {
    return SiwcFailure.temporary;
  }
  return switch (code) {
    'invalid_grant' => SiwcFailure.invalidGrant,
    'invalid_refresh_token' => SiwcFailure.invalidRefreshToken,
    'token_expired' => SiwcFailure.tokenExpired,
    'refresh_token_expired' => SiwcFailure.refreshTokenExpired,
    'refresh_token_invalidated' => SiwcFailure.refreshTokenInvalidated,
    'refresh_token_reused' => SiwcFailure.refreshTokenReused,
    'invalid_client' => SiwcFailure.invalidClient,
    'refresh_too_early' => SiwcFailure.refreshTooEarly,
    _ => SiwcFailure.rotationUncertain,
  };
}

bool _hasIssuedTokens(Map<String, dynamic> body) =>
    const ['access_token', 'refresh_token', 'id_token'].any(body.containsKey);

String siwcContentTypeClass(HttpHeaders headers) {
  final declared = headers[HttpHeaders.contentTypeHeader];
  if (declared == null) return 'missing';
  if (declared.length != 1 || declared.single.trim().isEmpty) return 'other';
  try {
    return switch (headers.contentType?.mimeType) {
      'application/json' => 'application/json',
      'text/event-stream' => 'text/event-stream',
      'text/html' => 'text/html',
      'text/plain' => 'text/plain',
      _ => 'other',
    };
  } catch (_) {
    // Malformed or repeated headers must not break a discovery body read.
    return 'other';
  }
}

Stream<List<int>> _bounded(
  Stream<List<int>> stream,
  int limit, {
  void Function()? onLimit,
}) async* {
  var total = 0;
  await for (final chunk in stream) {
    total += chunk.length;
    if (total > limit) {
      onLimit?.call();
      throw SiwcFailure.malformedResponse;
    }
    yield chunk;
  }
}

enum _InvalidJson {
  utf8('invalid_utf8'),
  syntax('invalid_json_syntax'),
  nonObject('non_object');

  const _InvalidJson(this.condition);
  final String condition;
}

Future<Map<String, dynamic>> _jsonObject(
  Stream<List<int>> stream, {
  bool allowEmpty = false,
}) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    bytes.add(chunk);
  }
  if (allowEmpty && bytes.isEmpty) return {};
  final String text;
  try {
    text = utf8.decode(bytes.takeBytes());
  } catch (_) {
    throw _InvalidJson.utf8;
  }
  final Object? value;
  try {
    value = decodeSiwcJson(text);
  } catch (_) {
    throw _InvalidJson.syntax;
  }
  if (value is! Map<String, dynamic>) throw _InvalidJson.nonObject;
  return value;
}

/// Dart normally collapses duplicate JSON names. Neither a credential nor an
/// OAuth rejection can be inferred from a last-key-wins interpretation.
Object? decodeSiwcJson(String text) {
  var members = 0;
  final Object? value = jsonDecode(
    text,
    reviver: (key, value) {
      if (key is String) members++;
      if (value is Map<String, dynamic>) members -= value.length;
      return value;
    },
  );
  if (members != 0) throw SiwcFailure.malformedResponse;
  return value;
}
