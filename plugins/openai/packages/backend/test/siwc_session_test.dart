import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

void main() {
  final now = DateTime.utc(2026, 10, 12, 14, 30, 0, 123);
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  const client = 'oaiapp_pending';
  const nonce = 'nonce-pending';
  const host = 'host-pending';
  late SiwcTestTokens tokens;
  late SiwcTestTokens other;
  late Map<String, dynamic> claims;
  late Map<String, dynamic> response;
  late SiwcTestJwksHttp http;
  setUpAll(() {
    tokens = SiwcTestTokens();
    // Same key ID, genuinely different key material.
    other = SiwcTestTokens();
    claims = tokens.claims(now: now, clientId: client, nonce: nonce);
  });
  setUp(() {
    response = tokens.response(clientId: client, nonce: nonce, now: now);
    http = SiwcTestJwksHttp(tokens.jwks);
  });
  Future<SiwcSession> verify({
    Map<String, dynamic>? body,
    SiwcRegistration? expected,
    DateTime? acquiredAt,
    DateTime Function()? clock,
    String hostId = host,
    String clientId = client,
  }) => verifySiwcSession(
    http: http,
    response: body ?? response,
    clientId: clientId,
    hostId: hostId,
    nonce: nonce,
    acquiredAt: acquiredAt ?? now,
    now: clock ?? () => now,
    expected: expected,
  );
  Future<SiwcSession> verifyId(String id) =>
      verify(body: {...response, 'id_token': id});
  final badIdentity = throwsA(same(SiwcFailure.invalidIdentity));
  final badResponse = throwsA(same(SiwcFailure.malformedResponse));

  test(
    'measures only aggregate active-session sizes, including UTF-8 and JSON escapes',
    () async {
      const email = 'a"\u{1f310}@f.invalid';
      const refresh = 'renew\\me';
      final session = await verify(
        body: {
          ...response,
          'id_token': tokens.sign({...claims, 'email': email}),
          'refresh_token': refresh,
        },
      );
      final sizes = session.measureCredentialBytes();
      expect(sizes.access, session.accessToken!.length);
      expect(sizes.refresh, refresh.length);
      expect(
        sizes.id,
        session.idToken.length,
      ); // Verified compact JWT is ASCII.
      final emailBytes = utf8.encode(email).length;
      expect(
        sizes.registration,
        host.length +
            client.length +
            siwcIssuer.length +
            session.registration.subject.length +
            emailBytes,
      );
      expect(
        sizes.continuity,
        nonce.length + 2 * '$seconds'.length + 'false'.length + emailBytes,
      );
      expect(
        sizes.grant,
        (response['scope'] as String).length +
            'Bearer'.length +
            '3600'.length +
            '${now.microsecondsSinceEpoch}'.length +
            '${session.expiresAt!.microsecondsSinceEpoch}'.length,
      );

      // Only empty strings/numeric placeholders, never construct a token bundle.
      const structure = {
        'access_token': '',
        'refresh_token': '',
        'id_token': '',
        'host_id': '',
        'client_id': '',
        'issuer': '',
        'subject': '',
        'email': '',
        'nonce': '',
        'original_iat': 0,
        'latest_iat': 0,
        'has_azp': false,
        'email_hint': '',
        'scope': '',
        'token_type': '',
        'acquired_at_us': 0,
        'expires_in': 0,
        'expires_at_us': 0,
      };
      // Remove placeholder scalar value bytes and add three escape backslashes:
      // one for the refresh token, one for each occurrence of the email hint.
      expect(
        sizes.overhead,
        jsonEncode(structure).length - 5 - 'false'.length + 3,
      );
      expect(
        sizes.total,
        sizes.access +
            sizes.refresh +
            sizes.id +
            sizes.registration +
            sizes.continuity +
            sizes.grant +
            sizes.overhead,
      );
    },
  );

  test(
    'ID-only sign-in requires neither bearer credentials nor access expiry',
    () async {
      final body = <String, dynamic>{'id_token': response['id_token']};
      final s = await verify(body: body);
      expect(s.registration.subject, claims['sub']);
      expect(s.planAuthorized, isFalse);
      expect(s.accessToken == null, isTrue);
      expect(s.refreshToken == null, isTrue);
      expect(s.tokenType, isNull);
      expect(s.expiresIn, isNull);
      expect(s.expiresAt, isNull);
      // A partial bearer grant must not be mistaken for identity-only sign-in.
      for (final field in <Map<String, dynamic>>[
        {'scope': 'chatgpt.tokens.use.direct'},
        {'scope': 'offline_access'},
        {'token_type': 'Bearer'},
        {'expires_in': 3600},
        {'refresh_token': 'refresh'},
        {'access_token': null},
        {'access_token': 'access'},
        {'earliest_refresh_at': 1000},
      ]) {
        await expectLater(verify(body: {...body, ...field}), badResponse);
      }
      await expectLater(
        verify(
          body: {
            'id_token': tokens.sign({...claims, 'at_hash': 'unknown'}),
          },
        ),
        badIdentity,
      );
    },
  );

  test(
    'an immutable registration and grant are built from the verified exchange',
    () async {
      response['earliest_refresh_at'] = seconds + 1700;
      response['token_type'] = 'bearer';
      final s = await verify();
      expect(s.registration.issuer, siwcIssuer);
      expect(s.registration.subject, claims['sub']);
      expect(s.registration.email, claims['email']);
      expect(s.registration.hostId, host);
      expect(s.registration.clientId, client);
      expect(s.accessToken == response['access_token'], isTrue);
      expect(s.refreshToken == response['refresh_token'], isTrue);
      expect(s.idToken == response['id_token'], isTrue);
      expect(s.tokenType, 'Bearer');
      expect(s.expiresIn, 3600);
      expect(s.acquiredAt, now);
      expect(s.expiresAt, now.add(const Duration(hours: 1)));
      expect(s.earliestRefreshAt, seconds + 1700);
      expect(s.scopes, (response['scope'] as String).split(' ').toSet());
      expect(s.planAuthorized, isTrue);
      expect(() => s.scopes.clear(), throwsUnsupportedError);
      expect(http.requests, [
        SiwcTestJwksHttp.discovery,
        SiwcTestJwksHttp.keys,
      ]);
    },
  );

  test(
    'absence of plan grant retains identity; never infer scopes from JWTs',
    () async {
      final id = tokens.sign({...claims, 'scope': 'chatgpt.tokens.use.direct'});
      for (final scope in [
        null,
        '',
        'openid email',
        'chatgpt.tokens.use.direct.extra',
      ]) {
        final s = await verify(
          body: {
            ...response,
            'scope': scope,
            'id_token': id,
            'access_token': id,
            'refresh_token': null,
          },
        );
        expect(s.registration.subject, claims['sub']);
        expect(s.planAuthorized, isFalse);
        expect(s.refreshToken == null, isTrue);
        expect(s.earliestRefreshAt, isNull);
      }
    },
  );

  test(
    'optional token fields are independent of identity and access expiry',
    () async {
      final body = {
        ...response,
        'scope': 'chatgpt.tokens.use.direct',
        'expires_in': 9000,
        'earliest_refresh_at': '2026-10-12T15:00:00Z',
        'id_token': tokens.sign({...claims}..remove('email')),
      }..remove('refresh_token');
      final s = await verify(body: body);
      expect(s.refreshToken == null, isTrue);
      expect(s.registration.email, isNull);
      expect(s.planAuthorized, isTrue);
      expect(s.earliestRefreshAt, '2026-10-12T15:00:00Z');
      expect(s.expiresAt, now.add(const Duration(seconds: 9000)));
      await expectLater(
        verify(body: {...body, 'scope': 'offline_access'}),
        badResponse,
      );
    },
  );

  test('malformed token replies fail before any key requests', () async {
    final invalid = <String, List<Object?>>{
      'access_token': [null, '', 'a b', 'a\r\nb', 1],
      'id_token': [null, '', ' ', 1],
      'token_type': [null, 'MAC', ' Bearer', 1],
      'expires_in': [null, 0, -1, '3600', 1.5, 0x7fffffffffffffff],
      'refresh_token': [null, '', 'a b', '\n', 1],
      'scope': [
        true,
        ['openid'],
        'open\tid',
        'openid\nchatgpt.tokens.use.direct',
      ],
      'earliest_refresh_at': [false, -1, {}, 'bad\nvalue'],
      'error': ['invalid_grant'],
    };
    for (final entry in invalid.entries) {
      for (final value in entry.value) {
        await expectLater(
          verify(body: {...response, entry.key: value}),
          badResponse,
          reason: entry.key,
        );
      }
    }
    expect(http.requests, isEmpty);
  });

  test(
    'access and ID expiry are checked after key lookup with distinct diagnostics',
    () async {
      // This token expires after one second; lookup ends exactly at access expiry.
      await expectLater(
        verify(
          body: {...response, 'expires_in': 1},
          clock: () => now.add(const Duration(seconds: 1)),
        ),
        throwsA(same(SiwcFailure.credentialRejected)),
      );
      await expectLater(
        verify(clock: () => now.add(const Duration(minutes: 5))),
        badIdentity,
      );
    },
  );

  test(
    'accepts scalar and singleton audiences with bound azp and at_hash',
    () async {
      final digest = sha256
          .convert(ascii.encode(response['access_token'] as String))
          .bytes;
      final hash = base64Url.encode(digest.sublist(0, 16)).replaceAll('=', '');
      for (final aud in [
        client,
        [client],
      ]) {
        final s = await verifyId(
          tokens.sign({
            ...claims,
            'aud': aud,
            'azp': client,
            'at_hash': hash,
            'nbf': seconds,
            'sid': 'session',
          }),
        );
        expect(s.registration.clientId, client);
      }
      await expectLater(
        verifyId(
          tokens.sign({
            ...claims,
            'aud': [client, 'untrusted'],
            'azp': client,
          }),
        ),
        badIdentity,
      );
    },
  );

  test(
    'a good signature does not excuse invalid registered or OIDC claims',
    () async {
      final invalid = <String, List<Object?>>{
        'iss': [null, '$siwcIssuer/'],
        'nonce': [null, '', 'previous', 1],
        'aud': [
          null,
          [],
          'other',
          [1, client],
          [client, 'other'],
        ],
        'azp': [null, 'other', 1],
        'sub': [null, 4, '', '   ', 's\r'],
        'exp': [null, '9999999999', seconds, seconds - 1],
        'iat': [null, seconds + 1, 3.5],
        'auth_time': [null, -1, seconds + 1, '1'],
        'nbf': [null, seconds + 1, '2'],
        'at_hash': [null, '', 'wrong'],
        'sid': [null, '', '   '],
      };
      for (final entry in invalid.entries) {
        for (final value in entry.value) {
          await expectLater(
            verifyId(tokens.sign({...claims, entry.key: value})),
            badIdentity,
            reason: entry.key,
          );
        }
      }
      for (final required in ['iss', 'sub', 'aud', 'nonce', 'exp', 'iat']) {
        await expectLater(
          verifyId(tokens.sign({...claims}..remove(required))),
          badIdentity,
          reason: required,
        );
      }
      await expectLater(verifyId(tokens.sign(['claims'])), badIdentity);
    },
  );

  test(
    'drops unusable or unsafe optional email hints, not the verified identity',
    () async {
      for (final value in [
        false,
        '',
        'example',
        'a@@b',
        'x@y\r\n',
        'a@foo\u202einvalid',
        '${'a' * 255}@b',
      ]) {
        final s = await verifyId(tokens.sign({...claims, 'email': value}));
        expect(s.registration.email, isNull);
        expect(s.registration.subject, claims['sub']);
      }
    },
  );

  test(
    'compares returning registration without using email as an identity key',
    () async {
      final selected = (await verify()).registration;
      response['id_token'] = tokens.sign({
        ...claims,
        'email': 'new@example.invalid',
      });
      expect(
        (await verify(expected: selected)).registration.email,
        'new@example.invalid',
      );
      response['id_token'] = tokens.sign({...claims, 'sub': 'other-user'});
      await expectLater(verify(expected: selected), badIdentity);
      response['id_token'] = tokens.sign({...claims, 'aud': 'other-client'});
      await expectLater(
        verify(expected: selected, clientId: 'other-client'),
        badIdentity,
      );
      response['id_token'] = tokens.sign(claims);
      await expectLater(
        verify(expected: selected, hostId: 'other-host'),
        badIdentity,
      );
      response['id_token'] = tokens.sign({
        ...claims,
        'aud': 'dynamic_agent_client',
      });
      await expectLater(verify(clientId: 'dynamic_agent_client'), badIdentity);
    },
  );

  test(
    'rejects a different signing key, changed payload or signature, and an unsigned token',
    () async {
      final parts = (response['id_token'] as String).split('.');
      final changed = tokens
          .sign({...claims, 'sub': 'another-subject'})
          .split('.');
      final sigBytes = base64Url.decode(base64Url.normalize(parts.last));
      sigBytes[0] ^= 1;
      final wrongSig = base64Url.encode(sigBytes).replaceAll('=', '');
      for (final id in [
        other.sign(claims),
        '${parts[0]}.${changed[1]}.${parts[2]}',
        '${parts[0]}.${parts[1]}.$wrongSig',
        '${parts[0]}.${parts[1]}.',
        '${parts.join('.')}=',
        '${parts.join('.')}\n',
        '${parts[0]}\n.${parts[1]}.${parts[2]}',
        '%${parts[0].codeUnitAt(0).toRadixString(16)}${parts[0].substring(1)}.${parts[1]}.${parts[2]}',
        'invalid',
        'A.B.C',
        '0.1.2.3.4',
      ]) {
        await expectLater(verifyId(id), badIdentity);
      }
    },
  );

  test(
    'signing header cannot choose another key source, algorithm, or critical extension',
    () async {
      for (final header in <Map<String, dynamic>>[
        {'alg': 'RS256'},
        {'kid': tokens.kid},
        for (final kid in [42, '', '  ', 'unknown'])
          {'alg': 'RS256', 'kid': kid},
        for (final alg in ['none', 'HS256', 'RS512', 'PS256'])
          {'alg': alg, 'kid': tokens.kid},
        for (final extra in [
          {'jwk': tokens.jwk},
          {'jku': 'https://example.invalid/keys'},
          {'x5u': 'https://example.invalid/cert'},
          {'x5c': <String>[]},
          {'typ': 'at+jwt'},
          {
            'crit': ['foo'],
            'foo': 'value',
          },
          {'b64': false},
        ])
          {'alg': 'RS256', 'kid': tokens.kid, ...extra},
      ]) {
        await expectLater(
          verifyId(tokens.sign(claims, header: header)),
          badIdentity,
        );
      }
      expect(http.requests.toSet(), {
        SiwcTestJwksHttp.discovery,
        SiwcTestJwksHttp.keys,
      });
    },
  );

  test('requires a single eligible public RSA verification key', () async {
    for (final patch in <Map<String, dynamic>>[
      {'kty': 'oct'},
      {'alg': 'RS384'},
      {'use': 'enc'},
      {
        'key_ops': ['encrypt'],
      },
      {'key_ops': 'verify'},
      {
        'key_ops': [true, 'verify'],
      },
      {'d': 'private'},
      {'n': ''},
      {'n': 'AA'},
      {'n': 'bad!'},
      {'e': 'AQ'},
    ]) {
      http.jwks = {
        'keys': [
          {...tokens.jwk, ...patch},
        ],
      };
      await expectLater(verify(), badIdentity);
    }
    for (final keys in [
      null,
      <String, dynamic>{},
      <Object?>[],
      [tokens.jwk, tokens.jwk],
    ]) {
      http.jwks = {'keys': keys};
      await expectLater(verify(), badIdentity);
    }
    http.jwks = {
      'keys': [
        {
            ...tokens.jwk,
            'key_ops': ['verify'],
          }
          ..remove('alg')
          ..remove('use'),
      ],
    };
    expect((await verify()).registration.clientId, client);
  });

  test(
    'refetch on every auth accepts rotation and cannot reuse a removed key',
    () async {
      await verify();
      http.jwks = other.jwks;
      await expectLater(verify(), badIdentity);
      expect(
        (await verifyId(other.sign(claims))).registration.subject,
        claims['sub'],
      );
      expect(http.requests, [
        for (var i = 0; i < 3; i++) ...[
          SiwcTestJwksHttp.discovery,
          SiwcTestJwksHttp.keys,
        ],
      ]);
    },
  );

  group('refresh', () {
    // Both the original access and ID token have expired at refresh time.
    final received = now.add(const Duration(hours: 2));
    final issued = received.millisecondsSinceEpoch ~/ 1000;
    const rotated = <String, dynamic>{
      'access_token': 'next-access',
      'refresh_token': 'next-refresh',
      'token_type': 'bearer',
      'expires_in': 900,
    };
    final authTime = seconds - 12;
    late SiwcSession previous;
    late Map<String, dynamic> renewedClaims;
    setUp(() async {
      previous = await verify(
        body: {
          ...response,
          'earliest_refresh_at': 'initial-only',
          'id_token': tokens.sign({
            ...claims,
            'auth_time': authTime,
            'azp': client,
          }),
        },
      );
      renewedClaims = {
        ...claims,
        'iat': issued,
        'exp': issued + 300,
        'azp': client,
        'email': 'changed@example.invalid',
      }..remove('nonce');
      http.requests.clear();
    });
    Future<SiwcSession> renew(
      Map<String, dynamic> body, {
      SiwcSession? from,
      DateTime Function()? clock,
    }) => verifySiwcRefresh(
      http: http,
      response: body,
      previous: from ?? previous,
      acquiredAt: received,
      now: clock ?? () => received,
    );

    test(
      'absent ID and scope rotate the pair without looking up keys',
      () async {
        final fresh = await renew({
          ...rotated,
          'earliest_refresh_at': 'undocumented-unit',
        });
        expect(fresh.registration, same(previous.registration));
        expect(fresh.idToken == previous.idToken, isTrue);
        expect(fresh.scopes, previous.scopes);
        expect(() => fresh.scopes.clear(), throwsUnsupportedError);
        expect(fresh.refreshToken == rotated['refresh_token'], isTrue);
        expect(
          fresh.requirePlanAccessToken(received) == rotated['access_token'],
          isTrue,
        );
        expect(fresh.acquiredAt, received);
        expect(fresh.expiresIn, 900);
        expect(fresh.expiresAt, received.add(const Duration(minutes: 15)));
        expect(fresh.earliestRefreshAt, 'undocumented-unit');
        expect(http.requests, isEmpty);
      },
    );

    test(
      'explicit scope narrows; neither a later omission nor ID claims restore it',
      () async {
        final narrowed = await renew({
          ...rotated,
          'scope': 'openid email',
          'id_token': tokens.sign({
            ...renewedClaims,
            'scope': 'chatgpt.tokens.use.direct',
          }),
        });
        expect(narrowed.scopes, {'openid', 'email'});
        expect(
          narrowed.containsPrivateValue('changed@example.invalid'),
          isTrue,
        );
        expect(narrowed.earliestRefreshAt, isNull);
        expect(
          () => narrowed.requirePlanAccessToken(received),
          throwsA(same(SiwcFailure.permission)),
        );
        final next = {
          ...rotated,
          'access_token': 'third-access',
          'refresh_token': 'third-refresh',
        };
        expect((await renew(next, from: narrowed)).planAuthorized, isFalse);
        await expectLater(
          renew({
            ...next,
            'scope': 'openid chatgpt.tokens.use.direct',
          }, from: narrowed),
          badResponse,
        );
      },
    );

    test(
      'partial, unrotated or malformed replies fail before key lookup',
      () async {
        for (final field in rotated.keys) {
          await expectLater(
            renew({...rotated}..remove(field)),
            badResponse,
            reason: field,
          );
        }
        final invalid = <String, List<Object?>>{
          'access_token': [
            null,
            '',
            'x\r\n',
            previous.accessToken,
            previous.refreshToken,
            rotated['refresh_token'],
          ],
          'refresh_token': [
            null,
            '',
            ' ',
            'x\n',
            1,
            previous.refreshToken,
            previous.accessToken,
          ],
          'token_type': [null, 'Basic', ' Bearer'],
          'expires_in': [null, 0, -1, 0x80000000, '1', 1.5],
          'scope': [
            null,
            '',
            'openid  email',
            'open\tid',
            'openid extra',
            ['openid'],
          ],
          'id_token': [null, '', ' ', 1],
          'earliest_refresh_at': [-1, {}, 'x' * 129, 'x\ny'],
          'error': ['invalid_grant'],
        };
        for (final entry in invalid.entries) {
          for (final value in entry.value) {
            await expectLater(
              renew({...rotated, entry.key: value}),
              badResponse,
              reason: entry.key,
            );
          }
        }
        expect(http.requests, isEmpty);
        expect(previous.refreshToken == response['refresh_token'], isTrue);
        expect(previous.accessToken == response['access_token'], isTrue);
      },
    );

    test(
      'ID supplied: verify rotated keys, optional nonce and new access hash',
      () async {
        http.jwks = other.jwks;
        final hash = sha256
            .convert(ascii.encode(rotated['access_token'] as String))
            .bytes;
        for (final extra in [
          <String, dynamic>{},
          {'nonce': nonce},
        ]) {
          final id = other.sign({
            ...renewedClaims,
            ...extra,
            'auth_time': authTime,
            'at_hash': base64Url
                .encode(hash.sublist(0, 16))
                .replaceAll('=', ''),
          });
          final fresh = await renew({...rotated, 'id_token': id});
          expect(fresh.idToken == id, isTrue);
          expect(fresh.registration, same(previous.registration));
          expect(fresh.registration.email, claims['email']);
        }
        await expectLater(
          renew({...rotated, 'id_token': tokens.sign(renewedClaims)}),
          badIdentity,
        );
        expect(http.requests, [
          for (var i = 0; i < 3; i++) ...[
            SiwcTestJwksHttp.discovery,
            SiwcTestJwksHttp.keys,
          ],
        ]);
      },
    );

    test(
      'a bad returned ID cannot fall back to the retained identity',
      () async {
        for (final override in <Map<String, dynamic>>[
          {'iss': '$siwcIssuer/'},
          {'sub': 'not-the-original'},
          {'aud': 'another-client'},
          {
            'aud': [client, 'untrusted'],
          },
          {'nonce': 'not-original'},
          {'nonce': null},
          {'auth_time': authTime + 1},
          {'auth_time': null},
          {'auth_time': issued},
          {'azp': 'not-the-client'},
          {'exp': issued},
          {'iat': issued + 1},
          {'iat': seconds - 1},
          {'nbf': issued + 1},
          {'at_hash': 'does-not-match'},
        ]) {
          await expectLater(
            renew({
              ...rotated,
              'id_token': tokens.sign({...renewedClaims, ...override}),
            }),
            badIdentity,
            reason: override.keys.single,
          );
        }
        for (final id in [
          previous.idToken,
          'malformed',
          tokens.sign({...renewedClaims}..remove('azp')),
          tokens.sign(
            renewedClaims,
            header: {'alg': 'none', 'kid': tokens.kid},
          ),
        ]) {
          await expectLater(renew({...rotated, 'id_token': id}), badIdentity);
        }
        final noAzp = await verify();
        await expectLater(
          renew({
            ...rotated,
            'id_token': tokens.sign(renewedClaims),
          }, from: noAzp),
          badIdentity,
        );
      },
    );

    test(
      'intervening ID without nonce/auth_time cannot erase original context',
      () async {
        final first = await renew({
          ...rotated,
          'id_token': tokens.sign(renewedClaims),
        });
        final next = {
          ...rotated,
          'access_token': 'third-access',
          'refresh_token': 'third-refresh',
        };
        for (final extra in [
          {'nonce': 'wrong'},
          {'auth_time': authTime - 1},
          {'iat': issued - 1},
        ]) {
          await expectLater(
            renew({
              ...next,
              'id_token': tokens.sign({...renewedClaims, ...extra}),
            }, from: first),
            badIdentity,
          );
        }
        final id = tokens.sign({
          ...renewedClaims,
          'nonce': nonce,
          'auth_time': authTime,
        });
        final second = await renew({...next, 'id_token': id}, from: first);
        expect(second.registration, same(previous.registration));
        expect(second.idToken == id, isTrue);
      },
    );

    test(
      'rechecks access lifetime at publication even after verifying the ID',
      () async {
        await expectLater(
          renew({
            ...rotated,
            'expires_in': 1,
            'id_token': tokens.sign(renewedClaims),
          }, clock: () => received.add(const Duration(seconds: 1))),
          throwsA(same(SiwcFailure.credentialRejected)),
        );
        expect(http.requests, [
          SiwcTestJwksHttp.discovery,
          SiwcTestJwksHttp.keys,
        ]);
      },
    );
  });
}
