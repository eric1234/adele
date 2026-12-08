import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'openai_browser_launcher.dart' show OpenAiBrowserLauncher;
import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';

const _scopes =
    'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct';
const _callbackPath = '/auth/callback';
final _authorize = Uri.parse('$siwcIssuer/api/accounts/authorize');

/// Opt in only for launchers that neither pass the URL in process arguments
/// nor expose it in logs, UI, or diagnostics. The CLI launcher is NOT one.
abstract interface class SiwcPrivateBrowserLauncher
    implements OpenAiBrowserLauncher {}

/// [returningRegistration] selects a verified registration even after sign-out,
/// without requiring any retained token. [requestPlanConsent] is only for an
/// explicit user choice to enable plan use, never for routine sign-in.
SiwcAttempt startSiwcAuthorization({
  required OpenAiBrowserLauncher browser,
  required String hostId,
  SiwcSession? returning,
  SiwcRegistration? returningRegistration,
  bool requestPlanConsent = false,
  bool includeLoginHint = false,
  Duration deadline = const Duration(minutes: 5),
  SiwcHttp Function()? createHttp,
  Future<HttpServer> Function()? bindLoopback,
  DateTime Function()? now,
}) {
  final attempt = SiwcAttempt._(createHttp?.call() ?? SiwcHttp(), deadline);
  unawaited(
    attempt._run(
      browser,
      hostId,
      returning,
      returningRegistration,
      requestPlanConsent,
      includeLoginHint,
      bindLoopback ?? () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      now ?? DateTime.now,
    ),
  );
  return attempt;
}

/// The only publishable result is a verified session. No credential store,
/// account selection or provider registration is modified by an attempt.
final class SiwcAttempt {
  SiwcAttempt._(this._http, this._deadline) {
    _timer = Timer(_deadline, () => _fail(SiwcFailure.deadline));
  }

  final SiwcHttp _http;
  final Duration _deadline;
  final _elapsed = Stopwatch()..start();
  final _result = Completer<SiwcSession>();
  late final Timer _timer;
  _Loopback? _loopback;
  bool _registrationMayExist = false, _exchangeMayHaveIssued = false;

  Future<SiwcSession> get result => _result.future;

  /// Whether this attempt may have created a remote client or issued tokens.
  /// Read after [result] settles for final evidence, not as a retry signal.
  bool get mayHaveRemoteEffect =>
      _registrationMayExist || _exchangeMayHaveIssued;

  void cancel() => _fail(SiwcFailure.cancelled);

  void _check() {
    if (_result.isCompleted) throw SiwcFailure.cancelled;
    if (_elapsed.elapsed >= _deadline) throw SiwcFailure.deadline;
  }

  void _fail(SiwcFailure reason) {
    if (_result.isCompleted) return;
    _result.completeError(reason);
    _close();
  }

  void _close() {
    _timer.cancel();
    _loopback?.close();
    _loopback = null;
    _http.close();
  }

  Future<void> _run(
    OpenAiBrowserLauncher browser,
    String hostId,
    SiwcSession? returning,
    SiwcRegistration? returningRegistration,
    bool requestPlanConsent,
    bool includeLoginHint,
    Future<HttpServer> Function() bind,
    DateTime Function() now,
  ) async {
    try {
      final hintSource = returning?.registration;
      final expected = returningRegistration ?? hintSource;
      if (!validSiwcHostId(hostId) ||
          (expected != null && expected.hostId != hostId) ||
          (hintSource != null && hintSource.hostId != hostId)) {
        throw SiwcFailure.hostIdentity;
      }
      if (expected == null) {
        if (requestPlanConsent) throw SiwcFailure.invalidClient;
      } else {
        if (!validSiwcIssuedClient(expected.clientId)) {
          throw SiwcFailure.invalidClient;
        }
        if (hintSource != null &&
            (hintSource.clientId != expected.clientId ||
                hintSource.issuer != expected.issuer ||
                hintSource.subject != expected.subject)) {
          throw SiwcFailure.invalidIdentity;
        }
      }
      var clientId = expected?.clientId;
      Digest? rejectedCode;
      final random = Random.secure();
      String secret() =>
          _base64Url(List.generate(32, (_) => random.nextInt(256)));
      for (var round = 0; ; round++) {
        _check();
        final state = secret(), nonce = secret(), verifier = secret();
        final HttpServer server;
        try {
          server = await bind();
        } catch (_) {
          throw SiwcFailure.listener;
        }
        final loopback = _Loopback(server, state, clientId, rejectedCode);
        _loopback = loopback;
        final _Grant grant;
        final Uri redirect;
        try {
          // A late bind still belongs to us, but cannot launch a browser.
          _check();
          if (server.address.address != '127.0.0.1') throw SiwcFailure.listener;
          redirect = Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: server.port,
            path: _callbackPath,
          );
          final authorization = _authorize.replace(
            queryParameters: {
              'client_id': clientId ?? siwcDynamicClientId,
              if (clientId == null) 'agent_name_hint': 'ADELE',
              'ext_agent_host_id': hostId,
              if (returning != null && browser is SiwcPrivateBrowserLauncher)
                'id_token_hint': returning.idToken,
              if (browser is SiwcPrivateBrowserLauncher &&
                  includeLoginHint &&
                  expected?.email != null)
                'login_hint': expected!.email!,
              // SIWC supports prompt=consent before integration-specific
              // force_reconsent rollout; no deployment confirmation is assumed.
              if (requestPlanConsent) 'prompt': 'consent',
              'response_type': 'code',
              'redirect_uri': redirect.toString(),
              'scope': _scopes,
              'resource': siwcResource,
              'state': state,
              'nonce': nonce,
              'code_challenge_method': 'S256',
              'code_challenge': _base64Url(
                sha256.convert(ascii.encode(verifier)).bytes,
              ),
            },
          );
          loopback.listen();
          _check();
          // Registration happens in the browser, even if the launcher fails to
          // acknowledge the handoff or the callback never reaches us.
          if (clientId == null) _registrationMayExist = true;
          grant = await loopback.openAndReceive(browser, authorization);
        } finally {
          loopback.close();
          _loopback = null;
        }

        _check();
        final Map<String, dynamic> response;
        try {
          _exchangeMayHaveIssued = true;
          response = await _http.postForm(siwcTokenEndpoint, {
            'grant_type': 'authorization_code',
            'client_id': grant.clientId,
            'code': grant.code,
            'code_verifier': verifier,
            'redirect_uri': redirect.toString(),
            'resource': siwcResource,
          });
        } on SiwcFailure catch (failure) {
          if (_result.isCompleted ||
              (failure != SiwcFailure.invalidGrant &&
                  failure != SiwcFailure.invalidClient)) {
            rethrow;
          }
          // An explicit rejection resolves only this exchange, not any earlier
          // browser registration. Never revise evidence after cancellation.
          _exchangeMayHaveIssued = false;
          if (round != 0 || failure != SiwcFailure.invalidGrant) rethrow;
          // This ID is still tentative. Start over with fresh browser consent
          // material; never resubmit this (possibly consumed) code.
          clientId = grant.clientId;
          rejectedCode = sha256.convert(ascii.encode(grant.code));
          continue;
        }
        _check();
        final session = await verifySiwcSession(
          http: _http,
          response: response,
          clientId: grant.clientId,
          hostId: hostId,
          nonce: nonce,
          acquiredAt: now().toUtc(),
          now: now,
          expected: expected,
        );
        _check();
        _result.complete(session);
        _close();
        return;
      }
    } on SiwcFailure catch (failure) {
      _fail(failure);
    } catch (_) {
      // Platform and third-party errors can contain full URLs or tokens.
      _fail(SiwcFailure.temporary);
    }
  }
}

String _base64Url(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

typedef _Grant = ({String code, String clientId});

final class _Loopback {
  _Loopback(this.server, this.state, this.clientId, this.rejectedCode);

  final HttpServer server;
  final String state;
  final String? clientId;
  final Digest? rejectedCode;
  final _result = Completer<_Grant>();
  bool _closed = false, _claimed = false, _opened = false;
  _Grant? _received;

  void listen() {
    try {
      server.listen(
        (request) => unawaited(_handle(request)),
        onError: (Object _) => _fail(SiwcFailure.listener),
        onDone: () => _fail(SiwcFailure.listener),
      );
    } catch (_) {
      throw SiwcFailure.listener;
    }
  }

  Future<_Grant> openAndReceive(
    OpenAiBrowserLauncher browser,
    Uri authorization,
  ) {
    // A callback may arrive before the launch future returns. Both must
    // succeed; neither a late launch nor a second callback can reopen a round.
    unawaited(
      Future.sync(() => browser.open(authorization)).then((_) {
        _opened = true;
        _completeIfReady();
      }, onError: (Object _) => _fail(SiwcFailure.browser)),
    );
    return _result.future;
  }

  void _fail(SiwcFailure reason) {
    if (!_result.isCompleted) _result.completeError(reason);
  }

  void _completeIfReady() {
    if (!_result.isCompleted && _opened && _received != null) {
      _result.complete(_received!);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _received = null;
    // Also covers a bind returned after cancellation, before listen().
    _result.future.ignore();
    _fail(SiwcFailure.cancelled);
    server.close(force: true).ignore();
  }

  Future<void> _handle(HttpRequest request) async {
    var matched = false;
    try {
      if (_closed || _claimed) return _reply(request, HttpStatus.gone);
      if (request.method != 'GET') {
        return _reply(request, HttpStatus.methodNotAllowed);
      }
      final uri = request.uri;
      final hosts = request.headers[HttpHeaders.hostHeader];
      if (uri.hasAuthority ||
          uri.hasScheme ||
          uri.hasFragment ||
          hosts == null ||
          hosts.length != 1 ||
          hosts.single != '127.0.0.1:${server.port}' ||
          uri.path != _callbackPath) {
        return _reply(request, HttpStatus.notFound);
      }
      if (uri.query.length > 16384) {
        return _reply(request, HttpStatus.badRequest);
      }
      final query = uri.queryParametersAll;
      final states = query['state'];
      if (states == null || states.length != 1 || states.single != state) {
        return _reply(request, HttpStatus.badRequest);
      }

      _claimed = true;
      matched = true;
      final grant = _parseGrant(query, clientId);
      if (rejectedCode != null &&
          sha256.convert(ascii.encode(grant.code)) == rejectedCode) {
        throw SiwcFailure.invalidCallback;
      }
      await _reply(request, HttpStatus.ok);
      if (_closed) return;
      _received = grant;
      _completeIfReady();
    } catch (error) {
      // Request getters and URI decoding can throw value-bearing exceptions.
      // An unreadable, unmatched request has no authority to end this round.
      await _reply(request, HttpStatus.badRequest);
      if (matched) {
        _fail(error is SiwcFailure ? error : SiwcFailure.invalidCallback);
      }
    }
  }
}

_Grant _parseGrant(Map<String, List<String>> query, String? pendingClientId) {
  if (query.values.any((values) => values.length != 1)) {
    throw SiwcFailure.invalidCallback;
  }
  final issuer = query['iss']?.single;
  if (issuer != null && issuer != siwcIssuer) throw SiwcFailure.invalidCallback;
  final error = query['error']?.single;
  final code = query['code']?.single;
  if (error != null) {
    // RFC 6749 authorization error (NQSCHAR); never expose provider text.
    if (code != null ||
        error.trim().isEmpty ||
        !RegExp(r'^[\x20-\x21\x23-\x5b\x5d-\x7e]+$').hasMatch(error)) {
      throw SiwcFailure.invalidCallback;
    }
    throw switch (error) {
      'access_denied' => SiwcFailure.denied,
      'temporarily_unavailable' || 'server_error' => SiwcFailure.temporary,
      _ => SiwcFailure.providerFailure,
    };
  }
  final issued = query['client_id']?.single;
  final clientId = issued ?? pendingClientId;
  if (code == null ||
      code.isEmpty ||
      code.length > 4096 ||
      code.codeUnits.any((c) => c < 0x21 || c > 0x7e) ||
      clientId == null ||
      !validSiwcIssuedClient(clientId) ||
      (pendingClientId != null && clientId != pendingClientId)) {
    throw SiwcFailure.invalidCallback;
  }
  return (code: code, clientId: clientId);
}

Future<void> _reply(HttpRequest request, int status) async {
  try {
    final res = request.response;
    res.statusCode = status;
    res.persistentConnection = false;
    res.headers.contentType = ContentType.text;
    res.headers.set('Cache-Control', 'no-store');
    res.headers.set('Referrer-Policy', 'no-referrer');
    res.headers.set('X-Content-Type-Options', 'nosniff');
    res.write(
      status == HttpStatus.ok
          ? 'Callback received. Return to ADELE.'
          : 'Callback not accepted. Return to ADELE.',
    );
    await res.close();
  } catch (_) {
    // Browser disconnect or forced listener close; never reflect a raw error.
  }
}
