import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart'
    show OpenAiBrowserLauncher;
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_authorization.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';
import 'package:test/test.dart';

import '../bin/openai_siwc_development.dart'
    show closeSiwcDevelopmentSession, siwcHostOnlyState;
import 'support/siwc_tokens.dart';

void main() {
  test(
    'SIWC inference HTTP 200 without Content-Type still requires a completed SSE response with text',
    () async {
      final now = DateTime.utc(2026);
      final session = await SiwcTestTokens().session(now: now);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final lines = <String>[];
      final http = SiwcHttp.forTesting(
        (uri) =>
            uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port),
        onProbeDiagnostic: lines.add,
      );
      addTearDown(http.close);
      var wire = '';
      server.listen((request) async {
        final res = request.response;
        if (request.uri.path == '/v1/models') {
          res.headers.contentType = ContentType.json;
          res.write('{"models":[{"visibility":"list","slug":"test-model"}]}');
        } else {
          expect(request.uri.path, '/v1/responses');
          // Reproduce only the observed HTTP envelope. All bodies are synthetic.
          res.headers.removeAll(HttpHeaders.contentTypeHeader);
          res.add(utf8.encode(wire));
        }
        await res.close();
      });
      Future<SiwcProbeResult> probe() =>
          runSiwcProbe(http, session, now: () => now);
      for (final (payload, failure) in [
        ('{"error":{}}', SiwcFailure.malformedResponse),
        (
          'data: {"type":"response.output_text.delta","delta":"partial"}\n\n',
          SiwcFailure.malformedResponse,
        ),
        (
          'data: {"type":"response.completed","response":{"output":[]}}\n\n',
          SiwcFailure.incomplete,
        ),
      ]) {
        wire = payload;
        await expectLater(probe(), throwsA(failure));
      }
      wire =
          'data: {"type":"response.completed","response":{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"OK"}]}]}}\n\n';
      lines.clear();
      expect(await probe(), (
        requestedModel: 'test-model',
        effectiveModel: null,
      ));
      expect(
        lines,
        contains(
          'Probe: stage=inference.http condition=received status=200 content_type=missing',
        ),
      );
    },
  );

  test(
    'offline round trip leaves no registration or token material on disk',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adele-siwc-proof-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final hostId = loadSiwcHostId(directory);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final now = DateTime.utc(2026);
      final tokens = SiwcTestTokens();
      final browser = _LoopbackBrowser();
      final paths = <String>[];
      server.listen((request) async {
        final path = request.uri.path;
        paths.add(path);
        final res = request.response;
        try {
          switch (path) {
            case '/api/accounts/oauth/token':
              final form = Uri.splitQueryString(
                await utf8.decoder.bind(request).join(),
              );
              res.write(
                jsonEncode(
                  tokens.response(
                    now: now,
                    clientId: form['client_id']!,
                    nonce: browser.nonce,
                  ),
                ),
              );
            case '/.well-known/openid-configuration':
              res.write(
                jsonEncode({
                  'issuer': siwcIssuer,
                  'jwks_uri': '$siwcIssuer/keys',
                  'revocation_endpoint': '$siwcIssuer/revoke',
                }),
              );
            case '/keys':
              res.write(jsonEncode(tokens.jwks));
            case '/v1/models':
              res.write(
                '{"models":[{"visibility":"list","slug":"test-model"}]}',
              );
            case '/v1/responses':
              res.headers.contentType = ContentType('text', 'event-stream');
              res.write(
                'data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"OK"}]}]}}\n\n',
              );
            case '/revoke':
              await request.drain<void>();
            default:
              res.statusCode = 404;
          }
        } finally {
          await res.close();
        }
      });
      final diagnostics = <String>[];
      SiwcHttp localHttp() => SiwcHttp.forTesting(
        (uri) =>
            uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port),
        onProbeDiagnostic: diagnostics.add,
      );
      final attempt = startSiwcAuthorization(
        browser: browser,
        hostId: hostId,
        createHttp: localHttp,
        now: () => now,
      );
      addTearDown(attempt.cancel);
      final verified = await attempt.result;
      expect(verified.planAuthorized, isTrue);
      expect(diagnostics.isEmpty, isTrue);
      final http = localHttp();
      addTearDown(http.close);
      expect(
        await runSiwcProbe(
          http,
          verified,
          now: () => now,
          onDiagnostic: diagnostics.add,
        ),
        (requestedModel: 'test-model', effectiveModel: null),
      );
      final linesBeforeCleanup = diagnostics.length;
      expect(
        diagnostics.any(
          (s) =>
              s.contains('stage=selection condition=selected model=test-model'),
        ),
        isTrue,
      );
      expect(
        diagnostics.any(
          (s) => s.contains('stage=inference.http') && s.contains('status=200'),
        ),
        isTrue,
      );
      final owner = SiwcAuth(verified, http: http);
      expect(
        await closeSiwcDevelopmentSession(owner),
        SiwcRevocation.confirmed,
      );
      expect(diagnostics.length, linesBeforeCleanup);
      for (final secret in [
        verified.accessToken!,
        verified.refreshToken!,
        verified.idToken,
        verified.registration.subject,
        hostId,
        browser.nonce,
      ]) {
        expect(diagnostics.any((line) => line.contains(secret)), isFalse);
      }
      expect(paths, [
        '/api/accounts/oauth/token',
        '/.well-known/openid-configuration',
        '/keys',
        '/v1/models',
        '/v1/responses',
        '/.well-known/openid-configuration',
        '/revoke',
      ]);
      expect(
        directory
            .listSync(recursive: true)
            .map((entry) => entry.uri.pathSegments.last),
        unorderedEquals(['host-id', 'host-id.lock']),
      );
      expect(File('${directory.path}/host-id.lock').lengthSync(), 0);
      expect(
        File('${directory.path}/host-id').readAsStringSync() == hostId,
        isTrue,
      );
      expect(await siwcHostOnlyState(directory, hostId), isTrue);
    },
  );

  test(
    'host-only check rejects unexpected state without changing it',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adele-siwc-state-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final host = loadSiwcHostId(directory);
      final extra = File('${directory.path}/unexpected');
      await extra.writeAsString('sentinel');
      expect(await siwcHostOnlyState(directory, host), isFalse);
      expect(await extra.exists(), isTrue);
      await extra.delete();
      await File('${directory.path}/host-id.lock').writeAsString('sentinel');
      expect(await siwcHostOnlyState(directory, host), isFalse);
      await File('${directory.path}/host-id.lock').writeAsString('');
      await File('${directory.path}/host-id').writeAsString('${host}x');
      expect(await siwcHostOnlyState(directory, host), isFalse);
    },
  );

  // This subprocess cold-compiles the real provider before reaching the
  // terminal guard; allow time for competing compiler tests on small hosts.
  test(
    'unattended development command stops before touching state',
    () async {
      final dir = await Directory.systemTemp.createTemp('adele-siwc-cli-');
      addTearDown(() => dir.delete(recursive: true));
      final result = await Process.run(
        Platform.resolvedExecutable,
        ['bin/openai_siwc_development.dart', 'live', '--catalog'],
        environment: {
          'CI': 'true',
          'XDG_STATE_HOME': dir.path,
          'LOCALAPPDATA': dir.path,
        },
      );
      expect(result.exitCode, 1);
      expect(result.stderr, contains('interactive local terminal'));
      expect(await dir.list().isEmpty, isTrue);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'explicit cleanup of an interrupted proof never claims remote certainty',
    () async {
      final session = await SiwcTestTokens().session(now: DateTime.utc(2026));
      final http = _Cleanup([]);
      final owner = SiwcAuth(session, http: http);
      await expectLater(
        owner.reauthorize((_, _) async => throw SiwcFailure.network),
        throwsA(SiwcFailure.network),
      );
      expect(
        await closeSiwcDevelopmentSession(owner),
        SiwcRevocation.unconfirmed,
      );
      expect(http.calls, 1);
      await expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
    },
  );

  test(
    'renewable session cleanup retries transient failures once only',
    () async {
      final signer = SiwcTestTokens();
      final session = await signer.session(now: DateTime.utc(2026));
      final noRefresh = await signer.session(
        now: DateTime.utc(2026),
        scope: 'openid',
        refreshToken: null,
      );
      for (final (failures, result, calls) in [
        (<SiwcFailure>[], SiwcRevocation.confirmed, 1),
        ([SiwcFailure.temporary], SiwcRevocation.confirmed, 2),
        (
          [SiwcFailure.deadline, SiwcFailure.temporary],
          SiwcRevocation.unconfirmed,
          2,
        ),
        ([SiwcFailure.credentialRejected], SiwcRevocation.unconfirmed, 1),
      ]) {
        final http = _Cleanup(failures);
        expect(
          await SiwcAuth(noRefresh, http: http).signOut(),
          SiwcRevocation.noRefreshToken,
        );
        expect(http.calls, 0);
        expect(
          await SiwcAuth(
            session,
            http: http,
            revocationBackoff: Duration.zero,
          ).signOut(),
          result,
        );
        expect(http.calls, calls);
      }
    },
  );
}

final class _LoopbackBrowser implements OpenAiBrowserLauncher {
  late String nonce;
  @override
  Future<void> open(Uri authorization) async {
    final query = authorization.queryParameters;
    nonce = query['nonce']!;
    final uri = Uri.parse(query['redirect_uri']!).replace(
      queryParameters: {
        'state': query['state'],
        'code': 'example-code',
        'client_id': 'oaiapp_fixture',
      },
    );
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.getUrl(uri);
      await (await request.close()).drain<void>();
    } finally {
      client.close(force: true);
    }
  }
}

class _Cleanup extends SiwcHttp {
  _Cleanup(this.failures);
  final List<SiwcFailure> failures;
  var calls = 0;
  @override
  Future<void> revoke(String refreshToken, String clientId) async {
    final n = calls++;
    if (n < failures.length) throw failures[n];
  }
}
