import 'dart:async';

import 'siwc_http.dart';
import 'siwc_session.dart';

enum SiwcRevocation { confirmed, noRefreshToken, unconfirmed }

/// A provider retains this fence, not the tokens used when it was created.
final class SiwcAuthBinding {
  SiwcAuthBinding._(this._owner, this._lifecycle);

  final SiwcAuth _owner;
  final int _lifecycle;

  Future<SiwcSession> acquire() => _owner._acquire(_lifecycle);

  /// Synchronous last check after connection acquisition, before submission.
  String accessToken(SiwcSession snapshot) =>
      _owner._accessToken(_lifecycle, snapshot);
}

/// One owner per selected registration. Consumers borrow bindings; only the
/// composition owner reauthorizes, signs out, or permanently retires it.
final class SiwcAuth {
  SiwcAuth(
    SiwcSession initial, {
    SiwcHttp? http,
    DateTime Function() now = DateTime.now,
    this.revocationBackoff = const Duration(milliseconds: 500),
  }) : registration = initial.registration,
       _session = initial,
       _now = now,
       _http = http ?? SiwcHttp();

  final SiwcRegistration registration;
  final Duration revocationBackoff;
  final DateTime Function() _now;
  final SiwcHttp _http;

  SiwcSession? _session;
  int _lifecycle = 0, _revision = 0;
  int get revision => _revision;
  bool _retired = false;
  Future<void>? _refreshing, _reauthorizing;
  Future<SiwcRevocation>? _signingOut;
  _Cleanup? _cleanup;
  SiwcFailure? _blocked;
  DateTime? _retryAt;
  // After an ambiguous rotation this is *only* for best-effort revocation.
  String? _uncertainToken;
  // Returning sign-in is not rotation: an independently issued session may
  // still need revocation. Never revoke it while a newer session is active.
  final _priorRenewables = <String>{};
  // Reconnecting permits inference again, but cannot retroactively confirm
  // what happened to an undelivered remote session.
  bool _unknownRemote = false;

  DateTime? get renewalAt {
    final s = _session;
    if (s == null || s.refreshToken == null || s.expiresIn == null) return null;
    final lifetime = Duration(seconds: s.expiresIn!);
    const cap = Duration(minutes: 5);
    final tenth = lifetime ~/ 10;
    final skew = tenth < cap ? tenth : cap;
    return s.expiresAt!.subtract(skew);
  }

  SiwcAuthBinding bind() => SiwcAuthBinding._(this, _lifecycle);

  void _check(int lifecycle) {
    if (_retired || _cleanup != null || lifecycle != _lifecycle) {
      throw SiwcFailure.sessionChanged;
    }
    if (_reauthorizing != null) throw SiwcFailure.busy;
  }

  String _accessToken(int lifecycle, SiwcSession captured) {
    _check(lifecycle);
    if (_blocked case final reason?
        when reason != SiwcFailure.refreshTooEarly) {
      throw reason;
    }
    if (_refreshing != null) throw SiwcFailure.busy;
    if (!identical(_session, captured)) throw SiwcFailure.sessionChanged;
    return captured.requirePlanAccessToken(_now());
  }

  Future<SiwcSession> _acquire(int lifecycle) async {
    _check(lifecycle);
    final captured = _session;
    if (captured == null) throw _blocked ?? SiwcFailure.credentialRejected;
    if (!captured.planAuthorized) throw SiwcFailure.permission;
    final now = _now();
    final due = renewalAt;
    final blocked = _blocked;
    if (blocked != null && (_retryAt == null || now.isBefore(_retryAt!))) {
      if (blocked != SiwcFailure.refreshTooEarly ||
          !captured.expiresAt!.isAfter(now)) {
        throw blocked;
      }
    } else if (_refreshing != null || (due != null && !now.isBefore(due))) {
      final revision = _revision;
      await (_refreshing ??= Future.microtask(
        () => _rotate(lifecycle, revision, captured),
      ).whenComplete(() => _refreshing = null));
    }
    _check(lifecycle);
    final current = _session;
    if (current == null) throw _blocked ?? SiwcFailure.credentialRejected;
    _accessToken(lifecycle, current);
    return current;
  }

  Future<void> _rotate(
    int lifecycle,
    int revision,
    SiwcSession captured,
  ) async {
    if (lifecycle != _lifecycle) throw SiwcFailure.sessionChanged;
    final token = captured.refreshToken!;
    final started = _now();
    var exchanged = false;
    final SiwcSession replacement;
    try {
      final response = await _http.refresh(token, registration.clientId);
      exchanged = true;
      replacement = await verifySiwcRefresh(
        http: _http,
        previous: captured,
        response: response,
        acquiredAt: started,
        now: _now,
      );
    } catch (error) {
      // Even a temporary JWKS error *after* a 200 is ambiguous. Only a
      // classified rejection of the token request establishes non-rotation.
      final reason = error is SiwcFailure
          ? error
          : SiwcFailure.rotationUncertain;
      final outcome = exchanged ? _Outcome.unknown : _outcome(reason);
      if (lifecycle != _lifecycle || revision != _revision) {
        if (_cleanup case final cleanup?) {
          if (outcome == _Outcome.unusable) cleanup.tokens.remove(token);
          if (outcome == _Outcome.unknown) cleanup.uncertain = true;
        }
        throw SiwcFailure.sessionChanged;
      }
      _blocked = reason;
      _retryAt = null;
      switch (outcome) {
        case _Outcome.unknown:
          _unknownRemote = true;
          _uncertainToken = token;
          _blocked = SiwcFailure.rotationUncertain;
          _session = null;
          _revision++;
        case _Outcome.unusable:
          _session = null;
          _revision++;
        case _Outcome.temporary:
          final now = _now();
          if (reason == SiwcFailure.refreshTooEarly &&
              captured.expiresAt!.isAfter(now)) {
            _retryAt = captured.expiresAt;
            return;
          }
          _retryAt = now.add(const Duration(seconds: 30));
        case _Outcome.invalidClient:
          break;
      }
      // A discovery/key service failure after the exchange is not a temporary
      // rejection of the refresh token. Don't present it as retryable.
      if (exchanged && _outcome(reason) != _Outcome.unknown) {
        throw SiwcFailure.rotationUncertain;
      }
      throw reason;
    }
    if (lifecycle != _lifecycle || revision != _revision) {
      // Never publish into the detached lifecycle. Transfer only cleanup
      // authority to the sign-out that is draining this exact operation.
      _cleanup?.tokens
        ?..remove(token)
        ..add(replacement.refreshToken!);
      throw SiwcFailure.sessionChanged;
    }
    _publish(replacement);
  }

  void _publish(SiwcSession replacement) {
    _priorRenewables.remove(replacement.refreshToken);
    _session = replacement;
    _revision++;
    _blocked = null;
    _retryAt = null;
    _uncertainToken = null;
  }

  /// Admission precedes the browser flow. Do not pass an already-started
  /// attempt: its remote exchange could race the preceding rotation/revocation.
  Future<SiwcSession> reauthorize(
    Future<SiwcSession> Function(SiwcRegistration, SiwcSession?) authorize,
  ) {
    if (_retired) return Future.error(SiwcFailure.sessionChanged);
    if (_cleanup != null ||
        _reauthorizing != null ||
        _priorRenewables.length >= 8) {
      return Future.error(SiwcFailure.busy);
    }
    final lifecycle = _lifecycle;
    final refresh = _refreshing;
    final operation = Future.microtask(() async {
      await _settled(refresh);
      if (lifecycle != _lifecycle) throw SiwcFailure.sessionChanged;
      final SiwcSession verified;
      try {
        verified = await authorize(registration, _session);
        final r = verified.registration;
        if (r.hostId != registration.hostId ||
            r.clientId != registration.clientId ||
            r.issuer != registration.issuer ||
            r.subject != registration.subject) {
          throw SiwcFailure.invalidIdentity;
        }
      } catch (error) {
        final reason = error is SiwcFailure
            ? error
            : SiwcFailure.providerFailure;
        // The browser adapter may have failed during/after code exchange.
        // Don't install or revoke unverified material, or claim that revoking
        // the previous session proves cleanup of this attempt as well.
        if (!const {
          SiwcFailure.denied,
          SiwcFailure.invalidGrant,
          SiwcFailure.invalidCallback,
          SiwcFailure.browser,
          SiwcFailure.listener,
          SiwcFailure.hostIdentity,
          SiwcFailure.invalidClient,
        }.contains(reason)) {
          if (_cleanup case final cleanup?) {
            cleanup.uncertain = true;
          } else {
            _unknownRemote = true;
          }
        }
        throw reason;
      }
      if (lifecycle != _lifecycle) {
        if (verified.refreshToken case final token?) {
          _cleanup?.tokens.add(token);
        }
        throw SiwcFailure.sessionChanged;
      }
      final prior = _session?.refreshToken ?? _uncertainToken;
      if (prior != null && prior != verified.refreshToken) {
        _priorRenewables.add(prior);
      }
      _lifecycle++;
      _publish(verified);
      return verified;
    }).whenComplete(() => _reauthorizing = null);
    _reauthorizing = operation;
    return operation;
  }

  Future<SiwcRevocation> signOut() {
    if (_signingOut case final pending?) return pending;
    final cleanup = _Cleanup({
      ?_session?.refreshToken,
      ?_uncertainToken,
      ..._priorRenewables,
    }, uncertain: _unknownRemote);
    _priorRenewables.clear();
    _cleanup = cleanup;
    _session = null;
    _uncertainToken = null;
    _unknownRemote = false;
    _retryAt = null;
    _blocked = null;
    _lifecycle++;
    _revision++;
    final refresh = _refreshing, browser = _reauthorizing;
    return _signingOut =
        Future.microtask(() async {
          await _settled(refresh);
          await _settled(browser);
          if (cleanup.tokens.isEmpty && !cleanup.uncertain) {
            return SiwcRevocation.noRefreshToken;
          }
          for (final token in cleanup.tokens) {
            if (!await _revoke(token)) cleanup.uncertain = true;
          }
          return cleanup.uncertain
              ? SiwcRevocation.unconfirmed
              : SiwcRevocation.confirmed;
        }).whenComplete(() {
          cleanup.tokens.clear();
          _cleanup = null;
          _signingOut = null;
        });
  }

  Future<bool> _revoke(String token) async {
    for (var i = 0; i < 2; i++) {
      try {
        await _http.revoke(token, registration.clientId);
        return true;
      } catch (e) {
        if (i != 0 ||
            (e != SiwcFailure.temporary &&
                e != SiwcFailure.network &&
                e != SiwcFailure.deadline)) {
          break;
        }
        await Future<void>.delayed(revocationBackoff);
      }
    }
    return false;
  }

  /// Permanent shutdown, not provider disposal. Drain rather than abort a
  /// rotating POST that might already have consumed its input.
  Future<SiwcRevocation> retire() {
    _retired = true;
    return signOut().whenComplete(_http.close);
  }
}

enum _Outcome { unusable, invalidClient, temporary, unknown }

_Outcome _outcome(SiwcFailure reason) => switch (reason) {
  SiwcFailure.invalidGrant ||
  SiwcFailure.invalidRefreshToken ||
  SiwcFailure.tokenExpired ||
  SiwcFailure.refreshTokenExpired ||
  SiwcFailure.refreshTokenInvalidated ||
  SiwcFailure.refreshTokenReused => _Outcome.unusable,
  SiwcFailure.invalidClient => _Outcome.invalidClient,
  SiwcFailure.refreshTooEarly ||
  SiwcFailure.rateLimited ||
  SiwcFailure.temporary => _Outcome.temporary,
  _ => _Outcome.unknown,
};

Future<void> _settled(Future<void>? operation) async {
  try {
    await operation;
  } catch (_) {
    // The caller observes its failure. The next *explicit* control operation
    // needs settlement, not success, before it can touch remote credentials.
  }
}

final class _Cleanup {
  _Cleanup(this.tokens, {required this.uncertain});
  final Set<String> tokens;
  bool uncertain;
}
