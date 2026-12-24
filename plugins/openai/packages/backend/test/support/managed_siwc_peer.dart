import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'siwc_tokens.dart';

/// Loopback-only protocol peer, deliberately outside the backend generation.
/// Credentials are identified to tests only by ordinal token set.
final class ManagedSiwcPeer {
  ManagedSiwcPeer._(
    this._server,
    this.issued,
    this._newRegistrations,
    this._now,
    this._catalogModelIds,
    this._responseItems,
  ) {
    if (issued > 0) _active.add(issued);
    _server.listen(_serve);
  }
  static Future<ManagedSiwcPeer> start({
    int issued = 0,
    int newRegistrations = 1,
    DateTime Function()? now,
    List<String> catalogModelIds = const ['fixture-model'],
    List<Map<String, Object?>>? Function(Map<String, Object?>)? responseItems,
  }) async => ManagedSiwcPeer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    issued,
    newRegistrations,
    now,
    List.unmodifiable(catalogModelIds),
    responseItems,
  );

  final HttpServer _server;
  final _tokens = SiwcTestTokens();
  final _codes = <String, Map<String, dynamic>>{};
  static const _client = 'oaiapp_synthetic_test';
  final int _newRegistrations;
  final DateTime Function()? _now;
  final List<String> _catalogModelIds;
  final List<Map<String, Object?>>? Function(Map<String, Object?>)?
  _responseItems;
  String? _host;
  bool matchesHost(String value) => _host == value;
  final _active = <int>{};
  static const _issuer = 'https://auth.openai.com';
  int get port => _server.port;
  int issued,
      minute = 0,
      browserCalls = 0,
      refreshCalls = 0,
      badRequests = 0,
      requests = 0;
  final models = <int>[], responses = <int>[], revocations = <int>[];
  final requestBodyBytes = <int>[];
  final requestHeaderNames = <String>{};
  // Compare private wire values here. Only ordinals reach assertion output.
  final _sessionIds = <String>[];
  final sessionRoutes = <int?>[];
  bool containsSessionId(String text) {
    final compact = text.toLowerCase().replaceAll('-', '');
    return _sessionIds.any((id) => compact.contains(id.replaceAll('-', '')));
  }

  final refreshed = <int>[];
  final requestedConsent = <bool>[];
  bool grantPlan = true;
  bool failResponse = false;
  Map<String, Object?>? responseUsage;
  int expiresIn = 3600;
  int catalogStatus = HttpStatus.ok;
  ManagedPeerGate? browserGate, exchangeGate;
  Completer<void>? refreshEntered, allowRefreshReply;

  void holdRefresh() {
    refreshEntered = Completer<void>();
    allowRefreshReply = Completer<void>();
  }

  void releaseRefresh() {
    if (allowRefreshReply case final gate? when !gate.isCompleted) {
      gate.complete();
    }
  }

  Future<void> close() async {
    releaseRefresh();
    browserGate?.release();
    exchangeGate?.release();
    await _server.close(force: true);
  }

  static String _access(int index) => 'synthetic-bearer-for-set-$index';
  static String _refresh(int index) => 'synthetic-renewable-for-set-$index';
  static void _require(bool condition) {
    if (!condition) throw StateError('Synthetic protocol assertion failed.');
  }

  Future<void> _serve(HttpRequest request) async {
    requests++;
    final reply = request.response;
    try {
      final raw = await utf8.decoder.bind(request).join();
      _require(request.headers['session-id'] == null);
      // value rejects duplicate fields; the UUID check rejects comma lists.
      final sessionId = request.headers.value('session_id');
      if (sessionId != null) {
        _require(
          request.uri.path == '/v1/responses' &&
              RegExp(
                r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
              ).hasMatch(sessionId),
        );
        if (!_sessionIds.contains(sessionId)) _sessionIds.add(sessionId);
      }
      void json(Object body) {
        reply.headers.contentType = ContentType.json;
        reply.write(jsonEncode(body));
      }

      switch (request.uri.path) {
        case '/browser':
          final fields = jsonDecode(raw) as Map<String, dynamic>;
          final host = fields['ext_agent_host_id'];
          _require(
            host is String &&
                !fields.containsKey('id_token_hint') &&
                !fields.containsKey('login_hint') &&
                !fields.containsKey('force_reconsent') &&
                (fields['prompt'] == null || fields['prompt'] == 'consent') &&
                RegExp(
                  r'^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
                ).hasMatch(host) &&
                (_host == null || host == _host) &&
                fields['client_id'] ==
                    (browserCalls < _newRegistrations
                        ? 'dynamic_agent_client'
                        : _client),
          );
          _host ??= host as String;
          final code = 'fixture-code-${++browserCalls}';
          requestedConsent.add(fields['prompt'] == 'consent');
          _codes[code] = fields;
          await browserGate?.wait();
          json({'client_id': _client, 'code': code});
        case '/api/accounts/oauth/token':
          final fields = Uri.splitQueryString(raw);
          _require(fields['client_id'] == _client);
          if (fields['grant_type'] == 'authorization_code') {
            final browser = _codes.remove(fields['code'])!;
            final challenge = base64Url
                .encode(
                  sha256.convert(ascii.encode(fields['code_verifier']!)).bytes,
                )
                .replaceAll('=', '');
            _require(
              browser['code_challenge'] == challenge &&
                  browser['redirect_uri'] == fields['redirect_uri'],
            );
            final next = ++issued;
            if (grantPlan) _active.add(next);
            await exchangeGate?.wait();
            json(
              _tokens.response(
                clientId: _client,
                nonce: browser['nonce'] as String,
                now:
                    _now?.call() ??
                    DateTime.utc(2026, 12).add(Duration(minutes: minute)),
                scope: grantPlan
                    ? browser['scope'] as String
                    : 'openid profile email',
                expiresIn: expiresIn,
                refreshToken: grantPlan ? _refresh(next) : null,
                accessToken: grantPlan ? _access(next) : null,
              ),
            );
          } else {
            refreshCalls++;
            _require(fields['grant_type'] == 'refresh_token');
            final previous = _active.singleWhere(
              (i) => fields['refresh_token'] == _refresh(i),
            );
            _active.remove(previous);
            final next = ++issued;
            _active.add(next);
            refreshed.add(previous);
            if (refreshEntered case final started? when !started.isCompleted) {
              started.complete();
            }
            await allowRefreshReply?.future;
            json({
              'access_token': _access(next),
              'refresh_token': _refresh(next),
              'token_type': 'Bearer',
              'expires_in': 3600,
            });
          }
        case '/.well-known/openid-configuration':
          json({
            'issuer': _issuer,
            'jwks_uri': '$_issuer/keys',
            'revocation_endpoint': '$_issuer/revoke',
          });
        case '/keys':
          json(_tokens.jwks);
        case '/revoke':
          final fields = Uri.splitQueryString(raw);
          _require(fields['client_id'] == _client);
          final revoked = [
            for (var i = 1; i <= issued; i++) i,
          ].singleWhere((i) => fields['token'] == _refresh(i));
          _active.remove(revoked);
          revocations.add(revoked);
        case '/v1/models' || '/v1/responses':
          final used = _active.singleWhere(
            (i) =>
                request.headers.value('authorization') ==
                'Bearer ${_access(i)}',
          );
          if (request.uri.path == '/v1/models') {
            models.add(used);
            reply.statusCode = catalogStatus;
            if (catalogStatus == HttpStatus.ok) {
              json({
                'models': [
                  for (final id in _catalogModelIds)
                    {'visibility': 'list', 'slug': id},
                ],
              });
            }
          } else {
            _require(
              request.method == 'POST' &&
                  request.headers.contentType?.mimeType == 'application/json' &&
                  request.headers.value(HttpHeaders.acceptHeader) ==
                      'text/event-stream',
            );
            request.headers.forEach((name, _) => requestHeaderNames.add(name));
            _require(!containsSessionId(raw));
            sessionRoutes.add(
              sessionId == null ? null : _sessionIds.indexOf(sessionId),
            );
            responses.add(used);
            requestBodyBytes.add(utf8.encode(raw).length);
            final body = jsonDecode(raw) as Map<String, Object?>;
            _require(_catalogModelIds.contains(body['model']));
            final items =
                _responseItems?.call(body) ??
                const [
                  {
                    'type': 'message',
                    'id': 'msg-test',
                    'role': 'assistant',
                    'status': 'completed',
                    'content': [
                      {
                        'type': 'output_text',
                        'text': 'Hello.',
                        'annotations': <Object?>[],
                      },
                    ],
                  },
                ];
            reply.headers.set('content-type', 'text/event-stream');
            void event(Map<String, Object?> value) =>
                reply.add(utf8.encode('data: ${jsonEncode(value)}\n\n'));
            for (final item in items) {
              event({'type': 'response.output_item.done', 'item': item});
            }
            final status = failResponse ? 'failed' : 'completed';
            event({
              'type': 'response.$status',
              'response': {
                'id': 'response-test',
                'status': status,
                'prompt_cache_key': ?sessionId,
                'usage': ?responseUsage,
              },
            });
          }
        default:
          throw StateError('Unexpected protocol destination.');
      }
    } on Object {
      badRequests++;
      reply.statusCode = HttpStatus.badRequest;
    } finally {
      try {
        await reply.close();
      } on IOException {
        // The test deliberately retires a generation during an admitted POST.
      }
    }
  }
}

/// Stop a real request after the peer has accepted it, before its response.
final class ManagedPeerGate {
  final entered = Completer<void>();
  final _release = Completer<void>();

  Future<void> wait() {
    if (!entered.isCompleted) entered.complete();
    return _release.future;
  }

  void release() {
    if (!_release.isCompleted) _release.complete();
  }
}
