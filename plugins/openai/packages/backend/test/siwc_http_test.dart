import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:test/test.dart';

void main() {
  late HttpServer server;
  late SiwcHttp http;
  final diagnostics = <String>[];
  const private = 'private-fixture-marker';
  void checkDiagnostics(List<String> expected) {
    expect(diagnostics.any((line) => line.contains(private)), isFalse);
    expect(diagnostics, expected);
    diagnostics.clear();
  }

  Uri loopback(Uri uri) =>
      uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port);
  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    diagnostics.clear();
    http = SiwcHttp.forTesting(loopback, onProbeDiagnostic: diagnostics.add);
  });
  tearDown(() async {
    http.close();
    await server.close(force: true);
  });
  final models = Uri.parse('$siwcResource/models');
  final responses = Uri.parse('$siwcResource/responses');

  test(
    'discovery receipt precedes JSON decoding and never reflects fields',
    () async {
      final receipt = Completer<void>();
      final client = SiwcHttp.forTesting(
        loopback,
        onProbeDiagnostic: (line) {
          diagnostics.add(line);
          receipt.complete();
        },
      );
      addTearDown(client.close);
      server.listen((request) async {
        final res = request.response;
        res.headers.set('content-type', 'Application/JSON; note="$private"');
        res.headers.set('x-$private', private);
        res.reasonPhrase = private;
        res.write('{');
        await res.flush();
        await receipt.future;
        res.write('"$private":"$private"}');
        await res.close();
      });
      final result = await client.getJson(models, bearer: private);
      expect(result.containsKey(private), isTrue);
      checkDiagnostics([
        'Probe: stage=discovery.http condition=received status=200 content_type=application/json',
      ]);
    },
  );

  test(
    'discovery diagnoses UTF-8, syntax, non-object and size separately',
    () async {
      late List<int> bytes;
      server.listen((request) async {
        request.response.headers.set('content-type', 'application/x-$private');
        request.response.add(bytes);
        await request.response.close();
      });
      for (final (payload, condition) in [
        ([...utf8.encode(private), 0xff], 'invalid_utf8'),
        (utf8.encode('{"$private":'), 'invalid_json_syntax'),
        (utf8.encode('["$private"]'), 'non_object'),
        (Uint8List(4 * 1024 * 1024 + 1), 'size_limit'),
      ]) {
        bytes = payload;
        await expectLater(
          http.getJson(models, bearer: private),
          throwsA(SiwcFailure.malformedResponse),
        );
        checkDiagnostics([
          'Probe: stage=discovery.http condition=received status=200 content_type=other',
          'Probe: stage=discovery.json condition=$condition',
        ]);
      }
    },
  );

  test(
    'transport exceptions before receipt retain only the request stage',
    () async {
      final client = SiwcHttp.forTesting(
        (_) => throw const SocketException(private),
        onProbeDiagnostic: diagnostics.add,
      );
      addTearDown(client.close);
      await expectLater(
        client.getJson(models, bearer: private),
        throwsA(SiwcFailure.temporary),
      );
      checkDiagnostics(['Probe: stage=discovery.http condition=transport']);
      await expectLater(
        client.postStream(
          responses,
          bearer: private,
          body: {private: private},
          consume: (s) => s.drain<void>(),
        ),
        throwsA(SiwcFailure.temporary),
      );
      checkDiagnostics(['Probe: stage=inference.http condition=transport']);
      await expectLater(
        client.postForm(siwcTokenEndpoint, {'code': private}),
        throwsA(SiwcFailure.temporary),
      );
      checkDiagnostics([]);
    },
  );

  test('truncated discovery transfer is not a JSON syntax failure', () async {
    server.listen((request) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.write(
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
        'Content-Length: 1024\r\n\r\n{"$private":',
      );
      await socket.close();
    });
    await expectLater(
      http.getJson(models, bearer: private),
      throwsA(SiwcFailure.temporary),
    );
    checkDiagnostics([
      'Probe: stage=discovery.http condition=received status=200 content_type=application/json',
      'Probe: stage=discovery.http condition=transport',
    ]);
  });

  test(
    'pre-stream JSON rejects disclose only fixed envelope and service classes',
    () async {
      late Map<String, Object?> envelope;
      server.listen((request) async {
        request.response
          ..statusCode = 403
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(envelope));
        await request.response.close();
      });
      final known = {
        'code': 'subscription_sharing_usage_limit_exceeded',
        'message': private,
      };
      for (final (body, fields, failure) in [
        (
          {'error': known},
          'error=true detail=false service=rateLimited',
          SiwcFailure.rateLimited,
        ),
        (
          {'detail': known},
          'error=false detail=true service=rateLimited',
          SiwcFailure.permission,
        ),
        (
          {
            'error': {'code': private},
            'detail': private,
            private: private,
          },
          'error=true detail=true service=unrecognized',
          SiwcFailure.permission,
        ),
      ]) {
        envelope = body;
        await expectLater(
          http.postStream<void>(
            responses,
            bearer: private,
            body: {private: private},
            consume: (_) => fail('unexpected stream'),
          ),
          throwsA(failure),
        );
        checkDiagnostics([
          'Probe: stage=inference.http condition=received status=403 content_type=application/json',
          'Probe: stage=inference.http condition=error_before_stream',
          'Probe: stage=inference.json condition=error_envelope $fields',
        ]);
      }
    },
  );

  test(
    'stream content-type is allowlisted and consumer errors are not HTTP diagnostics',
    () async {
      String? type;
      server.listen((request) async {
        request.response.headers.removeAll(HttpHeaders.contentTypeHeader);
        if (type != null) request.response.headers.set('content-type', type);
        request.response.add(utf8.encode(private));
        await request.response.close();
      });
      for (final (wire, expected) in [
        (null, 'missing'),
        ('', 'other'),
        ('application/json', 'application/json'),
        ('text/html; note=$private', 'text/html'),
        ('text/plain', 'text/plain'),
        ('text/event-stream-$private', 'other'),
        ('text/event-stream; note=$private', 'text/event-stream'),
      ]) {
        type = wire;
        final shouldConsume = wire == null || expected == 'text/event-stream';
        var consumed = false;
        await expectLater(
          http.postStream<void>(
            responses,
            bearer: private,
            body: {private: private},
            consume: (s) async {
              consumed = true;
              await s.drain<void>();
              throw StateError(private);
            },
          ),
          throwsA(
            shouldConsume
                ? SiwcFailure.temporary
                : SiwcFailure.malformedResponse,
          ),
        );
        expect(consumed, shouldConsume);
        checkDiagnostics([
          'Probe: stage=inference.http condition=received status=200 content_type=$expected',
          if (wire == null)
            'Probe: stage=inference.http condition=validating_untyped_stream',
          if (!consumed)
            'Probe: stage=inference.http condition=unexpected_content_type',
        ]);
      }
    },
  );

  test('a throwing diagnostic sink does not change discovery', () async {
    final client = SiwcHttp.forTesting(
      loopback,
      onProbeDiagnostic: (_) => throw StateError(private),
    );
    addTearDown(client.close);
    server.listen((req) async {
      req.response.write('{}');
      await req.response.close();
    });
    expect(await client.getJson(models, bearer: private), isEmpty);
  });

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

  test(
    'shared Responses URL alone cannot authorize a session header',
    () async {
      final client = SiwcHttp.forTesting(
        (uri) => fail('Unexpected connection'),
      );
      addTearDown(client.close);
      for (final apiKey in [true, false]) {
        await expectLater(
          client.postBoundProbe<void>(
            apiKey: apiKey,
            probeId: SiwcProbeSessionId.fresh(),
            authorize: () => fail('Unexpected credential access'),
            validate: apiKey ? () async {} : null,
            body: const {},
            onStatus: (_) {},
            onComparisonRejected: () {},
            consume: (stream) => stream.drain<void>(),
          ),
          throwsA(SiwcFailure.unsupported),
        );
      }
    },
  );

  test('credential-bearing redirects never deliver a second request', () async {
    var redirects = 0, followed = 0;
    server.listen((req) async {
      expect(req.headers['session_id'] == null, isTrue);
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
      http.refresh(private, 'issued-fixture'),
      throwsA(SiwcFailure.rotationUncertain),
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
    expect(redirects, 4);
    expect(followed, 0);
  });

  test(
    'refresh sends exactly the public-client form to the fixed endpoint',
    () async {
      var requests = 0;
      const token = 'saved+refresh/%=&';
      final client = SiwcHttp.forTesting((uri) {
        expect(
          uri == Uri.parse('https://auth.openai.com/api/accounts/oauth/token'),
          isTrue,
        );
        return loopback(uri);
      }, onProbeDiagnostic: diagnostics.add);
      addTearDown(client.close);
      server.listen((req) async {
        requests++;
        expect(req.method, 'POST');
        expect(
          req.uri.path == '/api/accounts/oauth/token' && !req.uri.hasQuery,
          isTrue,
        );
        expect(req.headers.value('Authorization') == null, isTrue);
        expect(
          req.headers.contentType?.mimeType,
          'application/x-www-form-urlencoded',
        );
        final body = await utf8.decoder.bind(req).join();
        final form = Uri.splitQueryString(body);
        expect(body.split('&').length, 4);
        expect(form['refresh_token'] == token, isTrue);
        expect(form['grant_type'] == 'refresh_token', isTrue);
        expect(form['client_id'] == 'issued-client', isTrue);
        expect(form['resource'] == 'https://api.openai.com/v1', isTrue);
        req.response.write('{"refresh_token":"replacement"}');
        await req.response.close();
      });
      for (final invalid in ['', 'dynamic_agent_client', 'bad client']) {
        await expectLater(
          client.refresh(token, invalid),
          throwsA(SiwcFailure.invalidClient),
        );
      }
      await expectLater(
        client.refresh('', 'issued-client'),
        throwsA(SiwcFailure.invalidRefreshToken),
      );
      final result = await client.refresh(token, 'issued-client');
      expect(result['refresh_token'] == 'replacement', isTrue);
      expect(requests, 1);
      checkDiagnostics([]);
    },
  );

  test(
    'only a confirmed refresh rejection classifies a machine code',
    () async {
      var requests = 0;
      late String body;
      late int status;
      server.listen((req) async {
        requests++;
        req.response
          ..statusCode = status
          ..headers.contentType = ContentType.json
          ..write(body);
        await req.response.close();
      });
      for (final (s, error, expected) in <(int, Object, SiwcFailure)>[
        (400, 'invalid_grant', SiwcFailure.invalidGrant),
        (400, 'invalid_refresh_token', SiwcFailure.invalidRefreshToken),
        (401, 'token_expired', SiwcFailure.tokenExpired),
        (
          401,
          {'code': 'refresh_token_expired'},
          SiwcFailure.refreshTokenExpired,
        ),
        (
          401,
          {'code': 'refresh_token_invalidated'},
          SiwcFailure.refreshTokenInvalidated,
        ),
        (401, {'code': 'refresh_token_reused'}, SiwcFailure.refreshTokenReused),
        (401, 'invalid_client', SiwcFailure.invalidClient),
        (400, 'refresh_too_early', SiwcFailure.refreshTooEarly),
        (429, 'invalid_grant', SiwcFailure.rateLimited),
        (400, 'temporarily_unavailable', SiwcFailure.temporary),
        (503, 'temporarily_unavailable', SiwcFailure.rotationUncertain),
        (500, {'code': 'server_error'}, SiwcFailure.rotationUncertain),
        (500, 'invalid_grant', SiwcFailure.rotationUncertain),
        (408, 'invalid_grant', SiwcFailure.rotationUncertain),
        (400, {'message': 'invalid_grant'}, SiwcFailure.rotationUncertain),
        (401, 'Invalid_Grant', SiwcFailure.rotationUncertain),
        (200, 'invalid_grant', SiwcFailure.malformedResponse),
      ]) {
        status = s;
        body = jsonEncode({
          'error': error,
          'error_description': 'invalid_grant',
          'detail': private,
        });
        final before = requests;
        await expectLater(http.refresh(private, 'issued'), throwsA(expected));
        expect(requests, before + 1);
      }
      // No expansion of the browser's narrow code-exchange recovery behavior.
      status = 400;
      body = '{"error":"refresh_token_expired"}';
      await expectLater(
        http.postForm(siwcTokenEndpoint, {'code': private}),
        throwsA(SiwcFailure.unsupported),
      );
      body = '{"error":"invalid_client"}';
      await expectLater(
        http.postForm(siwcTokenEndpoint, {'code': private}),
        throwsA(SiwcFailure.invalidClient),
      );
      body = '{"error":"invalid_grant","id_token":"conflicting"}';
      await expectLater(
        http.postForm(siwcTokenEndpoint, {'code': private}),
        throwsA(SiwcFailure.malformedResponse),
      );
      checkDiagnostics([]);
    },
  );

  test(
    'malformed, oversized, or inconclusive replies never replay refresh',
    () async {
      var requests = 0;
      late List<int> bytes;
      late int status;
      server.listen((req) async {
        requests++;
        req.response
          ..statusCode = status
          ..add(bytes);
        await req.response.close();
      });
      for (final (s, payload, reason) in [
        (503, <int>[], SiwcFailure.rotationUncertain),
        (502, utf8.encode('Bad Gateway'), SiwcFailure.rotationUncertain),
        (429, <int>[], SiwcFailure.rateLimited),
        (
          429,
          utf8.encode('{"id_token":"conflicting"}'),
          SiwcFailure.malformedResponse,
        ),
        (
          400,
          utf8.encode('{"error":"server_error","error":"invalid_grant"}'),
          SiwcFailure.malformedResponse,
        ),
        (201, utf8.encode('{}'), SiwcFailure.rotationUncertain),
        (
          400,
          utf8.encode(
            '{"error":"invalid_grant","refresh_token":"replacement"}',
          ),
          SiwcFailure.malformedResponse,
        ),
        (
          400,
          utf8.encode(
            '{"error":"invalid_grant","description":"${'x' * (16 * 1024)}"}',
          ),
          SiwcFailure.malformedResponse,
        ),
        (
          200,
          utf8.encode('{"value":"${'x' * (128 * 1024)}"}'),
          SiwcFailure.malformedResponse,
        ),
        (200, [0xff], SiwcFailure.malformedResponse),
        (200, utf8.encode('[]'), SiwcFailure.malformedResponse),
      ]) {
        status = s;
        bytes = payload;
        final before = requests;
        await expectLater(http.refresh(private, 'issued'), throwsA(reason));
        expect(requests, before + 1);
      }
      checkDiagnostics([]);
    },
  );

  test(
    'lost response and deadline are not confirmed temporary rejections',
    () async {
      var requests = 0;
      server.listen((req) async {
        requests++;
        await req.drain<void>();
        if (requests == 1) {
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write('HTTP/1.1 200 OK\r\nContent-Length: 512\r\n\r\n{');
          await socket.close();
        }
        // Second response is withheld after receipt of the token.
      });
      await expectLater(
        http.refresh(private, 'issued'),
        throwsA(SiwcFailure.network),
      );
      final quick = SiwcHttp.forTesting(
        loopback,
        timeout: const Duration(milliseconds: 200),
      );
      addTearDown(quick.close);
      await expectLater(
        quick.refresh(private, 'issued'),
        throwsA(SiwcFailure.deadline),
      );
      expect(requests, 2);
      checkDiagnostics([]);
    },
  );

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
      checkDiagnostics([]);
    },
  );

  test(
    'revocation sends only the issued client and refresh token and requires empty 200',
    () async {
      var revocations = 0;
      server.listen((req) async {
        expect(req.headers['session_id'] == null, isTrue);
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
      checkDiagnostics([]);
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
    checkDiagnostics([]);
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
