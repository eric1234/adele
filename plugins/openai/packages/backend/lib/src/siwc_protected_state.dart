part of 'siwc_session.dart';

enum SiwcStatus {
  unregistered,
  active,
  signedOut,
  reauthorizationRequired,
  invalidClient,
}

String newSiwcLifecycle() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

/// Plugin-owned contents of one host-protected, bound managed slot. Never
/// construct credentials by decoding record values or other configuration.
final class SiwcProtectedState {
  SiwcProtectedState({
    required this.hostId,
    required this.status,
    this.registration,
    this.session,
    this.lifecycle,
    Iterable<String> priorRenewables = const [],
    this.unknownRemote = false,
  }) : priorRenewables = _cleanupTokens(priorRenewables, status) {
    final r = registration, s = session, id = lifecycle;
    final active = status == SiwcStatus.active;
    if (!validSiwcHostId(hostId) ||
        (r == null) != (status == SiwcStatus.unregistered) ||
        (s != null) != active ||
        (id != null) != (active || status == SiwcStatus.unregistered) ||
        (id != null && (id.length != 32 || !_lifecycleId.hasMatch(id)))) {
      throw SiwcFailure.invalidStoredState;
    }
    if (r != null &&
        (r.hostId != hostId ||
            !validSiwcIssuedClient(r.clientId) ||
            r.issuer != siwcIssuer ||
            r.subject.length > 255 ||
            !_opaque(r.subject) ||
            _emailHint(r.email) != r.email)) {
      throw SiwcFailure.invalidStoredState;
    }
    if (s != null) {
      if (!s.registration.sameAccount(r!) ||
          s.registration.email != r.email ||
          this.priorRenewables.any(
            (t) => t == s.accessToken || t == s.refreshToken || t == s.idToken,
          )) {
        throw SiwcFailure.invalidStoredState;
      }
      _checkStoredSession(s);
    }
    // Check actual compact JSON bytes, including escaping and cleanup material.
    // The host still bounds its *whole* envelope separately. Never truncate.
    if (!_fitsProtectedPayload(encode())) {
      throw SiwcFailure.invalidStoredState;
    }
  }

  /// A fresh identifier distinguishes this deliberate local establishment from
  /// another attach/establish during the required configuration recapture.
  factory SiwcProtectedState.unregistered(
    String hostId, {
    bool unknownRemote = false,
  }) => SiwcProtectedState(
    hostId: hostId,
    status: SiwcStatus.unregistered,
    lifecycle: newSiwcLifecycle(),
    unknownRemote: unknownRemote,
  );

  final String hostId;
  final SiwcStatus status;
  final SiwcRegistration? registration;
  final SiwcSession? session;
  final String? lifecycle;
  final Set<String> priorRenewables;
  final bool unknownRemote;

  String encode() => jsonEncode({
    'host_id': hostId,
    'status': status.name,
    'lifecycle': ?lifecycle,
    if (registration case final r?)
      'registration': {
        'client_id': r.clientId,
        'issuer': r.issuer,
        'subject': r.subject,
        'email': ?r.email,
      },
    if (session case final s?)
      'session': {
        'access_token': ?s.accessToken,
        'refresh_token': ?s.refreshToken,
        'id_token': s.idToken,
        'token_type': ?s.tokenType,
        'scopes': s.scopes.toList(),
        'acquired_at_us': s.acquiredAt.microsecondsSinceEpoch,
        'expires_in': ?s.expiresIn,
        'expires_at_us': ?s.expiresAt?.microsecondsSinceEpoch,
        'earliest_refresh_at': ?s.earliestRefreshAt,
        'nonce': s._idContext.nonce,
        'original_iat': s._idContext.originalIat,
        'latest_iat': s._idContext.latestIat,
        'auth_time': ?s._idContext.authTime,
        'has_azp': s._idContext.hasAzp,
        'email_hint': ?s._idContext.emailHint,
      },
    'prior_renewables': priorRenewables.toList(),
    'unknown_remote': unknownRemote,
  });

  /// Restore only contents delivered by the managed credential client. These
  /// checks detect inconsistent stored facts; they do not authenticate a JWT.
  static SiwcProtectedState restore(
    AdeleManagedPayload protected, {
    required String hostId,
  }) {
    try {
      final payload = protected.reveal();
      if (!_fitsProtectedPayload(payload)) {
        throw SiwcFailure.invalidStoredState;
      }
      final root = _fields(_uniqueObject(payload), const {
        'host_id',
        'status',
        'lifecycle',
        'registration',
        'session',
        'prior_renewables',
        'unknown_remote',
      });
      if (root['host_id'] != hostId) throw SiwcFailure.invalidStoredState;
      SiwcRegistration? registration;
      if (root['registration'] case final value?) {
        final r = _fields(value, const {
          'client_id',
          'issuer',
          'subject',
          'email',
        });
        registration = SiwcRegistration._(
          hostId,
          r['client_id'] as String,
          SiwcIdentity._(
            r['issuer'] as String,
            r['subject'] as String,
            r['email'] as String?,
          ),
        );
      }
      SiwcSession? session;
      if (root['session'] case final value?) {
        final s = _fields(value, const {
          'access_token',
          'refresh_token',
          'id_token',
          'token_type',
          'scopes',
          'acquired_at_us',
          'expires_in',
          'expires_at_us',
          'earliest_refresh_at',
          'nonce',
          'original_iat',
          'latest_iat',
          'auth_time',
          'has_azp',
          'email_hint',
        });
        final scopes = (s['scopes'] as List<Object?>).cast<String>();
        final unique = Set<String>.unmodifiable(scopes);
        if (unique.length != scopes.length ||
            s['token_type'] !=
                (s.containsKey('access_token') ? 'Bearer' : null)) {
          throw SiwcFailure.invalidStoredState;
        }
        session = SiwcSession._(
          registration: registration!,
          accessToken: s['access_token'] as String?,
          refreshToken: s['refresh_token'] as String?,
          idToken: s['id_token'] as String,
          idContext: _IdContext(
            s['nonce'] as String,
            s['original_iat'] as int,
            s['latest_iat'] as int,
            s['auth_time'] as int?,
            s['has_azp'] as bool,
            s['email_hint'] as String?,
          ),
          scopes: unique,
          acquiredAt: _instant(s['acquired_at_us']),
          expiresIn: s['expires_in'] as int?,
          expiresAt: s.containsKey('expires_at_us')
              ? _instant(s['expires_at_us'])
              : null,
          earliestRefreshAt: s['earliest_refresh_at'],
        );
      }
      return SiwcProtectedState(
        hostId: hostId,
        status: SiwcStatus.values.byName(root['status'] as String),
        registration: registration,
        session: session,
        lifecycle: root['lifecycle'] as String?,
        priorRenewables: (root['prior_renewables'] as List<Object?>)
            .cast<String>(),
        unknownRemote: root['unknown_remote'] as bool,
      );
    } catch (_) {
      // No field names, identity, tokens, parser or cast errors in diagnostics.
      throw SiwcFailure.invalidStoredState;
    }
  }
}

final _lifecycleId = RegExp(r'^[0-9a-f]{32}$');

const _maxProtectedBytes = 60 * 1024;
bool _fitsProtectedPayload(String json) =>
    json.length <= _maxProtectedBytes &&
    utf8.encode(json).length <= _maxProtectedBytes;

Set<String> _cleanupTokens(Iterable<String> tokens, SiwcStatus status) {
  final limit = switch (status) {
    SiwcStatus.unregistered || SiwcStatus.signedOut => 0,
    SiwcStatus.active => 8,
    // May include the last known renewable, usable only for cleanup.
    SiwcStatus.reauthorizationRequired || SiwcStatus.invalidClient => 9,
  };
  final unique = <String>{};
  for (final token in tokens) {
    if (unique.length >= limit ||
        token.length > _maxProtectedBytes ||
        !_opaque(token) ||
        !unique.add(token)) {
      throw SiwcFailure.invalidStoredState;
    }
  }
  return Set.unmodifiable(unique);
}

Map<String, dynamic> _uniqueObject(String text) {
  final result = decodeSiwcJson(text);
  if (result is! Map<String, dynamic>) {
    throw SiwcFailure.invalidStoredState;
  }
  return result;
}

Map<String, dynamic> _fields(Object? value, Set<String> allowed) {
  if (value is! Map<String, dynamic> ||
      !value.keys.every(allowed.contains) ||
      value.containsValue(null)) {
    throw SiwcFailure.invalidStoredState;
  }
  return value;
}

DateTime _instant(Object? value) {
  if (value is! int || value < 0 || value > 8640000000000000000) {
    throw SiwcFailure.invalidStoredState;
  }
  return DateTime.fromMicrosecondsSinceEpoch(value, isUtc: true);
}

void _checkStoredSession(SiwcSession s) {
  final access = s.accessToken, refresh = s.refreshToken, seconds = s.expiresIn;
  final earliest = s.earliestRefreshAt;
  // Bound the only variable-count session collection before building JSON for
  // a newly verified exchange (decode already bounded the actual input).
  var scopeLength = 0;
  for (final scope in s.scopes) {
    scopeLength += scope.length + 2; // At least the surrounding quotes.
    if (scopeLength > _maxProtectedBytes || !_scopeToken.hasMatch(scope)) {
      throw SiwcFailure.invalidStoredState;
    }
  }
  if ((access != null &&
          (access.length > _maxProtectedBytes || !_bearer.hasMatch(access))) ||
      (refresh != null &&
          (refresh.length > _maxProtectedBytes || !_opaque(refresh))) ||
      (access != null && (access == refresh || access == s.idToken)) ||
      refresh == s.idToken ||
      (s.scopes.contains('offline_access') && refresh == null) ||
      s.acquiredAt.microsecondsSinceEpoch < 0 ||
      (access == null
          ? (s.planAuthorized ||
                refresh != null ||
                seconds != null ||
                s.expiresAt != null ||
                earliest != null)
          : (seconds == null ||
                !_validExpiresIn(seconds) ||
                s.expiresAt?.microsecondsSinceEpoch !=
                    s.acquiredAt.microsecondsSinceEpoch +
                        seconds * Duration.microsecondsPerSecond)) ||
      !_validEarliestRefresh(earliest)) {
    throw SiwcFailure.invalidStoredState;
  }
  final ctx = s._idContext;
  if (ctx.nonce.length > _maxProtectedBytes ||
      !_opaque(ctx.nonce) ||
      !_unixSeconds(ctx.originalIat) ||
      !_unixSeconds(ctx.latestIat) ||
      ctx.originalIat > ctx.latestIat ||
      (ctx.authTime != null &&
          (!_unixSeconds(ctx.authTime) || ctx.authTime! > ctx.originalIat)) ||
      _emailHint(ctx.emailHint) != ctx.emailHint) {
    throw SiwcFailure.invalidStoredState;
  }
  try {
    if (s.idToken.length > _maxProtectedBytes) {
      throw SiwcFailure.invalidStoredState;
    }
    final parts = s.idToken.split('.');
    if (parts.length != 3) throw SiwcFailure.invalidStoredState;
    final signature = _compactBytes(parts[2]);
    if (signature.length < 256 || signature.length > 1024) {
      throw SiwcFailure.invalidStoredState;
    }
    _checkSigningHeader(_uniqueObject(utf8.decode(_compactBytes(parts[0]))));
    final claims = _uniqueObject(utf8.decode(_compactBytes(parts[1])));
    final identity = _boundIdentity(
      claims,
      s.registration.clientId,
      ctx.nonce,
      ctx,
    );
    if (identity.subject != s.registration.subject ||
        identity.email != ctx.emailHint ||
        claims['iat'] != ctx.latestIat ||
        // A session without a refresh token cannot have been rotated. Its ID
        // and account hints must still describe the original authentication.
        (refresh == null &&
            (ctx.originalIat != ctx.latestIat ||
                ctx.emailHint != s.registration.email ||
                claims['nonce'] != ctx.nonce ||
                claims['auth_time'] != ctx.authTime)) ||
        (claims.containsKey('auth_time') &&
            claims['auth_time'] != ctx.authTime) ||
        (claims.containsKey('at_hash') &&
            (access == null ||
                _compactBytes(claims['at_hash'] as String).length != 16))) {
      throw SiwcFailure.invalidStoredState;
    }
  } catch (_) {
    throw SiwcFailure.invalidStoredState;
  }
}

List<int> _compactBytes(String segment) {
  final bytes = base64Url.decode(base64Url.normalize(segment));
  if (bytes.isEmpty || base64Url.encode(bytes).replaceAll('=', '') != segment) {
    throw SiwcFailure.invalidStoredState;
  }
  return bytes;
}
