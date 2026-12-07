import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'siwc_tokens.dart';

/// Loopback-only protocol peer, deliberately outside the backend generation.
/// Test assertions use counts and ordinal token sets, never the request body.
final class ManagedSiwcPeer {
  ManagedSiwcPeer._(this._server, this.issued, this._newRegistrations) {
    if (issued > 0) _active.add(issued);
    _server.listen(_serve);
  }
  static Future<ManagedSiwcPeer> start({
    int issued = 0,
    int newRegistrations = 1,
  }) async => ManagedSiwcPeer._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    issued,
    newRegistrations,
  );

  final HttpServer _server;
  final _tokens = SiwcTestTokens();
  final _codes = <String, Map<String, dynamic>>{};
  static const _client = 'oaiapp_synthetic_test';
  final int _newRegistrations;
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
  final refreshed = <int>[];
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
          _codes[code] = fields;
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
            _active.add(++issued);
            json(
              _tokens.response(
                clientId: _client,
                nonce: browser['nonce'] as String,
                now: DateTime.utc(2026, 12).add(Duration(minutes: minute)),
                refreshToken: _refresh(issued),
                accessToken: _access(issued),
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
            json({
              'models': [
                {'visibility': 'list', 'slug': 'fixture-model'},
              ],
            });
          } else {
            responses.add(used);
            _require((jsonDecode(raw) as Map)['model'] == 'fixture-model');
            reply.headers.set('content-type', 'text/event-stream');
            reply.write(
              'data: {"type":"response.output_item.done","item":{"type":"message","id":"msg-test","role":"assistant","status":"completed","content":[{"type":"output_text","text":"Hello.","annotations":[]}]}}\n\n',
            );
            reply.write(
              'data: {"type":"response.completed","response":{"id":"response-test","status":"completed"}}\n\n',
            );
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
