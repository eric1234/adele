import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late SiwcHttp http;
  Uri loopback(Uri uri) =>
      uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port);
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http = SiwcHttp.forTesting(loopback);
  });
  tearDown(() async {
    http.close();
    await server.close(force: true);
  });
  final models = Uri.parse('$siwcResource/models');
  final responses = Uri.parse('$siwcResource/responses');

  test('before-stream plan failures use only known service codes', () async {
    server.listen((request) async {
      request.response
        ..statusCode = 403
        ..headers.contentType = ContentType.json
        ..write(
          '{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"private"}}',
        );
      await request.response.close();
    });
    await expectLater(
      http.getJson(models, bearer: 'fixture'),
      throwsA(SiwcFailure.rateLimited),
    );
  });

  test('credential-bearing redirects never deliver a second request', () async {
    var redirects = 0, followed = 0;
    server.listen((req) async {
      if (req.uri.path == '/other') {
        followed++;
        req.response.statusCode = 401;
      } else {
        redirects++;
        req.response.statusCode = 307;
        req.response.headers.set('Location', '/other');
      }
      await req.response.close();
    });
    await expectLater(
      http.getJson(models, bearer: 'fixture'),
      throwsA(SiwcFailure.unsupported),
    );
    await expectLater(
      http.postForm(siwcTokenEndpoint, {'code': 'fixture'}),
      throwsA(SiwcFailure.unsupported),
    );
    await expectLater(
      http.postStream(
        responses,
        bearer: 'fixture',
        body: {},
        consume: (s) => s.drain<void>(),
      ),
      throwsA(SiwcFailure.unsupported),
    );
    expect(redirects, 3);
    expect(followed, 0);
  });

  test(
    'trust discovery issuer and HTTPS origin, not arbitrary metadata destinations',
    () async {
      var issuer = 'https://elsewhere.invalid';
      var endpoint = '$siwcIssuer/revoke';
      var discovery = 0;
      server.listen((req) async {
        discovery++;
        req.response.write(
          jsonEncode({'issuer': issuer, 'revocation_endpoint': endpoint}),
        );
        await req.response.close();
      });
      Future<void> rejected() => expectLater(
        http.revoke('fixture', 'client'),
        throwsA(SiwcFailure.malformedResponse),
      );
      await rejected();
      issuer = siwcIssuer;
      for (final bad in [
        'http://auth.openai.com/revoke',
        'https://other.invalid/revoke',
        '$siwcIssuer:444/revoke',
        '$siwcIssuer/revoke#frag',
        'https://user@auth.openai.com/revoke',
      ]) {
        endpoint = bad;
        await rejected();
      }
      expect(discovery, 6);
    },
  );

  test(
    'revocation sends only the issued client and refresh token and requires empty 200',
    () async {
      var revocations = 0;
      server.listen((req) async {
        if (req.uri.path == '/.well-known/openid-configuration') {
          expect(req.headers.value('Authorization'), isNull);
          req.response.write(
            jsonEncode({
              'issuer': siwcIssuer,
              'revocation_endpoint': '$siwcIssuer/discovered-revoke',
            }),
          );
        } else {
          expect(req.uri.path, '/discovered-revoke');
          expect(req.method, 'POST');
          expect(
            req.headers.contentType?.mimeType,
            'application/x-www-form-urlencoded',
          );
          final form = Uri.splitQueryString(
            await utf8.decoder.bind(req).join(),
          );
          expect(
            form.keys,
            unorderedEquals(['token', 'token_type_hint', 'client_id']),
          );
          expect(form['token'] == 'test+value/&', isTrue);
          expect(form['client_id'] == 'issued-example', isTrue);
          expect(form['token_type_hint'], 'refresh_token');
          if (++revocations == 2) req.response.write('not a confirmation');
        }
        await req.response.close();
      });
      await http.revoke('test+value/&', 'issued-example');
      await expectLater(
        http.revoke('test+value/&', 'issued-example'),
        throwsA(SiwcFailure.malformedResponse),
      );
      expect(revocations, 2);
    },
  );

  test('bounded response decoding and fixed failure categories', () async {
    var status = 200;
    List<int> bytes = utf8.encode('x' * (128 * 1024 + 1));
    server.listen((req) async {
      req.response
        ..statusCode = status
        ..add(bytes);
      await req.response.close();
    });
    Future<void> rejected(SiwcFailure failure) => expectLater(
      http.postForm(siwcTokenEndpoint, {'code': 'not-logged'}),
      throwsA(failure),
    );
    await rejected(SiwcFailure.malformedResponse);
    bytes = [0xff];
    await rejected(SiwcFailure.malformedResponse);
    bytes = utf8.encode('[]');
    await rejected(SiwcFailure.malformedResponse);
    status = 400;
    bytes = utf8.encode(
      '{"error":"invalid_grant","error_description":"not-logged"}',
    );
    await rejected(SiwcFailure.invalidGrant);
    for (final (s, failure) in [
      (401, SiwcFailure.credentialRejected),
      (403, SiwcFailure.permission),
      (429, SiwcFailure.rateLimited),
      (503, SiwcFailure.temporary),
    ]) {
      status = s;
      await rejected(failure);
    }
  });

  test(
    'operation deadline and close bound outstanding network waits',
    () async {
      final entered = Completer<void>();
      server.listen((_) {
        if (!entered.isCompleted) entered.complete();
      });
      final pending = http.getJson(models, bearer: 'fixture');
      await entered.future;
      http.close();
      await expectLater(pending, throwsA(SiwcFailure.cancelled));
      final quick = SiwcHttp.forTesting(
        loopback,
        timeout: const Duration(milliseconds: 100),
      );
      addTearDown(quick.close);
      await expectLater(
        quick.getJson(models, bearer: 'fixture'),
        throwsA(SiwcFailure.deadline),
      );
    },
  );
}
