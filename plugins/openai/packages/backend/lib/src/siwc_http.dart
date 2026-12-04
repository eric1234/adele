import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
}

const siwcIssuer = 'https://auth.openai.com';
const siwcResource = 'https://api.openai.com/v1';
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

/// One owner per authorization attempt or development operation. Never uses the
/// normal provider's configurable endpoint, retries, credentials or HTTP client.
class SiwcHttp {
  SiwcHttp() : _route = _identity, _timeout = const Duration(seconds: 45);

  SiwcHttp.forTesting(
    Uri Function(Uri) route, {
    Duration timeout = const Duration(seconds: 5),
  }) : _route = route,
       _timeout = timeout;

  static Uri _identity(Uri uri) => uri;
  final Uri Function(Uri) _route;
  final Duration _timeout;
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

  Future<Map<String, dynamic>> postForm(Uri uri, Map<String, String> fields) {
    if (uri != siwcTokenEndpoint) throw SiwcFailure.unsupported;
    return _request('POST', uri, form: fields, consume: _jsonObject);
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

  Future<T> _request<T>(
    String method,
    Uri uri, {
    String? bearer,
    Map<String, String>? form,
    Map<String, Object?>? json,
    int limit = 128 * 1024,
    required Future<T> Function(Stream<List<int>>) consume,
  }) async {
    if (_closed) throw SiwcFailure.cancelled;
    final stop = Completer<void>();
    _operations.add(stop);
    final client = HttpClient()..connectionTimeout = _timeout;
    bool retired = false;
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
      if (bearer != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (form != null) {
        req.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
        );
        req.write(Uri(queryParameters: form).query);
      } else if (json != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(json)));
      }
      final res = await req.close();
      if (retired || _closed) throw SiwcFailure.cancelled;
      if (res.statusCode != 200) {
        // Only an explicit token-endpoint invalid_grant permits fresh browser
        // authorization against a still-tentative client. Never resend a code.
        if (uri == siwcTokenEndpoint && res.statusCode == 400) {
          final error = await _jsonObject(_bounded(res, 16 * 1024));
          if (error['error'] == 'invalid_grant') throw SiwcFailure.invalidGrant;
          if (error['error'] == 'invalid_client') {
            throw SiwcFailure.credentialRejected;
          }
        }
        if (bearer != null &&
            res.statusCode >= 400 &&
            res.statusCode < 500 &&
            res.headers.contentType?.mimeType == 'application/json') {
          final body = await _jsonObject(_bounded(res, 16 * 1024));
          final failure = siwcServiceFailure(body['error']);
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
      if (json != null &&
          res.headers.contentType?.mimeType != 'text/event-stream') {
        throw SiwcFailure.malformedResponse;
      }
      return consume(_bounded(res, limit));
    }

    try {
      return await Future.any([
        send(),
        stop.future.then<T>((_) => throw SiwcFailure.cancelled),
      ]).timeout(_timeout, onTimeout: () => throw SiwcFailure.deadline);
    } on SiwcFailure {
      rethrow;
    } on FormatException {
      throw SiwcFailure.malformedResponse;
    } catch (_) {
      throw SiwcFailure.temporary;
    } finally {
      retired = true;
      client.close(force: true);
      _operations.remove(stop);
    }
  }
}

Stream<List<int>> _bounded(Stream<List<int>> stream, int limit) async* {
  var total = 0;
  await for (final chunk in stream) {
    total += chunk.length;
    if (total > limit) throw SiwcFailure.malformedResponse;
    yield chunk;
  }
}

Future<Map<String, dynamic>> _jsonObject(Stream<List<int>> stream) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    bytes.add(chunk);
  }
  final Object? value;
  try {
    value = jsonDecode(utf8.decode(bytes.takeBytes()));
  } catch (_) {
    throw SiwcFailure.malformedResponse;
  }
  if (value is! Map<String, dynamic>) throw SiwcFailure.malformedResponse;
  return value;
}
