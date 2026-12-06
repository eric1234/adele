import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_model_catalog.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_consumer_store.dart';
import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

Matcher failure(String code, [Object? message]) => throwsA(
  isA<ModelCatalogFailure>()
      .having((f) => f.code, 'code', code)
      .having((f) => f.details, 'details', isEmpty)
      .having((f) => f.message, 'fixed message', message ?? isNotEmpty),
);

void main() {
  final start = DateTime.utc(2026, 12);
  late DateTime now;
  late SiwcTestTokens tokens;
  late SiwcSession session;
  late SiwcProviderAuthHttp oauth;
  late SiwcAuth auth;
  late SiwcModelCatalog catalog;
  late HttpServer server;
  final destinations = <Uri>[];
  Uri route(Uri uri) {
    destinations.add(uri);
    return uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port);
  }

  setUpAll(() async {
    tokens = SiwcTestTokens();
    session = await tokens.session(now: start);
  });
  setUp(() async {
    now = start;
    oauth = SiwcProviderAuthHttp();
    auth = SiwcAuth(session, http: oauth, now: () => now);
    destinations.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    catalog = SiwcModelCatalog(auth.bind(), http: SiwcHttp.forTesting(route));
  });
  tearDown(() async {
    catalog.close();
    await server.close(force: true);
  });

  test(
    'each call lists only the bound bearer at the fixed models URL',
    () async {
      var calls = 0;
      server.listen((req) async {
        expect(req.method, 'GET');
        expect(req.uri.toString(), '/v1/models');
        expect(
          req.headers.value('authorization') == 'Bearer ${session.accessToken}',
          isTrue,
        );
        expect(req.headers.value('accept'), 'application/json');
        for (final header in [
          'chatgpt-account-id',
          'originator',
          'openai-beta',
          'x-codex-turn-state',
          'cookie',
        ]) {
          expect(req.headers[header], isNull);
        }
        req.response.write(
          jsonEncode({
            'models': [
              if (++calls == 1) {'visibility': 'list', 'slug': 'Exact-1'},
            ],
          }),
        );
        await req.response.close();
      });
      final ModelCatalogService service = catalog;
      expect((await service.listModels()).models.single.modelId, 'Exact-1');
      expect((await service.listModels()).models, isEmpty);
      expect(
        destinations,
        List.filled(2, Uri.parse('https://api.openai.com/v1/models')),
      );
      expect(oauth.refreshes, 0);
    },
  );

  test(
    'lack of grant, expired token and absent session cannot start discovery',
    () async {
      for (final token in [null, 'identity-scope-bearer']) {
        final identity = await tokens.session(
          now: now,
          scope: 'openid email',
          accessToken: token,
          refreshToken: null,
        );
        final owner = SiwcAuth(identity, http: oauth, now: () => now);
        final isolated = SiwcModelCatalog(
          owner.bind(),
          http: SiwcHttp.forTesting(route),
        );
        await expectLater(
          isolated.listModels(),
          failure('authentication', contains('plan use')),
        );
        isolated.close();
      }
      final nonrenewable = await tokens.session(
        now: now,
        scope: 'chatgpt.tokens.use.direct',
        refreshToken: null,
      );
      now = nonrenewable.expiresAt!;
      final owner = SiwcAuth(nonrenewable, http: oauth, now: () => now);
      final expired = SiwcModelCatalog(
        owner.bind(),
        http: SiwcHttp.forTesting(route),
      );
      await expectLater(
        expired.listModels(),
        failure('authentication', contains('valid SIWC session')),
      );
      expect(await owner.signOut(), SiwcRevocation.noRefreshToken);
      final signedOut = SiwcModelCatalog(
        owner.bind(),
        http: SiwcHttp.forTesting(route),
      );
      await expectLater(signedOut.listModels(), failure('authentication'));
      expect(destinations, isEmpty);
      expect(oauth.refreshes, 0);
      expired.close();
      signedOut.close();
    },
  );

  test(
    'temporary or terminal refresh failure never sends a models GET',
    () async {
      now = auth.renewalAt!;
      for (final (reason, code) in [
        (SiwcFailure.temporary, 'unavailable'),
        (SiwcFailure.invalidGrant, 'authentication'),
      ]) {
        final peer = SiwcProviderAuthHttp(() => throw reason);
        final owner = SiwcAuth(session, http: peer, now: () => now);
        final isolated = SiwcModelCatalog(
          owner.bind(),
          http: SiwcHttp.forTesting(route),
        );
        await expectLater(isolated.listModels(), failure(code));
        expect(peer.refreshes, 1);
        isolated.close();
        expect(peer.revocations, 0);
      }
      expect(destinations, isEmpty);
    },
  );

  test(
    'rejected status and allowlisted codes produce fixed, empty-detail failures without retries',
    () async {
      late int status;
      late String body;
      var received = 0;
      server.listen((req) async {
        received++;
        expect(req.uri.path, '/v1/models');
        req.response.statusCode = status;
        if (status == 307) req.response.headers.set('location', '/not-allowed');
        req.response.headers.contentType = ContentType.json;
        req.response.write(body);
        await req.response.close();
      });
      String error(String code) => jsonEncode({
        'error': {'code': code, 'message': session.refreshToken},
      });
      for (final (s, wire, code, message) in [
        (
          401,
          '{',
          'authentication',
          'A valid SIWC session is required for model discovery.',
        ),
        (
          403,
          '{"detail":"private denial"}',
          'authentication',
          'ChatGPT plan use is not authorized for this catalog.',
        ),
        (
          403,
          error('subscription_sharing_usage_limit_exceeded'),
          'rate_limited',
          'SIWC model discovery or plan usage is rate limited.',
        ),
        (
          429,
          'not-json',
          'rate_limited',
          'SIWC model discovery or plan usage is rate limited.',
        ),
        (
          503,
          '{}',
          'unavailable',
          'SIWC authorization or model discovery is temporarily unavailable.',
        ),
        (
          400,
          error('subscription_sharing_route_not_supported'),
          'unsupported_discovery',
          'Model discovery is unsupported on this SIWC route.',
        ),
        (
          404,
          '{}',
          'unsupported_discovery',
          'Model discovery is unsupported on this SIWC route.',
        ),
        (
          400,
          error('unknown'),
          'provider_failure',
          'SIWC could not complete the model catalog request.',
        ),
        (
          307,
          '',
          'provider_failure',
          'SIWC could not complete the model catalog request.',
        ),
      ]) {
        status = s;
        body = wire;
        final before = received;
        await expectLater(catalog.listModels(), failure(code, message));
        expect(received, before + 1);
        expect(oauth.refreshes, 0);
      }
    },
  );

  test(
    'malformed UTF-8, JSON, envelope and oversized bodies are not empty success',
    () async {
      late List<int> payload;
      server.listen((req) async {
        req.response.add(payload);
        await req.response.close();
      });
      for (final bytes in [
        [0xff],
        utf8.encode('{'),
        utf8.encode('{"object":"list","data":[]}'),
        Uint8List(4 * 1024 * 1024 + 1),
      ]) {
        payload = bytes;
        await expectLater(catalog.listModels(), failure('malformed_response'));
      }
    },
  );

  test(
    'interrupted body and absolute deadline are transport failures',
    () async {
      var calls = 0;
      server.listen((req) async {
        if (++calls == 1) {
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: 1024\r\n\r\n{');
          await socket.close();
        } else {
          req.response.write('{');
          await req.response.flush();
        }
      });
      await expectLater(catalog.listModels(), failure('transport'));
      final quick = SiwcModelCatalog(
        auth.bind(),
        http: SiwcHttp.forTesting(
          route,
          timeout: const Duration(milliseconds: 200),
        ),
      );
      await expectLater(quick.listModels(), failure('transport'));
      quick.close();
      expect(calls, 2);
    },
  );

  for (final closeCatalog in [false, true]) {
    test(
      'late connection aborted before bearer on ${closeCatalog ? 'catalog close' : 'sign-out'}',
      () async {
        final connection = _PendingConnection();
        final pending = HttpOverrides.runZoned(
          catalog.listModels,
          createHttpClient: (_) => connection,
        );
        final rejected = expectLater(pending, failure('unavailable'));
        await connection.opening.future;
        if (closeCatalog) {
          catalog.close();
          await rejected; // Not dependent on late connection acquisition.
          expect(oauth.revocations, 0);
        } else {
          await auth.signOut();
        }
        connection.release.complete();
        await connection.request.aborted.future;
        await rejected;
        expect(connection.request.submitted, isFalse);
        expect(connection.request.headers.value('authorization'), isNull);
        expect(connection.forced, isTrue);
      },
    );
  }

  for (final publication in [false, true]) {
    for (final close in [false, true]) {
      test('${close ? 'catalog close' : 'external rotation'} during protected '
          '${publication ? 'publication' : 'submission'} check', () async {
        final store = SiwcConsumerStore(session);
        final owner = await SiwcAuth.open(store, http: oauth, now: () => now);
        addTearDown(owner.retire);
        final service = SiwcModelCatalog(
          owner.bind(),
          http: SiwcHttp.forTesting(route),
        );
        addTearDown(service.close);
        final connection = _PendingConnection();
        final request = connection.request;
        final result = HttpOverrides.runZoned(
          service.listModels,
          createHttpClient: (_) => connection,
        );
        final rejected = expectLater(result, failure('unavailable'));
        await connection.opening.future;
        if (publication) {
          connection.release.complete();
          await request.response.listening.future;
        }
        final validation = store.gateNextRead();
        if (publication) {
          request.response.bytes.add(
            utf8.encode(
              '{"models":[{"slug":"old-model","visibility":"list"}]}',
            ),
          );
          request.response.end();
        } else {
          connection.release.complete();
        }
        await validation.entered.future;
        if (close) {
          service.close();
          await rejected; // Must settle even with a stalled protected read.
        } else {
          await store.replace(
            await tokens.session(
              now: now,
              accessToken: 'rotated-access',
              refreshToken: 'rotated-refresh',
            ),
          );
        }
        validation.release.complete();
        await rejected;
        if (!publication) {
          await request.aborted.future;
          expect(request.headers.value('authorization'), isNull);
        }
        expect(request.submitted, publication);
        expect(destinations, [Uri.parse('https://api.openai.com/v1/models')]);
        expect(oauth.refreshes, 0);
        expect(oauth.revocations, 0);
      });
    }
  }

  test('a bearer that expired during acquisition is never submitted', () async {
    var requests = 0;
    server.listen((req) async {
      requests++;
      await req.response.close();
    });
    final expiring = SiwcModelCatalog(
      auth.bind(),
      http: SiwcHttp.forTesting((uri) {
        now = session.expiresAt!;
        return route(uri);
      }),
    );
    await expectLater(expiring.listModels(), failure('authentication'));
    expiring.close();
    expect(requests, 0);
    expect(oauth.refreshes, 0);
  });

  test(
    'close during response settles and closes the connection without sign-out',
    () async {
      final reading = Completer<void>();
      final disconnected = Completer<void>();
      server.listen((req) async {
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.listen(
          (_) {},
          onDone: () {
            socket.destroy();
            disconnected.complete();
          },
        );
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 1024\r\n\r\n{');
        await socket.flush();
      });
      final http = SiwcHttp.forTesting(
        route,
        onProbeDiagnostic: (s) {
          if (s.contains('status=200')) reading.complete();
        },
      );
      final disposable = SiwcModelCatalog(auth.bind(), http: http);
      final result = expectLater(
        disposable.listModels(),
        failure('unavailable'),
      );
      await reading.future;
      disposable.close();
      await result;
      await disconnected.future;
      await expectLater(disposable.listModels(), failure('unavailable'));
      expect(destinations.length, 1);
      expect(oauth.revocations, 0);
      expect(await auth.bind().acquire(), same(session));
    },
  );
}

final class _PendingConnection implements HttpClient {
  final opening = Completer<void>(), release = Completer<void>();
  final request = SiwcProviderRequest(SiwcProviderResponse());
  bool forced = false;

  @override
  Duration? connectionTimeout;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    opening.complete();
    await release.future;
    return request;
  }

  @override
  void close({bool force = false}) => forced = force;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
