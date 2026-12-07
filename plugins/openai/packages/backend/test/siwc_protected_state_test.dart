import 'dart:convert';

import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

const _host = 'urn:uuid:00000000-1234-4abc-8def-000000000000';
const _otherHost = 'urn:uuid:00000000-1234-4abc-8def-000000000001';
const _lifecycle = '0123456789abcdef0123456789abcdef';
const _client = 'oaiapp_example';
const _nonce = 'original-nonce';

SiwcProtectedState _active(
  SiwcSession s, {
  Iterable<String> cleanup = const [],
}) => SiwcProtectedState(
  hostId: _host,
  status: SiwcStatus.active,
  registration: s.registration,
  session: s,
  lifecycle: _lifecycle,
  priorRenewables: cleanup,
  unknownRemote: true,
);

// Supply synthetic managed-read replies, never a hand-constructed payload or
// test-only decoder. The real client checks its wire grammar before delivery.
Future<AdeleManagedPayload> _deliver(String text) async {
  late final AdeleHostRequestMultiplexer mux;
  mux = AdeleHostRequestMultiplexer(
    send: (request) {
      final reply = switch (request['method']) {
        'captureCurrentConfiguration' => {
          'capture': '${'a' * 32}-0000000000000001',
          'records': [
            {
              'collection': 'providers',
              'type': 'dev.adele.openai.siwc',
              'id': 'work',
              'values': <String, Object>{},
            },
          ],
          'isComplete': true,
        },
        'managedRead' => {
          'observation': 'b' * 32,
          'state': 'ready',
          'payload': text,
        },
        'releaseCapture' => {'released': true},
        _ => throw StateError('Unexpected credential request'),
      };
      mux.handleResponse({
        'kind': 'hostResponse',
        'requestId': request['requestId'],
        'ok': true,
        'payload': reply,
      });
    },
  );
  try {
    final capture = await AdeleCredentialClient(
      hostRequests: mux,
      hostInfrastructureContext: 'generation',
    ).captureCurrentConfiguration();
    try {
      final slot = capture.managedCredential(
        collection: 'providers',
        recordType: 'dev.adele.openai.siwc',
        recordId: 'work',
        slot: 'session',
      );
      return (await slot.read() as AdeleManagedReady).payload;
    } finally {
      await capture.release();
    }
  } finally {
    mux.close();
  }
}

Future<SiwcProtectedState> _restore(
  String text, {
  String hostId = _host,
}) async => SiwcProtectedState.restore(await _deliver(text), hostId: hostId);

void main() {
  final now = DateTime.utc(2020, 7, 6, 0, 0, 0, 8, 9);
  final iat = now.millisecondsSinceEpoch ~/ 1000;
  late SiwcTestTokens tokens;
  late SiwcSession initial;
  late Map<String, dynamic> claims;
  late String encoded;
  final bad = throwsA(same(SiwcFailure.invalidStoredState));

  setUpAll(() async {
    tokens = SiwcTestTokens();
    final response = tokens.response(
      clientId: _client,
      nonce: _nonce,
      now: now,
    );
    final digest = sha256.convert(
      ascii.encode(response['access_token'] as String),
    );
    claims = {
      ...tokens.claims(clientId: _client, nonce: _nonce, now: now),
      'aud': [_client],
      'azp': _client,
      'auth_time': iat - 60,
      'at_hash': base64Url
          .encode(digest.bytes.sublist(0, 16))
          .replaceAll('=', ''),
    };
    initial = await verifySiwcSession(
      http: SiwcTestJwksHttp(tokens.jwks),
      response: {
        ...response,
        'id_token': tokens.sign(claims),
        'earliest_refresh_at': 123,
      },
      clientId: _client,
      hostId: _host,
      nonce: _nonce,
      acquiredAt: now,
      now: () => now,
    );
    encoded = _active(initial).encode();
  });

  Map<String, dynamic> snapshot() =>
      jsonDecode(encoded) as Map<String, dynamic>;

  test(
    'restores expired grants exactly; cleanup-only tokens stay immutable',
    () async {
      final cleanup = ['old-1', r'old-"2\'];
      final state = _active(initial, cleanup: cleanup);
      cleanup.clear();
      final restored = await _restore(state.encode());
      expect(restored.hostId == _host, isTrue);
      expect(restored.status, SiwcStatus.active);
      expect(restored.lifecycle == _lifecycle, isTrue);
      expect(restored.unknownRemote, isTrue);
      expect(restored.priorRenewables.length, 2);
      expect(
        restored.priorRenewables.containsAll({'old-1', r'old-"2\'}),
        isTrue,
      );
      expect(() => restored.priorRenewables.clear(), throwsUnsupportedError);
      expect(restored.session!.sameCredentials(initial), isTrue);
      expect(restored.session!.registration, same(restored.registration));
      expect(restored.registration!.sameAccount(initial.registration), isTrue);
      expect(() => restored.session!.scopes.clear(), throwsUnsupportedError);
      expect(() {
        restored.session!.requirePlanAccessToken(
          now.add(const Duration(hours: 1)),
        );
      }, throwsA(same(SiwcFailure.credentialRejected)));
      expect(restored.toString().contains('old-1'), isFalse);
    },
  );

  test(
    'identity-only grant survives without gaining bearer or refresh authority',
    () async {
      final idOnly = await tokens.session(
        hostId: _host,
        now: now,
        scope: null,
        accessToken: null,
        refreshToken: null,
        email: null,
      );
      final s = (await _restore(_active(idOnly).encode())).session!;
      expect(s.sameCredentials(idOnly), isTrue);
      expect(s.planAuthorized, isFalse);
      expect(s.accessToken == null, isTrue);
      expect(s.registration.email == null, isTrue);
    },
  );

  test(
    'restored rotation uses original continuity, not old expiry or access hash',
    () async {
      final later = now.add(const Duration(hours: 3));
      final issued = later.millisecondsSinceEpoch ~/ 1000;
      final http = SiwcTestJwksHttp(tokens.jwks);
      Future<SiwcSession> rotate(
        SiwcSession previous,
        String suffix, {
        String? id,
      }) => verifySiwcRefresh(
        http: http,
        previous: previous,
        acquiredAt: later,
        now: () => later,
        response: {
          'access_token': 'rotated-access-$suffix',
          'refresh_token': 'rotated-refresh-$suffix',
          'token_type': 'Bearer',
          'expires_in': 900,
          'earliest_refresh_at': 'provider-hint',
          'id_token': ?id,
        },
      );
      final retained = await rotate((await _restore(encoded)).session!, 'one');
      final restored = (await _restore(_active(retained).encode())).session!;
      expect(restored.sameCredentials(retained), isTrue);
      expect(restored.idToken == initial.idToken, isTrue);
      expect(http.requests, isEmpty);

      // A verified later ID may omit nonce/auth_time and change the email hint.
      final renewedClaims =
          {
              ...claims,
              'iat': issued,
              'exp': issued + 60,
              'email': 'other@example.invalid',
            }
            ..remove('nonce')
            ..remove('auth_time')
            ..remove('at_hash');
      final renewed = await rotate(
        restored,
        'two',
        id: tokens.sign(renewedClaims),
      );
      final again = (await _restore(_active(renewed).encode())).session!;
      expect(again.sameCredentials(renewed), isTrue);
      expect(again.registration.email == initial.registration.email, isTrue);
      expect(again.containsPrivateValue('other@example.invalid'), isTrue);
      for (final change in [
        {'nonce': 'not-original'},
        {'auth_time': iat - 5},
        {'iat': iat},
      ]) {
        await expectLater(
          rotate(
            again,
            'three',
            id: tokens.sign({...renewedClaims, ...change}),
          ),
          throwsA(same(SiwcFailure.invalidIdentity)),
        );
      }
    },
  );

  test(
    'non-active states carry no grant; establishment has a distinct lifecycle',
    () async {
      for (final status in SiwcStatus.values.where(
        (s) => s != SiwcStatus.active,
      )) {
        final hasRegistration = status != SiwcStatus.unregistered;
        final blocked = hasRegistration && status != SiwcStatus.signedOut;
        final state = SiwcProtectedState(
          hostId: _host,
          status: status,
          lifecycle: hasRegistration ? null : _lifecycle,
          registration: hasRegistration ? initial.registration : null,
          priorRenewables: [if (blocked) 'cleanup-only'],
          unknownRemote: true,
        );
        final restored = await _restore(state.encode());
        expect(
          restored.registration?.clientId == (hasRegistration ? _client : null),
          isTrue,
        );
        expect(restored.status, status);
        expect(restored.unknownRemote, isTrue);
        expect(restored.session, isNull);
        expect(
          restored.lifecycle == (hasRegistration ? null : _lifecycle),
          isTrue,
        );
        expect(restored.priorRenewables.isNotEmpty, blocked);
        expect(state.encode().contains(initial.idToken), isFalse);
      }
      expect(
        () => SiwcProtectedState(
          hostId: _host,
          status: SiwcStatus.unregistered,
          registration: initial.registration,
        ),
        bad,
      );
      for (final patch in <Map<String, dynamic>>[
        {'status': 'signedOut'},
        {'status': 'invalidClient'},
        {'status': 'unregistered'},
        {'lifecycle': ''},
        {'lifecycle': _lifecycle.toUpperCase()},
        {'lifecycle': '${_lifecycle}a'},
        {'lifecycle': 7},
        {
          'prior_renewables': [initial.refreshToken],
        },
        {
          'prior_renewables': [initial.idToken],
        },
        {
          'prior_renewables': [initial.accessToken],
        },
        {
          'prior_renewables': ['a', 'a'],
        },
        {
          'prior_renewables': [false],
        },
      ]) {
        await expectLater(
          _restore(jsonEncode({...snapshot(), ...patch})),
          bad,
          reason: patch.keys.single,
        );
      }
      expect(
        () => SiwcProtectedState(
          hostId: _otherHost,
          status: SiwcStatus.signedOut,
          registration: initial.registration,
        ),
        bad,
      );
      expect(
        () => SiwcProtectedState(
          hostId: 'not-a-uuid',
          status: SiwcStatus.unregistered,
        ),
        bad,
      );
      await expectLater(_restore(encoded, hostId: _otherHost), bad);
      for (final property in [
        'registration',
        'session',
        'lifecycle',
        'status',
        'unknown_remote',
        'prior_renewables',
      ]) {
        await expectLater(
          _restore(jsonEncode(snapshot()..remove(property))),
          bad,
          reason: property,
        );
      }
    },
  );

  test(
    'byte and cleanup-token bounds reject rather than lose protected facts',
    () async {
      final eight = List.generate(8, (i) => 'prior-$i');
      expect(
        (await _restore(
          _active(initial, cleanup: eight).encode(),
        )).priorRenewables.length,
        8,
      );
      expect(() => _active(initial, cleanup: [...eight, 'one-too-many']), bad);
      final nine = [...eight, 'last-known'];
      SiwcProtectedState blocked(List<String> values) => SiwcProtectedState(
        hostId: _host,
        status: SiwcStatus.invalidClient,
        registration: initial.registration,
        priorRenewables: values,
      );
      expect(
        (await _restore(blocked(nine).encode())).priorRenewables.length,
        9,
      );
      expect(() => blocked([...nine, 'extra']), bad);
      expect(() => _active(initial, cleanup: [r'\' * 33000]), bad);
      expect(
        () => SiwcProtectedState(
          hostId: _host,
          status: SiwcStatus.signedOut,
          registration: initial.registration,
          priorRenewables: nine,
        ),
        bad,
      );

      const limit = 60 * 1024;
      final remaining = limit - utf8.encode(encoded).length;
      // Encoding one cleanup token adds exactly its bytes plus two quotes.
      final atLimit = _active(initial, cleanup: ['x' * (remaining - 2)]);
      expect(utf8.encode(atLimit.encode()).length, limit);
      expect(() => _active(initial, cleanup: ['x' * (remaining - 1)]), bad);
      expect(
        (await _restore(
          '${' ' * remaining}$encoded',
        )).session!.sameCredentials(initial),
        isTrue,
      );
      await expectLater(_restore('${' ' * (remaining + 1)}$encoded'), bad);
      final state = SiwcProtectedState(
        hostId: _host,
        status: SiwcStatus.signedOut,
        registration: initial.registration,
      ).encode();
      final unicode = state.replaceFirst(
        initial.registration.email!,
        '\u{1f310}@x.invalid',
      );
      await expectLater(
        _restore('${' ' * (limit - unicode.length)}$unicode'),
        bad,
      );
    },
  );

  test(
    'invalid wire text is rejected before any managed payload exists',
    () async {
      for (final text in ['', '\u0000$encoded', ' ' * (65536 + 1)]) {
        await expectLater(
          _deliver(text),
          throwsA(
            isA<AdeleManagedCredentialFailure>().having(
              (e) => e.kind,
              'kind',
              AdeleManagedCredentialFailureKind.credentialAccessFailed,
            ),
          ),
        );
      }
    },
  );

  test(
    'closed schema rejects duplicates, unexpected, null and mistyped fields',
    () async {
      for (final text in [
        '{',
        '[]',
        '$encoded{}',
        encoded.replaceFirst('"status":', r'"\u0073tatus":"active","status":'),
        encoded.replaceFirst(
          '"client_id":',
          '"client_id":"original","client_id":',
        ),
        encoded.replaceFirst('"scopes":', '"scopes":null,"scopes":'),
        encoded.replaceFirst('"nonce":', '"nonce":{"a":1,"a":2},"nonce":'),
        encoded.replaceFirst('"lifecycle":', '"other":true,"lifecycle":'),
        encoded.replaceFirst('"client_id":', '"extra":false,"client_id":'),
        encoded.replaceFirst('"nonce":', '"extra":false,"nonce":'),
        encoded.replaceFirst('"active"', '"authenticated"'),
        encoded.replaceFirst('"unknown_remote":true', '"unknown_remote":0'),
        encoded.replaceFirst('"client_id":', '"unused":null,"client_id":'),
      ]) {
        await expectLater(_restore(text), bad);
      }
    },
  );

  test(
    'invalid registration, grant and continuity never produce credentials',
    () async {
      for (final (section, changes) in <(String, Map<String, List<Object?>>)>[
        (
          'registration',
          {
            'client_id': [
              siwcDynamicClientId,
              'bad/client',
              'x' * 257,
              'other',
            ],
            'issuer': ['', '$siwcIssuer/'],
            'subject': ['other', 'bad\tword', 'a' * 256],
            'email': ['not-an-email', null],
          },
        ),
        (
          'session',
          {
            'access_token': [
              '',
              'a b',
              null,
              initial.refreshToken,
              initial.idToken,
            ],
            'refresh_token': [
              'a b',
              false,
              initial.accessToken,
              initial.idToken,
            ],
            'token_type': ['basic', 'bearer'],
            'scopes': [
              42,
              ['openid', ''],
              ['openid', 'openid'],
              [false],
            ],
            'expires_in': [0, -2, 0x80000000, 1.5, '3600'],
            'expires_at_us': [now.microsecondsSinceEpoch, 8640000000000000001],
            'acquired_at_us': [-1, now.microsecondsSinceEpoch + 1],
            'earliest_refresh_at': [-1, null, true, 'has spaces', 'a' * 129],
            'nonce': ['different'],
            'original_iat': [iat + 1, -1],
            'latest_iat': [iat - 1, iat + 1],
            'auth_time': [iat + 1, -1, iat - 70],
            'has_azp': [false, 'true'],
            'email_hint': ['new@example.invalid'],
          },
        ),
      ]) {
        for (final entry in changes.entries) {
          for (final value in entry.value) {
            final root = snapshot();
            (root[section] as Map<String, dynamic>)[entry.key] = value;
            await expectLater(
              _restore(jsonEncode(root)),
              bad,
              reason: entry.key,
            );
          }
        }
      }
      for (final key in [
        'access_token',
        'refresh_token',
        'id_token',
        'token_type',
        'expires_in',
        'expires_at_us',
        'nonce',
        'auth_time',
        'email_hint',
        'has_azp',
        'scopes',
      ]) {
        final root = snapshot();
        (root['session'] as Map<String, dynamic>).remove(key);
        await expectLater(_restore(jsonEncode(root)), bad, reason: key);
      }
    },
  );

  test(
    'retained compact ID has canonical segments, valid header and consistent relative claims',
    () async {
      final parts = initial.idToken.split('.');
      String segment(String value) =>
          base64Url.encode(utf8.encode(value)).replaceAll('=', '');
      String id(String body, {String? header}) =>
          '${header ?? parts.first}.$body.${parts.last}';
      for (final token in [
        'not-compact',
        '${initial.idToken}=',
        '${parts[0]}.${parts[1]}.AA',
        id(parts[1], header: segment('{"alg":"none","kid":"test"}')),
        id(
          parts[1],
          header: segment('{"alg":"none","alg":"RS256","kid":"test"}'),
        ),
        id(
          segment(jsonEncode(claims).replaceFirst('"iat":', '"iat":0,"iat":')),
        ),
        for (final entry in <Map<String, Object?>>[
          {'exp': iat},
          {'nbf': iat + 300},
          {'iat': iat + 1},
          {'auth_time': iat + 1},
          {'nonce': 'not-original'},
          {'iss': 'other'},
          {'sub': 'other'},
          {
            'aud': [_client, 'other'],
          },
          {'azp': 'other'},
          {'sid': ''},
          {'email': 'changed@example.invalid'},
          {'at_hash': 'invalid'},
        ])
          id(segment(jsonEncode({...claims, ...entry}))),
      ]) {
        final root = snapshot();
        (root['session'] as Map<String, dynamic>)['id_token'] = token;
        await expectLater(_restore(jsonEncode(root)), bad);
      }
    },
  );

  test(
    'account key ignores hints; exact snapshot comparison includes them and grant metadata',
    () async {
      final root = snapshot();
      final r = root['registration'] as Map<String, dynamic>;
      r['email'] = 'changed@example.invalid';
      final changed = await _restore(jsonEncode(root));
      expect(initial.registration.sameAccount(changed.registration!), isTrue);
      expect(initial.sameCredentials(changed.session!), isFalse);
      for (final entry in <Map<String, dynamic>>[
        {'access_token': 'other'},
        {'refresh_token': 'other'},
        {'earliest_refresh_at': '123'},
        {'original_iat': iat - 1},
        {
          'scopes': ['openid'],
        },
        {
          'expires_in': 10,
          'expires_at_us': now
              .add(const Duration(seconds: 10))
              .microsecondsSinceEpoch,
        },
      ]) {
        final root = snapshot();
        (root['session'] as Map<String, dynamic>).addAll(entry);
        expect(
          initial.sameCredentials((await _restore(jsonEncode(root))).session!),
          isFalse,
          reason: entry.keys.first,
        );
      }
      final other = await tokens.session(hostId: _otherHost, now: now);
      expect(initial.registration.sameAccount(other.registration), isFalse);
    },
  );
}
