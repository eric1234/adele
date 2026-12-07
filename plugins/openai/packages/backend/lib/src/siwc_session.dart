import 'dart:convert';
import 'dart:math';

import 'package:adele_plugin_backend_support/adele_backend_credentials.dart'
    show AdeleManagedPayload;
import 'package:crypto/crypto.dart';
import 'package:jose/jose.dart';

import 'siwc_host_id.dart' show validSiwcHostId;
import 'siwc_http.dart';

part 'siwc_protected_state.dart';

/// Identity established by the signed ID token. Email is a display hint only.
final class SiwcIdentity {
  const SiwcIdentity._(this.issuer, this.subject, this.email);

  final String issuer;
  final String subject;
  final String? email;
}

final class SiwcRegistration {
  const SiwcRegistration._(this.hostId, this.clientId, this.identity);

  final String hostId;
  final String clientId;
  final SiwcIdentity identity;
  String get issuer => identity.issuer;
  String get subject => identity.subject;
  String? get email => identity.email;

  // Email is a display/login hint, never an account selector.
  bool sameAccount(SiwcRegistration other) =>
      hostId == other.hostId &&
      clientId == other.clientId &&
      issuer == other.issuer &&
      subject == other.subject;
}

// Verified facts about the original authentication, not a new browser attempt.
// Keep these with the credentials, not the registration retained on sign-out.
final class _IdContext {
  const _IdContext(
    this.nonce,
    this.originalIat,
    this.latestIat,
    this.authTime,
    this.hasAzp,
    this.emailHint,
  );

  final String nonce;
  final int originalIat;
  final int latestIat;
  final int? authTime;
  final bool hasAzp;
  final String? emailHint;
}

/// Verified credentials. Only [SiwcProtectedState] serializes these facts.
final class SiwcSession {
  SiwcSession._({
    required this.registration,
    required this.accessToken,
    required this.refreshToken,
    required this.idToken,
    required _IdContext idContext,
    required this.scopes,
    required this.acquiredAt,
    required this.expiresIn,
    required this.expiresAt,
    required this.earliestRefreshAt,
  }) : _idContext = idContext;

  final SiwcRegistration registration;
  final String? accessToken;
  final String? refreshToken;
  final String idToken;
  final _IdContext _idContext;
  String? get tokenType => accessToken == null ? null : 'Bearer';
  final Set<String> scopes;
  bool get planAuthorized => scopes.contains(_planScope);
  final DateTime acquiredAt;
  final int? expiresIn;
  final DateTime? expiresAt;
  // Documented response field without a specified wire format or time unit.
  // Preserve an optional integer/string, but never use it to schedule refresh.
  final Object? earliestRefreshAt;

  /// Exact protected snapshot, including the hints and original sign-in facts.
  bool sameCredentials(SiwcSession other) =>
      registration.sameAccount(other.registration) &&
      registration.email == other.registration.email &&
      accessToken == other.accessToken &&
      refreshToken == other.refreshToken &&
      idToken == other.idToken &&
      _idContext.nonce == other._idContext.nonce &&
      _idContext.originalIat == other._idContext.originalIat &&
      _idContext.latestIat == other._idContext.latestIat &&
      _idContext.authTime == other._idContext.authTime &&
      _idContext.hasAzp == other._idContext.hasAzp &&
      _idContext.emailHint == other._idContext.emailHint &&
      scopes.length == other.scopes.length &&
      scopes.containsAll(other.scopes) &&
      acquiredAt == other.acquiredAt &&
      expiresIn == other.expiresIn &&
      expiresAt == other.expiresAt &&
      earliestRefreshAt == other.earliestRefreshAt;

  /// Construction has already verified the registration, token type and bearer
  /// syntax. Only the returned grant and the *current* token lifetime authorize
  /// plan use; neither identity nor possession of a refresh token is sufficient.
  String requirePlanAccessToken(DateTime now) {
    if (!planAuthorized) throw SiwcFailure.permission;
    final token = accessToken;
    if (token == null || expiresAt?.isAfter(now) != true) {
      throw SiwcFailure.credentialRejected;
    }
    return token;
  }

  late final List<String> _privateValues = <String>[
    ?accessToken,
    ?refreshToken,
    idToken,
    _idContext.nonce,
    registration.hostId,
    registration.clientId,
    registration.subject,
    ?registration.email,
    if (_idContext.emailHint != registration.email) ?_idContext.emailHint,
  ];

  bool containsPrivateValue(String value) => _privateValues.any(value.contains);
  late final int privateValueOverlap = _privateValues.fold<int>(
    0,
    (n, value) => value.length - 1 > n ? value.length - 1 : n,
  );

  bool safeModelId(Object? value) =>
      value is String && _slug.hasMatch(value) && !containsPrivateValue(value);

  /// Size evidence for one active session, not a persistence format or a bound.
  /// Count values and compact UTF-8 JSON overhead without encoding, joining, or
  /// returning sensitive strings. No host envelope or owner cleanup state.
  ({
    int access,
    int refresh,
    int id,
    int registration,
    int continuity,
    int grant,
    int overhead,
    int total,
  })
  measureCredentialBytes() {
    var overhead = 2; // Object braces.
    var fields = 0;
    int field(String key, Object? value) {
      if (value == null) return 0; // Omit absent fields.
      overhead += key.length + 3 + (fields++ == 0 ? 0 : 1); // "key": and comma
      if (value is int || value is bool) return value.toString().length;
      overhead += 2; // String quotes. Scopes are one space-separated string.
      final parts = value is String ? [value] : value as Set<String>;
      var bytes = 0;
      var first = true;
      for (final part in parts) {
        if (!first) bytes++;
        first = false;
        for (final rune in part.runes) {
          // Verified values have no control characters. Quote/backslash escape.
          if (rune == 0x22 || rune == 0x5c) overhead++;
          bytes += switch (rune) {
            < 0x80 => 1,
            < 0x800 => 2,
            < 0x10000 => 3,
            _ => 4,
          };
        }
      }
      return bytes;
    }

    final access = field('access_token', accessToken);
    final refresh = field('refresh_token', refreshToken);
    final id = field('id_token', idToken);
    final reg =
        field('host_id', registration.hostId) +
        field('client_id', registration.clientId) +
        field('issuer', registration.issuer) +
        field('subject', registration.subject) +
        field('email', registration.email);
    final ctx = _idContext;
    final continuity =
        field('nonce', ctx.nonce) +
        field('original_iat', ctx.originalIat) +
        field('latest_iat', ctx.latestIat) +
        field('auth_time', ctx.authTime) +
        field('has_azp', ctx.hasAzp) +
        field('email_hint', ctx.emailHint);
    final grant =
        field('scope', scopes) +
        field('token_type', tokenType) +
        field('acquired_at_us', acquiredAt.microsecondsSinceEpoch) +
        field('expires_in', expiresIn) +
        field('expires_at_us', expiresAt?.microsecondsSinceEpoch) +
        field('earliest_refresh_at', earliestRefreshAt);
    return (
      access: access,
      refresh: refresh,
      id: id,
      registration: reg,
      continuity: continuity,
      grant: grant,
      overhead: overhead,
      total: access + refresh + id + reg + continuity + grant + overhead,
    );
  }
}

final _slug = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
const _planScope = 'chatgpt.tokens.use.direct';
final _bearer = RegExp(r'^[a-zA-Z0-9._~+/-]+=*$'); // RFC 6750 b64token
final _visibleAscii = RegExp(r'^[\x21-\x7e]+$');
final _scopeToken = RegExp(r'^[\x21\x23-\x5b\x5d-\x7e]+$'); // RFC 6749

bool _opaque(Object? value) => value is String && _visibleAscii.hasMatch(value);

bool _validExpiresIn(Object? seconds) =>
    seconds is int && seconds > 0 && seconds <= 0x7fffffff;

bool _validEarliestRefresh(Object? value) =>
    value == null ||
    (value is int && value >= 0) ||
    (value is String && value.length <= 128 && _opaque(value));

Future<SiwcSession> verifySiwcSession({
  required SiwcHttp http,
  required Map<String, dynamic> response,
  required String clientId,
  required String hostId,
  required String nonce,
  required DateTime acquiredAt,
  required DateTime Function() now,
  SiwcRegistration? expected,
}) => _verifyTokenResponse(
  http: http,
  response: response,
  hostId: hostId,
  clientId: clientId,
  nonce: nonce,
  acquiredAt: acquiredAt,
  now: now,
  expected: expected,
);

/// Verify the complete rotation before exposing any of its credentials. An
/// omitted ID token is not an assertion: retain the last verified ID as a hint.
Future<SiwcSession> verifySiwcRefresh({
  required SiwcHttp http,
  required Map<String, dynamic> response,
  required SiwcSession previous,
  required DateTime acquiredAt,
  required DateTime Function() now,
}) => _verifyTokenResponse(
  http: http,
  response: response,
  hostId: previous.registration.hostId,
  clientId: previous.registration.clientId,
  nonce: previous._idContext.nonce,
  acquiredAt: acquiredAt,
  now: now,
  expected: previous.registration,
  previous: previous,
);

Future<SiwcSession> _verifyTokenResponse({
  required SiwcHttp http,
  required Map<String, dynamic> response,
  required String clientId,
  required String hostId,
  required String nonce,
  required DateTime acquiredAt,
  required DateTime Function() now,
  required SiwcRegistration? expected,
  SiwcSession? previous,
}) async {
  final Object? refresh = response['refresh_token'];
  final Object? id = response['id_token'];
  if (response.containsKey('error') ||
      (refresh != null && !_opaque(refresh)) ||
      ((previous == null || response.containsKey('id_token')) &&
          (id is! String || id.trim().isEmpty))) {
    throw SiwcFailure.malformedResponse;
  }
  if (previous != null &&
      (previous.refreshToken == null ||
          refresh == null ||
          refresh == previous.refreshToken ||
          refresh == previous.accessToken ||
          refresh == previous.idToken ||
          refresh == id ||
          !response.containsKey('access_token'))) {
    throw SiwcFailure.malformedResponse;
  }
  final Object? scope = response['scope'];
  if (scope != null && scope is! String) throw SiwcFailure.malformedResponse;
  // RFC 6749 sections 5.1 and 6: this refresh requests no scope change.
  // Inherit only a previously returned grant, never the initial requested set.
  final scopes = <String>{};
  if (previous != null && !response.containsKey('scope')) {
    scopes.addAll(previous.scopes);
  } else if (previous != null && (scope == null || scope == '')) {
    throw SiwcFailure.malformedResponse;
  } else if (scope is String && scope.isNotEmpty) {
    for (final token in scope.split(' ')) {
      if (!_scopeToken.hasMatch(token) ||
          (previous != null && !previous.scopes.contains(token))) {
        throw SiwcFailure.malformedResponse;
      }
      scopes.add(token);
    }
  }
  if (scopes.contains('offline_access') && refresh == null) {
    throw SiwcFailure.malformedResponse;
  }
  final received = acquiredAt.toUtc();
  final String? access;
  final int? expiresIn;
  final DateTime? expiry;
  if (response.containsKey('access_token')) {
    final Object? raw = response['access_token'];
    final Object? type = response['token_type'];
    final Object? seconds = response['expires_in'];
    if (raw is! String ||
        !_bearer.hasMatch(raw) ||
        (previous != null &&
            (raw == previous.accessToken ||
                raw == previous.refreshToken ||
                raw == previous.idToken ||
                raw == id ||
                raw == refresh)) ||
        type is! String ||
        type.toLowerCase() != 'bearer' ||
        !_validExpiresIn(seconds)) {
      throw SiwcFailure.malformedResponse;
    }
    access = raw;
    expiresIn = seconds as int;
    try {
      expiry = received.add(Duration(seconds: expiresIn));
    } on ArgumentError {
      throw SiwcFailure.malformedResponse;
    }
  } else if (scopes.contains(_planScope) ||
      scopes.contains('offline_access') ||
      refresh != null ||
      const [
        'token_type',
        'expires_in',
        'earliest_refresh_at',
      ].any(response.containsKey)) {
    throw SiwcFailure.malformedResponse;
  } else {
    // Standard identity-only sign-in has no bearer grant or access expiry.
    access = null;
    expiresIn = null;
    expiry = null;
  }
  final Object? earliest = response['earliest_refresh_at'];
  if (!_validEarliestRefresh(earliest)) {
    throw SiwcFailure.malformedResponse;
  }
  if (!_opaque(hostId) ||
      !_opaque(clientId) ||
      clientId == 'dynamic_agent_client' ||
      !_opaque(nonce)) {
    throw SiwcFailure.invalidIdentity;
  }

  final DateTime current;
  final _IdContext context;
  final SiwcRegistration registration;
  if (id is String) {
    // Fresh trusted discovery/keys for every supplied assertion, then read
    // the clock. HTTP failures keep their own sanitized classification.
    final jwks = await http.getJson(await http.metadataEndpoint('jwks_uri'));
    final claims = await _verifiedClaims(id, jwks);
    current = now().toUtc();
    final original = previous?._idContext;
    final identity = _identity(
      claims,
      clientId,
      nonce,
      access,
      current,
      original,
    );
    final verified = SiwcRegistration._(hostId, clientId, identity);
    if (expected != null && !expected.sameAccount(verified)) {
      throw SiwcFailure.invalidIdentity;
    }
    registration = previous?.registration ?? verified;
    final iat = claims['iat'] as int;
    context = _IdContext(
      nonce,
      original?.originalIat ?? iat,
      iat,
      original?.authTime ?? claims['auth_time'] as int?,
      claims.containsKey('azp'),
      identity.email,
    );
  } else {
    // OIDC Core 12.2: the refresh need not include an ID token. Do not
    // re-verify the retained token or use its expiry to gate this access grant.
    registration = previous!.registration;
    context = previous._idContext;
    current = now().toUtc();
  }
  if (expiry != null && !expiry.isAfter(current)) {
    throw SiwcFailure.credentialRejected;
  }
  return SiwcSession._(
    registration: registration,
    accessToken: access,
    refreshToken: refresh as String?,
    idToken: id as String? ?? previous!.idToken,
    idContext: context,
    scopes: Set.unmodifiable(scopes),
    acquiredAt: received,
    expiresIn: expiresIn,
    expiresAt: expiry,
    earliestRefreshAt: earliest,
  );
}

Future<Map<String, dynamic>> _verifiedClaims(
  String compact,
  Map<String, dynamic> jwks,
) async {
  try {
    final jws = JsonWebSignature.fromCompactSerialization(compact);
    // jose normalizes encoded segments when verifying. Require unpadded,
    // canonical base64url so it verifies exactly the supplied signing input.
    if (compact != jws.toCompactSerialization()) {
      throw SiwcFailure.invalidIdentity;
    }
    final header = jws.commonProtectedHeader.toJson();
    _checkSigningHeader(header);
    final Object? kid = header['kid'];
    final Object? keys = jwks['keys'];
    if (keys is! List<Object?>) throw SiwcFailure.invalidIdentity;
    final key = keys
        .whereType<Map<String, dynamic>>()
        .where((k) => k['kid'] == kid)
        .single;
    final Object? ops = key['key_ops'];
    if (key['kty'] != 'RSA' ||
        (key.containsKey('alg') && key['alg'] != 'RS256') ||
        (key.containsKey('use') && key['use'] != 'sig') ||
        (key.containsKey('key_ops') &&
            (ops is! List<Object?> ||
                !ops.every((op) => op is String) ||
                !ops.contains('verify'))) ||
        const ['d', 'p', 'q', 'dp', 'dq', 'qi', 'oth'].any(key.containsKey)) {
      throw SiwcFailure.invalidIdentity;
    }
    // The trust anchor is the discovered JWKS, not an accompanying certificate.
    // Bound RSA work and require a public key of at least 2048 bits (RFC 7518).
    final modulus = _keyInteger(key['n'], 1024);
    final exponent = _keyInteger(key['e'], 4);
    if (modulus.length < 256 ||
        (modulus.length == 256 && modulus.first < 128) ||
        modulus.last.isEven ||
        exponent.last.isEven ||
        (exponent.length == 1 && exponent.first < 3) ||
        jws.recipients.single.data.length != modulus.length) {
      throw SiwcFailure.invalidIdentity;
    }
    final store = JsonWebKeyStore()
      ..addKey(
        JsonWebKey.fromJson({
          'kty': 'RSA',
          'n': key['n'],
          'e': key['e'],
          'kid': kid,
          'alg': 'RS256',
          'use': 'sig',
        }),
      );
    final payload = await jws.getPayload(
      store,
      allowedAlgorithms: const ['RS256'],
    );
    final Object? claims = payload.jsonContent;
    if (claims is Map<String, dynamic>) return claims;
  } catch (_) {
    // JOSE, JSON and type errors can contain the token, header or key material.
  }
  throw SiwcFailure.invalidIdentity;
}

List<int> _keyInteger(Object? s, int maxBytes) {
  if (s is! String || s.length > (maxBytes * 4 + 2) ~/ 3) {
    throw SiwcFailure.invalidIdentity;
  }
  final bytes = base64Url.decode(base64Url.normalize(s));
  if (bytes.isEmpty ||
      bytes.first == 0 ||
      base64Url.encode(bytes).replaceAll('=', '') != s) {
    throw SiwcFailure.invalidIdentity;
  }
  return bytes;
}

bool _unixSeconds(Object? v) => v is int && v >= 0 && v <= 8640000000000;

void _checkSigningHeader(Map<String, dynamic> header) {
  final Object? type = header['typ'];
  if (header['alg'] != 'RS256' ||
      !_opaque(header['kid']) ||
      (header.containsKey('typ') &&
          (type is! String ||
              !const {
                'jwt',
                'application/jwt',
              }.contains(type.toLowerCase()))) ||
      const [
        'crit',
        'b64',
        'jwk',
        'jku',
        'x5u',
        'x5c',
      ].any(header.containsKey)) {
    throw SiwcFailure.invalidIdentity;
  }
}

SiwcIdentity _identity(
  Map<String, dynamic> claims,
  String clientId,
  String nonce,
  String? accessToken,
  DateTime now,
  _IdContext? original,
) {
  final identity = _boundIdentity(claims, clientId, nonce, original);
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  if ((claims['exp'] as int) <= seconds ||
      (claims['iat'] as int) > seconds ||
      (claims['nbf'] as int? ?? 0) > seconds) {
    throw SiwcFailure.invalidIdentity;
  }
  if (claims.containsKey('at_hash')) {
    if (accessToken == null) throw SiwcFailure.invalidIdentity;
    final digest = sha256.convert(ascii.encode(accessToken)).bytes;
    if (claims['at_hash'] !=
        base64Url
            .encode(digest.sublist(0, digest.length ~/ 2))
            .replaceAll('=', '')) {
      throw SiwcFailure.invalidIdentity;
    }
  }
  return identity;
}

// Clock- and bearer-independent facts shared by verification and protected
// restore. A retained assertion may predate the current access grant.
SiwcIdentity _boundIdentity(
  Map<String, dynamic> claims,
  String clientId,
  String nonce,
  _IdContext? original,
) {
  final Object? aud = claims['aud'];
  // OIDC Core 3.1.3.7: reject additional audiences not trusted by the client.
  // This public-client registration has no configured trusted co-audiences.
  final intended =
      aud == clientId ||
      (aud is List<Object?> && aud.length == 1 && aud.single == clientId);
  final Object? sub = claims['sub'];
  if (claims['iss'] != siwcIssuer ||
      ((original == null || claims.containsKey('nonce')) &&
          claims['nonce'] != nonce) ||
      sub is! String ||
      sub.length > 255 ||
      !_opaque(sub) ||
      !intended ||
      (claims.containsKey('azp') && claims['azp'] != clientId) ||
      (original != null && claims.containsKey('azp') != original.hasAzp) ||
      (claims.containsKey('sid') && !_opaque(claims['sid']))) {
    throw SiwcFailure.invalidIdentity;
  }
  final Object? exp = claims['exp'];
  final Object? iat = claims['iat'];
  final Object? nbf = claims['nbf'];
  final Object? authTime = claims['auth_time'];
  if (exp is! int ||
      !_unixSeconds(exp) ||
      iat is! int ||
      !_unixSeconds(iat) ||
      exp <= iat ||
      (original != null && iat < original.latestIat) ||
      (claims.containsKey('auth_time') &&
          (authTime is! int ||
              !_unixSeconds(authTime) ||
              authTime > (original?.originalIat ?? iat) ||
              (original?.authTime != null &&
                  authTime != original!.authTime))) ||
      (claims.containsKey('nbf') &&
          (nbf is! int || !_unixSeconds(nbf) || nbf >= exp))) {
    throw SiwcFailure.invalidIdentity;
  }
  return SiwcIdentity._(siwcIssuer, sub, _emailHint(claims['email']));
}

// A usable display/login hint, not validation of ownership or an identity key.
// Omit malformed hints instead of invalidating a sound account registration.
String? _emailHint(Object? value) {
  if (value is! String ||
      value.length > 254 ||
      value.contains(RegExp(r'[\p{C}\p{Z}]', unicode: true))) {
    return null;
  }
  final at = value.indexOf('@');
  return at > 0 && at < value.length - 1 && at == value.lastIndexOf('@')
      ? value
      : null;
}
