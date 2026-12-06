import 'dart:convert';

import 'package:jose/jose.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

/// The private signing key lives only in this test process. No production key,
/// pre-signed token, network request, or fixed secret is needed.
final class SiwcTestTokens {
  SiwcTestTokens({this.kid = 'test-key'});

  final String kid;
  final _signer = JsonWebKey.generate('RS256');
  static const _allScopes =
      'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct';

  Map<String, dynamic> get jwk => {
    'kty': 'RSA',
    'kid': kid,
    'alg': 'RS256',
    'use': 'sig',
    'n': (_signer['n'] as String).replaceAll('=', ''),
    'e': (_signer['e'] as String).replaceAll('=', ''),
  };
  Map<String, dynamic> get jwks => {
    'keys': [jwk],
  };

  Map<String, dynamic> claims({
    required DateTime now,
    required String clientId,
    required String nonce,
    String subject = 'subject-example',
    String? email = 'example@example.invalid',
  }) {
    final seconds = now.millisecondsSinceEpoch ~/ 1000;
    return {
      'iss': siwcIssuer,
      'aud': clientId,
      'nonce': nonce,
      'sub': subject,
      'exp': seconds + 300,
      'iat': seconds,
      'email': ?email,
    };
  }

  String sign(Object? payload, {Map<String, dynamic>? header}) {
    String encode(List<int> bytes) =>
        base64Url.encode(bytes).replaceAll('=', '');
    final protected = encode(
      utf8.encode(jsonEncode(header ?? {'alg': 'RS256', 'kid': kid})),
    );
    final body = encode(utf8.encode(jsonEncode(payload)));
    final input = '$protected.$body';
    return '$input.${encode(_signer.sign(ascii.encode(input), algorithm: 'RS256'))}';
  }

  Map<String, dynamic> response({
    required String clientId,
    required String nonce,
    required DateTime now,
    String subject = 'subject-example',
    String? email = 'example@example.invalid',
    String? scope = _allScopes,
    int expiresIn = 3600,
    String? accessToken = 'access-example',
    String? refreshToken = 'refresh-example',
  }) => {
    'access_token': ?accessToken,
    'refresh_token': ?refreshToken,
    'id_token': sign(
      claims(
        now: now,
        clientId: clientId,
        nonce: nonce,
        subject: subject,
        email: email,
      ),
    ),
    if (accessToken != null) 'token_type': 'Bearer',
    if (accessToken != null) 'expires_in': expiresIn,
    'scope': ?scope,
  };

  Future<SiwcSession> session({
    required DateTime now,
    String hostId = 'urn:uuid:12345678-1234-4abc-8abc-123456789abc',
    String clientId = 'oaiapp_example',
    String subject = 'subject-example',
    String? email = 'example@example.invalid',
    String? scope = _allScopes,
    int expiresIn = 3600,
    String? accessToken = 'access-example',
    String? refreshToken = 'refresh-example',
  }) {
    const nonce = 'nonce-example';
    return verifySiwcSession(
      http: SiwcTestJwksHttp(jwks),
      response: response(
        clientId: clientId,
        nonce: nonce,
        now: now,
        subject: subject,
        email: email,
        scope: scope,
        expiresIn: expiresIn,
        accessToken: accessToken,
        refreshToken: refreshToken,
      ),
      clientId: clientId,
      hostId: hostId,
      nonce: nonce,
      acquiredAt: now,
      now: () => now,
    );
  }
}

final class SiwcTestJwksHttp extends SiwcHttp {
  SiwcTestJwksHttp(this.jwks);

  final requests = <Uri>[];
  Map<String, dynamic> jwks;
  static final discovery = Uri.parse(
    '$siwcIssuer/.well-known/openid-configuration',
  );
  static final keys = Uri.parse('$siwcIssuer/test-keys');

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) async {
    requests.add(uri);
    if (bearer != null) throw StateError('Unexpected bearer header');
    if (uri == discovery) {
      return {'issuer': siwcIssuer, 'jwks_uri': keys.toString()};
    }
    if (uri == keys) return jwks;
    throw StateError('Unexpected URI');
  }
}
