import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

const _model = 'gpt-6.2-sol';
const _rotatedAccess = 'fixture-rotated-access';
const _rotatedRefresh = 'fixture-rotated-refresh';
final _models = Uri.parse('https://api.openai.com/v1/models');
final _responses = Uri.parse('https://api.openai.com/v1/responses');
final _revoke = Uri.parse('$siwcIssuer/fixture-revoke');
final _unavailable = throwsA(
  isA<ModelCatalogFailure>().having((f) => f.code, 'code', 'unavailable'),
);

void main() {
  final issued = DateTime.utc(2026, 11, 15);
  late SiwcTestTokens tokens;
  late SiwcSession initial, returning;
  setUpAll(() async {
    tokens = SiwcTestTokens();
    initial = await tokens.session(now: issued);
    returning = await tokens.session(
      now: issued,
      accessToken: 'fixture-returning-access',
      refreshToken: 'fixture-returning-refresh',
    );
  });

  late DateTime now;
  late SiwcAuth owner;
  late SiwcModelCatalog catalog;
  late OpenAiModelProvider provider;
  late SiwcProviderHttp inference;
  late SiwcHttp http;
  late Completer<void> refreshing, releaseRefresh;
  Completer<void>? nextClockRead;
  late FutureOr<String> Function() list;
  final routes = <Uri>[];
  final catalogBearers = <String?>[], revoked = <String?>[];

  SiwcModelCatalog bindCatalog(SiwcAuth selected) {
    final result = SiwcModelCatalog(selected.bind(), http: http);
    addTearDown(result.close);
    return result;
  }

  OpenAiModelProvider bindProvider(SiwcAuth selected) {
    final result = OpenAiModelProvider.siwc(
      authorization: selected.bind(),
      httpClient: inference,
    );
    addTearDown(result.close);
    return result;
  }

  setUp(() async {
    now = issued;
    nextClockRead = null;
    refreshing = Completer<void>();
    releaseRefresh = Completer<void>();
    list = () => _model;
    routes.clear();
    catalogBearers.clear();
    revoked.clear();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      res.headers.contentType = ContentType.json;
      switch (req.uri.path) {
        case '/v1/models':
          expect(req.method, 'GET');
          catalogBearers.add(
            req.headers.value(HttpHeaders.authorizationHeader),
          );
          res.write(
            jsonEncode({
              'models': [
                {
                  'visibility': 'list',
                  'slug': await list(),
                  'display_name': 'Visible',
                },
              ],
            }),
          );
        case '/api/accounts/oauth/token':
          final form = Uri.splitQueryString(
            await utf8.decoder.bind(req).join(),
          );
          expect(form['refresh_token'] == initial.refreshToken, isTrue);
          expect(form['client_id'] == initial.registration.clientId, isTrue);
          if (!refreshing.isCompleted) refreshing.complete();
          await releaseRefresh.future;
          res.write(
            jsonEncode({
              'token_type': 'Bearer',
              'access_token': _rotatedAccess,
              'refresh_token': _rotatedRefresh,
              'expires_in': 3600,
            }),
          );
        case '/.well-known/openid-configuration':
          res.write(
            jsonEncode({
              'issuer': siwcIssuer,
              'revocation_endpoint': '$_revoke',
            }),
          );
        case '/fixture-revoke':
          final form = Uri.splitQueryString(
            await utf8.decoder.bind(req).join(),
          );
          expect(form['client_id'] == initial.registration.clientId, isTrue);
          revoked.add(form['token']);
        default:
          fail('Unexpected SIWC route');
      }
      await res.close();
    });
    http = SiwcHttp.forTesting((uri) {
      routes.add(uri);
      return uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port);
    });
    owner = SiwcAuth(
      initial,
      http: http,
      now: () {
        // A second consumer reads the clock on acquire. Signal its admission
        // while the first exchange is still blocked at the loopback peer.
        nextClockRead?.complete();
        nextClockRead = null;
        return now;
      },
    );
    addTearDown(() async {
      if (!releaseRefresh.isCompleted) releaseRefresh.complete();
      try {
        await owner.retire();
        expect(
          routes.every(
            {
              _models,
              siwcTokenEndpoint,
              SiwcTestJwksHttp.discovery,
              _revoke,
            }.contains,
          ),
          isTrue,
        );
      } finally {
        await server.close(force: true);
      }
    });
    inference = SiwcProviderHttp([]);
    catalog = bindCatalog(owner);
    provider = bindProvider(owner);
  });

  int attempts(Uri uri) => routes.where((route) => route == uri).length;

  Future<void> completed(OpenAiModelProvider peer) async {
    inference.responses.add(
      SiwcProviderResponse()
        ..send({
          'type': 'response.output_item.done',
          'item': {
            'type': 'message',
            'id': 'message',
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
        })
        ..complete(),
    );
    final events = await peer.invoke(_request).toList();
    expect(events.last.terminal?.settlement, ModelProviderSettlement.completed);
    expect(inference.urls.every((uri) => uri == _responses), isTrue);
  }

  Future<void> expectFenced() async {
    final gets = attempts(_models), posts = inference.urls.length;
    await expectLater(catalog.listModels(), _unavailable);
    final events = await provider.invoke(_request).toList();
    expect(
      events.single.terminal?.failure?.kind,
      ModelProviderFailureKind.authentication,
    );
    expect(attempts(_models), gets);
    expect(inference.urls.length, posts);
  }

  test(
    'fresh demand, shared renewal, then sign-out of the latest session',
    () async {
      expect((await catalog.listModels()).models.single.modelId, _model);
      await completed(provider);
      expect(attempts(siwcTokenEndpoint), 0);
      now = owner.renewalAt!;
      final listing = catalog.listModels();
      await refreshing.future;
      final joined = nextClockRead = Completer<void>();
      final invocation = completed(provider);
      await joined.future;
      expect(attempts(_models), 1);
      expect(inference.urls.length, 1);
      releaseRefresh.complete();
      expect((await listing).models.single.modelId, _model);
      await invocation;
      expect(owner.revision, 1);
      expect(attempts(siwcTokenEndpoint), 1);
      final expected = [initial.accessToken!, _rotatedAccess];
      _expectBearers(catalogBearers, expected);
      _expectBearers(
        inference.requests.map((r) => r.headers.value('authorization')),
        expected,
      );
      expect(revoked.length, 0);
      expect(await owner.signOut(), SiwcRevocation.confirmed);
      expect(revoked.single == _rotatedRefresh, isTrue);
      await expectFenced();
    },
  );

  test(
    'closing catalog settles its waiter without cancelling inference renewal',
    () async {
      now = owner.renewalAt!;
      final abandoned = expectLater(catalog.listModels(), _unavailable);
      await refreshing.future;
      final joined = nextClockRead = Completer<void>();
      final invocation = completed(provider);
      await joined.future;
      catalog.close();
      await abandoned; // Must finish even though the refresh POST is outstanding.
      expect(revoked.length, 0);
      releaseRefresh.complete();
      await invocation;
      await completed(provider);
      await expectLater(catalog.listModels(), _unavailable);
      expect(attempts(_models), 0);
      expect(attempts(siwcTokenEndpoint), 1);
      _expectBearers(
        inference.requests.map((r) => r.headers.value('authorization')),
        [_rotatedAccess, _rotatedAccess],
      );
      expect(revoked.length, 0);
    },
  );

  test(
    'cancelling inference leaves a concurrent catalog renewal usable',
    () async {
      now = owner.renewalAt!;
      final events = <ModelProviderEvent>[];
      final sub = provider.invoke(_request).listen(events.add);
      await refreshing.future;
      final joined = nextClockRead = Completer<void>();
      final listing = catalog.listModels();
      await joined.future;
      await sub.cancel();
      releaseRefresh.complete();
      expect((await listing).models.single.modelId, _model);
      expect(events.length, 0);
      expect(inference.urls.length, 0);
      expect(attempts(siwcTokenEndpoint), 1);
      _expectBearers(catalogBearers, [_rotatedAccess]);
      expect(revoked.length, 0);
    },
  );

  test(
    'sign-out during shared renewal drains its result only for revocation',
    () async {
      now = owner.renewalAt!;
      final listing = expectLater(catalog.listModels(), _unavailable);
      await refreshing.future;
      final joined = nextClockRead = Completer<void>();
      final invocation = provider.invoke(_request).toList();
      await joined.future;
      final logout = owner.signOut();
      await expectFenced();
      releaseRefresh.complete();
      await listing;
      expect(
        (await invocation).single.terminal?.failure?.kind,
        ModelProviderFailureKind.authentication,
      );
      expect(await logout, SiwcRevocation.confirmed);
      expect(revoked.single == _rotatedRefresh, isTrue);
      expect(attempts(siwcTokenEndpoint), 1);
      expect(attempts(_models), 0);
      expect(inference.urls.length, 0);
    },
  );

  test('another registration is independent, not a fallback', () async {
    now = owner.renewalAt!;
    final otherSession = await tokens.session(
      now: now,
      clientId: 'other-issued-client',
      subject: 'other-subject',
      accessToken: 'other-access',
      refreshToken: 'other-refresh',
    );
    final oauth = SiwcProviderAuthHttp();
    final other = SiwcAuth(otherSession, http: oauth, now: () => now);
    addTearDown(other.retire);
    final otherCatalog = bindCatalog(other),
        otherProvider = bindProvider(other);

    final listing = catalog.listModels();
    await refreshing.future;
    list = () => 'second-model';
    expect(
      (await otherCatalog.listModels()).models.single.modelId,
      'second-model',
    );
    await completed(otherProvider);
    list = () => _model;
    releaseRefresh.complete();
    expect((await listing).models.single.modelId, _model);
    expect(await owner.signOut(), SiwcRevocation.confirmed);
    await expectFenced(); // No retry with the other account's still-valid bearer.
    _expectBearers(catalogBearers, [otherSession.accessToken!, _rotatedAccess]);
    _expectBearers(
      inference.requests.map((r) => r.headers.value('authorization')),
      [otherSession.accessToken!],
    );
    expect(oauth.refreshes, 0);
    expect(oauth.revocations, 0);
    expect(revoked.single == _rotatedRefresh, isTrue);
  });

  for (final fence in ['sign-out', 'reauthorization', 'rotation']) {
    test('catalog cannot publish a valid old response after $fence', () async {
      final received = Completer<void>();
      final reply = Completer<String>();
      list = () {
        received.complete();
        return reply.future;
      };
      final stale = expectLater(catalog.listModels(), _unavailable);
      await received.future;
      _expectBearers(catalogBearers, [initial.accessToken!]);
      switch (fence) {
        case 'sign-out':
          expect(await owner.signOut(), SiwcRevocation.confirmed);
        case 'reauthorization':
          await owner.reauthorize((_, _) async => returning);
        case 'rotation':
          // Still unexpired: only the new revision makes this response stale.
          now = owner.renewalAt!;
          releaseRefresh.complete();
          await completed(provider);
      }
      reply.complete('old-model');
      await stale;
      expect(attempts(_models), 1);
      if (fence != 'rotation') await expectFenced();
      if (fence == 'sign-out') return;

      final reauthorized = fence == 'reauthorization';
      final token = reauthorized ? returning.accessToken! : _rotatedAccess;
      list = () => 'current-model';
      final current = reauthorized ? bindCatalog(owner) : catalog;
      expect(
        (await current.listModels()).models.single.modelId,
        'current-model',
      );
      if (reauthorized) await completed(bindProvider(owner));
      _expectBearers(catalogBearers, [initial.accessToken!, token]);
      _expectBearers(
        inference.requests.map((r) => r.headers.value('authorization')),
        [token],
      );
      expect(attempts(siwcTokenEndpoint), reauthorized ? 0 : 1);
    });
  }
}

// Never stringify a bearer in assertion diagnostics.
void _expectBearers(Iterable<String?> actual, List<String> expected) {
  expect(actual.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    expect(
      actual.elementAt(i) == 'Bearer ${expected[i]}',
      isTrue,
      reason: 'bearer for request $i',
    );
  }
}

final _request = ModelProviderRequest(
  model: _model,
  instructions: 'Say hello.',
  input: [],
  tools: [],
  toolChoice: ModelProviderToolChoice.none,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: {},
  nativeState: null,
  affinity: null,
);
