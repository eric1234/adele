import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_authorization.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_store_peer.dart';
import 'support/siwc_tokens.dart';

const _host = 'urn:uuid:f8c46758-4774-4e39-a4e2-9085b95dd724';
const _issued = 'oaiapp_test-client';
final _now = DateTime.utc(2026, 11, 15);
final _randomValue = RegExp(r'^[A-Za-z0-9_-]{43}$');

void main() {
  late SiwcTestTokens tokens;
  late SiwcSession selected;
  setUpAll(() async {
    tokens = SiwcTestTokens();
    selected = await tokens.session(
      now: _now,
      clientId: _issued,
      hostId: _host,
    );
  });

  test(
    'new registration binds first, verifies PKCE and publishes only the token grant',
    () async {
      final browser = _Browser();
      late Uri authorization;
      final http = _Http(
        tokens,
        (form) => tokens.response(
          now: _now,
          clientId: form['client_id']!,
          nonce: authorization.queryParameters['nonce']!,
          scope: 'openid profile email',
          refreshToken: null,
        ),
      );
      final attempt = _start(browser, http);
      authorization = await browser.first.future;
      expect(attempt.mayHaveRemoteEffect, isTrue);
      expect(
        authorization.scheme == 'https' &&
            authorization.authority == 'auth.openai.com',
        isTrue,
      );
      expect(authorization.path == '/api/accounts/authorize', isTrue);
      final query = authorization.queryParameters;
      final redirect = _redirect(authorization);
      _expectFields(
        query,
        {
          'client_id': 'dynamic_agent_client',
          'agent_name_hint': 'ADELE',
          'ext_agent_host_id': _host,
          'response_type': 'code',
          'redirect_uri': redirect.toString(),
          'scope':
              'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct',
          'resource': 'https://api.openai.com/v1',
          'code_challenge_method': 'S256',
        },
        variable: {'nonce', 'state', 'code_challenge'},
      );
      for (final key in ['state', 'nonce', 'code_challenge']) {
        expect(_randomValue.hasMatch(query[key]!), isTrue, reason: key);
      }
      expect(query['nonce'] != query['state'], isTrue);

      final reply = await _send(authorization, {
        'code': 'one-time-code',
        'client_id': _issued,
        'iss': siwcIssuer,
        'scope': 'chatgpt.tokens.use.direct',
      });
      expect(reply, HttpStatus.ok);
      final session = await _verified(attempt);
      expect(attempt.mayHaveRemoteEffect, isTrue);
      expect(session.registration.clientId == _issued, isTrue);
      expect(session.registration.hostId == _host, isTrue);
      expect(session.planAuthorized, isFalse);
      final (endpoint, form) = http.posts.single;
      expect(
        endpoint ==
            Uri.parse('https://auth.openai.com/api/accounts/oauth/token'),
        isTrue,
      );
      final verifier = form['code_verifier']!;
      expect(_randomValue.hasMatch(verifier), isTrue);
      expect(
        query['code_challenge'] ==
            base64Url
                .encode(sha256.convert(ascii.encode(verifier)).bytes)
                .replaceAll('=', ''),
        isTrue,
      );
      expect(authorization.toString().contains(verifier), isFalse);
      _expectFields(
        form,
        {
          'client_id': _issued,
          'grant_type': 'authorization_code',
          'code': 'one-time-code',
          'resource': query['resource']!,
          'redirect_uri': query['redirect_uri']!,
        },
        variable: {'code_verifier'},
      );
      expect(http.closed, isTrue);
      await _expectClosed(redirect);
    },
  );

  test(
    'stray callback cannot consume grant, and only one matching result is claimed',
    () async {
      final launch = Completer<void>();
      final browser = _Browser(launch.future);
      final http = _Http(tokens, (_) => throw SiwcFailure.permission);
      final attempt = _start(browser, http);
      final uri = await browser.first.future;
      const form = {'client_id': _issued, 'code': 'test-private-code'};
      final state = uri.queryParameters['state']!;
      for (final reply in [
        await _send(uri, form, path: '/favicon.ico'),
        await _send(uri, form, method: 'POST'),
        await _send(uri, form, host: 'example.invalid'),
        await _send(uri, {...form, 'state': 'unrelated'}),
        await _send(uri, {'error': 'access_denied', 'state': 'unrelated'}),
        await _send(uri, {
          ...form,
          'state': [state, state],
        }),
      ]) {
        expect(reply, inInclusiveRange(400, 405));
      }
      expect(await _send(uri, form), HttpStatus.ok);
      expect(await _send(uri, form), HttpStatus.gone);
      expect(http.posts.length, 0);
      launch.complete();
      await _expectFailure(attempt, SiwcFailure.permission);
      expect(http.posts.length, 1);
      expect(http.closed, isTrue);
    },
  );

  test(
    'unreadable method, URI or headers cannot consume or crash listener',
    () async {
      final browser = _Browser(), http = _Http(tokens);
      final attempt = _start(
        browser,
        http,
        bind: () async => _TrackedServer(
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
          faults: const [#method, #uri, #headers],
        ),
      );
      final uri = await browser.first.future;
      for (var i = 0; i < 3; i++) {
        expect(
          await _send(uri, {'error': 'access_denied'}),
          HttpStatus.badRequest,
        );
      }
      await _send(uri, {'error': 'access_denied'});
      await _expectFailure(attempt, SiwcFailure.denied);
      expect(http.posts.length, 0);
    },
  );

  for (final (label, fields, failure)
      in <(String, Map<String, dynamic>, SiwcFailure)>[
        (
          'denial',
          {'error': 'access_denied', 'error_description': 'private-details'},
          SiwcFailure.denied,
        ),
        (
          'ambiguous denial and code',
          {'error': 'access_denied', 'code': 'code'},
          SiwcFailure.invalidCallback,
        ),
        (
          'unrecognized error',
          {'error': 'private-error'},
          SiwcFailure.providerFailure,
        ),
        (
          'provider temporary failure',
          {'error': 'temporarily_unavailable'},
          SiwcFailure.temporary,
        ),
        (
          'provider server error',
          {'error': 'server_error'},
          SiwcFailure.temporary,
        ),
        (
          'malformed error',
          {'error': 'not\na-code'},
          SiwcFailure.invalidCallback,
        ),
        (
          'issuer mismatch',
          {
            'iss': 'https://other.invalid',
            'code': 'code',
            'client_id': _issued,
          },
          SiwcFailure.invalidCallback,
        ),
        (
          'issuer mismatch on denial',
          {'iss': 'https://other.invalid', 'error': 'access_denied'},
          SiwcFailure.invalidCallback,
        ),
        ('missing client', {'code': 'code'}, SiwcFailure.invalidCallback),
        (
          'placeholder client',
          {'code': 'code', 'client_id': 'dynamic_agent_client'},
          SiwcFailure.invalidCallback,
        ),
        (
          'duplicate issued client',
          {
            'code': 'code',
            'client_id': [_issued, _issued],
          },
          SiwcFailure.invalidCallback,
        ),
        (
          'duplicate code',
          {
            'code': ['first', 'second'],
            'client_id': _issued,
          },
          SiwcFailure.invalidCallback,
        ),
        ('missing code', {'client_id': _issued}, SiwcFailure.invalidCallback),
        (
          'empty code',
          {'code': '', 'client_id': _issued},
          SiwcFailure.invalidCallback,
        ),
        (
          'invalid code',
          {'code': 'code\r\n', 'client_id': _issued},
          SiwcFailure.invalidCallback,
        ),
      ]) {
    test(
      'matching $label is terminal without exchange or disclosure',
      () async {
        final browser = _Browser(), http = _Http(tokens);
        final attempt = _start(browser, http);
        final uri = await browser.first.future;
        final reply = await _send(uri, fields);
        expect(reply, HttpStatus.badRequest);
        await _expectFailure(attempt, failure);
        // No POST, but the initial registration browser was handed off.
        expect(attempt.mayHaveRemoteEffect, isTrue);
        expect(http.posts.length, 0);
        expect(http.closed, isTrue);
        await _expectClosed(_redirect(uri));
      },
    );
  }

  for (final suppliesClientId in [false, true]) {
    test(
      'CLI argv omits tokens; returning callback supplies client_id: $suppliesClientId',
      () async {
        final command = Completer<(String, List<String>)>();
        final browser = DesktopOpenAiBrowserLauncher(
          operatingSystem: 'linux',
          processStarter: (exe, args) async {
            command.complete((exe, args));
          },
        );
        late Uri uri;
        final http = _Http(
          tokens,
          (form) => tokens.response(
            now: _now,
            clientId: form['client_id']!,
            nonce: uri.queryParameters['nonce']!,
          ),
        );
        final attempt = _start(
          browser,
          http,
          returning: selected,
          includeLoginHint: true,
        );
        final (exe, args) = await command.future;
        expect(exe == 'xdg-open', isTrue);
        uri = Uri.tryParse(args.single) ?? fail('Malformed browser argument');
        expect(
          uri.queryParameters['client_id'] == selected.registration.clientId,
          isTrue,
        );
        expect(
          uri.queryParameters['ext_agent_host_id'] ==
              selected.registration.hostId,
          isTrue,
        );
        for (final key in ['agent_name_hint', 'id_token_hint', 'login_hint']) {
          expect(uri.queryParameters.containsKey(key), isFalse);
        }
        for (final secret in [
          selected.accessToken,
          selected.idToken,
          selected.refreshToken,
        ].nonNulls) {
          expect(args.single.contains(secret), isFalse);
        }
        await _send(uri, {
          'code': 'new-code',
          if (suppliesClientId) 'client_id': _issued,
        });
        expect(
          (await _verified(attempt)).registration.subject ==
              selected.registration.subject,
          isTrue,
        );
        expect(http.posts.single.$2['client_id'] == _issued, isTrue);
        expect(attempt.mayHaveRemoteEffect, isTrue);
      },
    );
  }

  test(
    'only selected session supplies opt-in hints; callback cannot replace its client',
    () async {
      final browser = _PrivateBrowser(), http = _Http(tokens);
      final attempt = _start(
        browser,
        http,
        returning: selected,
        includeLoginHint: true,
      );
      final uri = await browser.first.future;
      expect(uri.queryParameters['id_token_hint'] == selected.idToken, isTrue);
      expect(
        uri.queryParameters['login_hint'] == selected.registration.email,
        isTrue,
      );
      expect(uri.queryParameters.containsKey('agent_name_hint'), isFalse);
      await _send(uri, {'client_id': 'oaiapp_other', 'code': 'code'});
      await _expectFailure(attempt, SiwcFailure.invalidCallback);
      expect(attempt.mayHaveRemoteEffect, isFalse);
      expect(http.posts.length, 0);
    },
  );

  test(
    'returning identity must match even if email and issued client agree',
    () async {
      final browser = _Browser();
      late Uri uri;
      final http = _Http(
        tokens,
        (form) => tokens.response(
          clientId: _issued,
          nonce: uri.queryParameters['nonce']!,
          now: _now,
          subject: 'other-subject',
        ),
      );
      final attempt = _start(
        browser,
        http,
        returningRegistration: selected.registration,
      );
      uri = await browser.first.future;
      await _send(uri, {'client_id': _issued, 'code': 'code'});
      await _expectFailure(attempt, SiwcFailure.invalidIdentity);
      expect(attempt.mayHaveRemoteEffect, isTrue);
      expect(http.posts.length, 1);
      expect(http.closed, isTrue);
    },
  );

  for (final consent in [false, true]) {
    test(
      'registration alone signs back in after sign-out (consent: $consent)',
      () async {
        late Uri uri;
        final browser = _PrivateBrowser();
        final http = _Http(
          tokens,
          (form) => tokens.response(
            now: _now,
            clientId: form['client_id']!,
            nonce: uri.queryParameters['nonce']!,
            scope: 'openid profile email',
            accessToken: null,
            refreshToken: null,
          ),
        );
        final attempt = _start(
          browser,
          http,
          returningRegistration: selected.registration,
          requestPlanConsent: consent,
          includeLoginHint: true,
        );
        uri = await browser.first.future;
        _expectFields(
          uri.queryParameters,
          {
            'client_id': _issued,
            'ext_agent_host_id': _host,
            'login_hint': selected.registration.email!,
            if (consent) 'prompt': 'consent',
            'response_type': 'code',
            'redirect_uri': _redirect(uri).toString(),
            'scope':
                'openid profile email offline_access resource.invoke chatgpt.tokens.use.direct',
            'resource': siwcResource,
            'code_challenge_method': 'S256',
          },
          variable: {'nonce', 'state', 'code_challenge'},
        );
        await _send(uri, {
          'code': 'returning-code',
          'scope': 'chatgpt.tokens.use.direct',
        });
        final result = await _verified(attempt);
        expect(http.posts.single.$2['client_id'] == _issued, isTrue);
        expect(
          result.registration.subject == selected.registration.subject,
          isTrue,
        );
        // An explicit re-consent request is not proof of a grant.
        expect(result.planAuthorized, isFalse);
      },
    );
  }

  test(
    're-consent requires an existing registration before browser launch',
    () async {
      final browser = _Browser(), http = _Http(tokens);
      await _expectFailure(
        _start(browser, http, requestPlanConsent: true),
        SiwcFailure.invalidClient,
      );
      expect(browser.count, 0);
      expect(http.posts, isEmpty);
    },
  );

  test(
    'a retained session cannot supply hints for a different registration',
    () async {
      for (final (host, client, subject, reason) in [
        (
          'urn:uuid:f8c46758-4774-4e39-a4e2-9085b95dd721',
          _issued,
          selected.registration.subject,
          SiwcFailure.hostIdentity,
        ),
        (
          _host,
          'other-issued-client',
          selected.registration.subject,
          SiwcFailure.invalidIdentity,
        ),
        (_host, _issued, 'other-subject', SiwcFailure.invalidIdentity),
      ]) {
        final other = await tokens.session(
          now: _now,
          hostId: host,
          clientId: client,
          subject: subject,
        );
        final browser = _PrivateBrowser(), http = _Http(tokens);
        final attempt = _start(
          browser,
          http,
          returningRegistration: selected.registration,
          returning: other,
          requestPlanConsent: true,
          includeLoginHint: true,
        );
        await _expectFailure(attempt, reason);
        expect(attempt.mayHaveRemoteEffect, isFalse);
        expect(browser.count, 0);
        expect(http.posts, isEmpty);
      }
    },
  );

  test('mismatched host cannot release returning hints', () async {
    final browser = _PrivateBrowser(), http = _Http(tokens);
    final attempt = _start(
      browser,
      http,
      returning: selected,
      hostId: 'urn:uuid:f8c46758-4774-4e39-a4e2-9085b95dd721',
    );
    await _expectFailure(attempt, SiwcFailure.hostIdentity);
    expect(browser.count, 0);
    expect(http.posts.length, 0);
  });

  for (final secondRejection in [false, true]) {
    test(
      'invalid_grant starts only one fresh flow (second rejection: $secondRejection)',
      () async {
        final browser = _Browser();
        late Uri second;
        final http = _Http(tokens, (form) {
          if (form['code'] == 'first' || secondRejection) {
            throw SiwcFailure.invalidGrant;
          }
          return tokens.response(
            now: _now,
            clientId: _issued,
            nonce: second.queryParameters['nonce']!,
          );
        });
        final attempt = _start(browser, http);
        final first = await browser.first.future;
        await _send(first, {'code': 'first', 'client_id': _issued});
        second = await browser.second.future;
        expect(attempt.mayHaveRemoteEffect, isTrue);
        expect(second.queryParameters['client_id'] == _issued, isTrue);
        expect(second.queryParameters['ext_agent_host_id'] == _host, isTrue);
        for (final key in ['agent_name_hint', 'id_token_hint', 'login_hint']) {
          expect(second.queryParameters.containsKey(key), isFalse);
        }
        for (final key in ['nonce', 'code_challenge', 'state']) {
          expect(
            second.queryParameters[key] != first.queryParameters[key],
            isTrue,
            reason: key,
          );
        }
        expect(
          await _send(second, {
            'state': first.queryParameters['state'],
            'code': 'first',
          }),
          HttpStatus.badRequest,
        );
        await _send(second, {'code': 'second'});
        if (secondRejection) {
          await _expectFailure(attempt, SiwcFailure.invalidGrant);
        } else {
          expect(
            (await _verified(attempt)).registration.clientId == _issued,
            isTrue,
          );
        }
        expect(browser.count, 2);
        expect(attempt.mayHaveRemoteEffect, isTrue);
        expect(http.posts.length, 2);
        final firstForm = http.posts.first.$2, secondForm = http.posts.last.$2;
        expect(
          firstForm['code'] == 'first' && secondForm['code'] == 'second',
          isTrue,
        );
        expect(
          firstForm['code_verifier'] != secondForm['code_verifier'],
          isTrue,
        );
        expect(
          firstForm['redirect_uri'] == _redirect(first).toString(),
          isTrue,
        );
        expect(
          secondForm['redirect_uri'] == _redirect(second).toString(),
          isTrue,
        );
        expect(http.closed, isTrue);
      },
    );
  }

  test('returning retry resolves each explicitly rejected exchange', () async {
    final browser = _Browser();
    final atSubmission = <bool>[];
    late SiwcAttempt attempt;
    final http = _Http(tokens, (_) {
      atSubmission.add(attempt.mayHaveRemoteEffect);
      throw SiwcFailure.invalidGrant;
    });
    attempt = _start(browser, http, returning: selected);
    final first = await browser.first.future;
    expect(attempt.mayHaveRemoteEffect, isFalse);
    await _send(first, {'code': 'first'});
    final second = await browser.second.future;
    expect(attempt.mayHaveRemoteEffect, isFalse);
    await _send(second, {'code': 'second'});
    await _expectFailure(attempt, SiwcFailure.invalidGrant);
    expect(attempt.mayHaveRemoteEffect, isFalse);
    expect(atSubmission, [true, true]);
  });

  test('retry denial cannot erase an initial browser registration', () async {
    for (final returning in [null, selected]) {
      final browser = _Browser();
      final http = _Http(tokens, (_) => throw SiwcFailure.invalidGrant);
      final attempt = _start(browser, http, returning: returning);
      await _send(await browser.first.future, {
        'client_id': _issued,
        'code': 'first',
      });
      await _send(await browser.second.future, {'error': 'access_denied'});
      await _expectFailure(attempt, SiwcFailure.denied);
      expect(attempt.mayHaveRemoteEffect, returning == null);
      expect(http.posts.length, 1);
    }
  });

  test('fresh recovery state cannot resubmit the rejected code', () async {
    final browser = _Browser(),
        http = _Http(tokens, (_) => throw SiwcFailure.invalidGrant);
    final attempt = _start(browser, http);
    final first = await browser.first.future;
    await _send(first, {'client_id': _issued, 'code': 'rejected'});
    final fresh = await browser.second.future;
    expect(
      fresh.queryParameters['state'] != first.queryParameters['state'],
      isTrue,
    );
    expect(await _send(fresh, {'code': 'rejected'}), HttpStatus.badRequest);
    await _expectFailure(attempt, SiwcFailure.invalidCallback);
    expect(http.posts.length, 1);
    expect(browser.count, 2);
  });

  test('ambiguous exchange failures are classified without replay', () async {
    for (final error in [
      SiwcFailure.temporary,
      SiwcFailure.malformedResponse,
      SiwcFailure.credentialRejected,
      StateError('private-server-details'),
    ]) {
      final browser = _Browser(), http = _Http(tokens, (form) => throw error);
      final attempt = _start(browser, http, returning: selected);
      await _send(await browser.first.future, {
        'code': 'possibly-consumed',
        'client_id': _issued,
      });
      await _expectFailure(
        attempt,
        error is SiwcFailure ? error : SiwcFailure.temporary,
      );
      expect(browser.count, 1);
      expect(attempt.mayHaveRemoteEffect, isTrue);
      expect(http.posts.length, 1);
      expect(http.closed, isTrue);
    }
  });

  for (final expire in [false, true]) {
    test(
      'late listener bind is closed without launch (deadline: $expire)',
      () async {
        final bind = Completer<HttpServer>();
        final browser = _Browser(), http = _Http(tokens);
        final attempt = _start(
          browser,
          http,
          bind: () => bind.future,
          deadline: expire
              ? const Duration(milliseconds: 25)
              : const Duration(minutes: 1),
        );
        if (!expire) attempt.cancel();
        await _expectFailure(
          attempt,
          expire ? SiwcFailure.deadline : SiwcFailure.cancelled,
        );
        expect(http.closed, isTrue);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final port = server.port;
        final observed = _TrackedServer(server);
        bind.complete(observed);
        await observed.closed.future;
        expect(observed.force, isTrue);
        expect(attempt.mayHaveRemoteEffect, isFalse);
        expect(browser.count, 0);
        await _expectClosed(Uri.http('127.0.0.1:$port'));
      },
    );
  }

  test(
    'bind and browser errors are value-free, terminal and cleaned up',
    () async {
      final browser = _Browser(), http = _Http(tokens);
      final badBind = _start(
        browser,
        http,
        bind: () => throw StateError('private-bind-error'),
      );
      await _expectFailure(badBind, SiwcFailure.listener);
      expect(badBind.mayHaveRemoteEffect, isFalse);
      expect(browser.count, 0);
      final launch = Completer<void>();
      final failing = _Browser(launch.future), secondHttp = _Http(tokens);
      final attempt = _start(failing, secondHttp);
      final uri = await failing.first.future;
      launch.completeError(StateError('private-launch-error'));
      await _expectFailure(attempt, SiwcFailure.browser);
      expect(attempt.mayHaveRemoteEffect, isTrue);
      expect(secondHttp.posts.length, 0);
      expect(secondHttp.closed, isTrue);
      await _expectClosed(_redirect(uri));
    },
  );

  test('listener setup failure after bind does not imply handoff', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((_) {}); // A second subscription must fail before launch.
    final browser = _Browser();
    final attempt = _start(browser, _Http(tokens), bind: () async => server);
    await _expectFailure(attempt, SiwcFailure.listener);
    expect(attempt.mayHaveRemoteEffect, isFalse);
    expect(browser.count, 0);
  });

  for (final initial in [false, true]) {
    test(
      'cancel before exchange fences a received callback (initial: $initial)',
      () async {
        final launch = Completer<void>();
        final browser = _Browser(launch.future), http = _Http(tokens);
        final attempt = _start(
          browser,
          http,
          returning: initial ? null : selected,
        );
        final uri = await browser.first.future;
        expect(attempt.mayHaveRemoteEffect, initial);
        await _send(uri, {'code': 'one-time-code', 'client_id': _issued});
        attempt.cancel();
        attempt.cancel();
        await _expectFailure(attempt, SiwcFailure.cancelled);
        await _expectClosed(_redirect(uri));
        launch.complete();
        await Future<void>(() {});
        expect(attempt.mayHaveRemoteEffect, initial);
        expect(http.posts.length, 0);
        expect(http.closed, isTrue);
      },
    );
  }

  test(
    'cancellation fences late exchange success and invalid_grant recovery',
    () async {
      for (final failed in [false, true]) {
        final token = Completer<Map<String, dynamic>>();
        final browser = _Browser(),
            http = _Http(tokens, (form) => token.future);
        final attempt = _start(browser, http, returning: selected);
        final uri = await browser.first.future;
        await _send(uri, {'code': 'code', 'client_id': _issued});
        await http.postStarted.future;
        expect(attempt.mayHaveRemoteEffect, isTrue);
        attempt.cancel();
        await _expectFailure(attempt, SiwcFailure.cancelled);
        if (failed) {
          token.completeError(SiwcFailure.invalidGrant);
        } else {
          token.complete(
            tokens.response(
              now: _now,
              clientId: _issued,
              nonce: uri.queryParameters['nonce']!,
            ),
          );
        }
        await Future<void>(() {});
        expect(attempt.mayHaveRemoteEffect, isTrue);
        expect(http.metadataRequests, 0);
        expect(http.posts.length, 1);
        expect(browser.count, 1);
        expect(http.closed, isTrue);
      }
    },
  );

  test(
    'a cancelled key lookup cannot publish over a separate authorized attempt',
    () async {
      final keys = Completer<Map<String, dynamic>>();
      late Uri oldUri;
      final oldBrowser = _Browser(),
          oldHttp = _Http(
            tokens,
            (form) => tokens.response(
              now: _now,
              clientId: _issued,
              nonce: oldUri.queryParameters['nonce']!,
            ),
            keys.future,
          );
      final old = _start(oldBrowser, oldHttp);
      oldUri = await oldBrowser.first.future;
      await _send(oldUri, {'client_id': _issued, 'code': 'first'});
      await oldHttp.keysStarted.future;
      old.cancel();
      await _expectFailure(old, SiwcFailure.cancelled);

      late Uri newUri;
      final newBrowser = _Browser(),
          newHttp = _Http(
            tokens,
            (form) => tokens.response(
              now: _now,
              clientId: 'oaiapp_other',
              nonce: newUri.queryParameters['nonce']!,
            ),
          );
      final fresh = _start(newBrowser, newHttp);
      newUri = await newBrowser.first.future;
      await _send(newUri, {'client_id': 'oaiapp_other', 'code': 'second'});
      final session = await _verified(fresh);
      keys.complete(tokens.jwks);
      await Future<void>(() {});
      await _expectFailure(old, SiwcFailure.cancelled);
      expect(session.registration.clientId == 'oaiapp_other', isTrue);
      expect(oldHttp.closed && newHttp.closed, isTrue);
    },
  );

  for (final stage in ['exchange', 'verification', 'commit']) {
    test(
      'cancelling owner authorization during $stage preserves actual settlement',
      () async {
        final peer = SiwcStorePeer();
        addTearDown(peer.mux.close);
        final store = await peer.open();
        final owner = SiwcAuth.fromObservation(
          await store.observe(),
          now: () => _now,
        );
        addTearDown(owner.retire);
        late Uri uri;
        final exchange = Completer<Map<String, dynamic>>(),
            keys = Completer<Map<String, dynamic>>(),
            commit = Completer<Object?>(),
            committing = Completer<void>();
        peer.overrides['managedCommit'] = () {
          committing.complete();
          return commit.future;
        };
        final browser = _Browser(),
            http = _Http(tokens, (_) => exchange.future, keys.future);
        final cancellation = SiwcAuthorizationCancellation();
        final pending = owner.authorize(
          browser: browser,
          cancellation: cancellation,
          createHttp: () => http,
        );
        final result = stage == 'commit'
            ? pending.then((_) {})
            : expectLater(pending, throwsA(SiwcFailure.cancelled));
        uri = await browser.first.future;
        await _send(uri, {'code': 'one-code', 'client_id': _issued});
        await http.postStarted.future;
        final issued = tokens.response(
          clientId: _issued,
          nonce: uri.queryParameters['nonce']!,
          now: _now,
        );
        if (stage != 'exchange') {
          exchange.complete(issued);
          await http.keysStarted.future;
        }
        if (stage == 'commit') {
          keys.complete(tokens.jwks);
          await committing.future;
        }
        cancellation.cancel();
        if (stage == 'commit') commit.complete({'done': true});
        await result;
        if (!exchange.isCompleted) exchange.complete(issued);
        if (!keys.isCompleted) keys.complete(tokens.jwks);
        await Future<void>(() {});
        expect(peer.methods, [
          'captureCurrentConfiguration',
          'managedRead',
          'managedBegin',
          'managedReleaseObservation',
          stage == 'commit' ? 'managedCommit' : 'managedAbandon',
        ]);
        if (stage == 'commit') {
          expect(owner.selectedState?.status, SiwcStatus.active);
          expect(owner.revision, 1);
        } else {
          expect(owner.selectedState, isNull);
          expect(owner.revision, 0);
        }
      },
    );
  }

  test(
    'a completed exact cancellation cannot disturb another attempt on the owner',
    () async {
      final owner = SiwcAuth(selected, now: () => _now);
      addTearDown(owner.retire);
      final first = SiwcAuthorizationCancellation(),
          second = SiwcAuthorizationCancellation();
      final browser = _Browser(), http = _Http(tokens);
      final bound = owner.bind();
      final stopped = expectLater(
        owner.authorize(
          browser: browser,
          cancellation: first,
          createHttp: () => http,
        ),
        throwsA(SiwcFailure.cancelled),
      );
      await browser.first.future;
      first.cancel();
      await stopped;
      expect((await bound.acquire()).sameCredentials(selected), isTrue);
      final other = _Browser();
      final denied = expectLater(
        owner.authorize(
          browser: other,
          cancellation: second,
          createHttp: () => _Http(tokens),
        ),
        throwsA(SiwcFailure.denied),
      );
      final uri = await other.first.future;
      first.cancel();
      await expectLater(
        owner.authorize(browser: other, cancellation: first),
        throwsA(SiwcFailure.staleObservation),
      );
      await _send(uri, {'error': 'access_denied'});
      await denied;
      expect((await bound.acquire()).sameCredentials(selected), isTrue);
    },
  );
}

SiwcAttempt _start(
  OpenAiBrowserLauncher browser,
  _Http http, {
  String hostId = _host,
  SiwcSession? returning,
  SiwcRegistration? returningRegistration,
  bool requestPlanConsent = false,
  bool includeLoginHint = false,
  Future<HttpServer> Function()? bind,
  Duration deadline = const Duration(minutes: 1),
}) {
  final attempt = startSiwcAuthorization(
    browser: browser,
    hostId: hostId,
    returning: returning,
    returningRegistration: returningRegistration,
    requestPlanConsent: requestPlanConsent,
    includeLoginHint: includeLoginHint,
    createHttp: () => http,
    now: () => _now,
    bindLoopback: bind,
    deadline: deadline,
  );
  // Some tests explicitly inspect the HTTP response before awaiting a denial.
  attempt.result.ignore();
  addTearDown(attempt.cancel);
  return attempt;
}

class _Browser implements OpenAiBrowserLauncher {
  _Browser([this.gate]);
  final Future<void>? gate;
  final first = Completer<Uri>(), second = Completer<Uri>();
  int count = 0;
  @override
  Future<void> open(Uri uri) async {
    count++;
    (count == 1 ? first : second).complete(uri);
    await gate;
  }
}

final class _PrivateBrowser extends _Browser
    implements SiwcPrivateBrowserLauncher {}

// Never hand matchers a credential, URL, response body, form, or foreign error:
// on failure the test runner normally renders both expected and actual values.
void _expectFields(
  Map<String, String> fields,
  Map<String, String> fixed, {
  Set<String> variable = const {},
}) {
  expect(fields.length, fixed.length + variable.length);
  for (final key in variable) {
    expect(fields.containsKey(key), isTrue, reason: key);
  }
  for (final entry in fixed.entries) {
    expect(fields[entry.key] == entry.value, isTrue, reason: entry.key);
  }
}

Future<void> _expectFailure(SiwcAttempt attempt, SiwcFailure expected) async {
  final matched = await attempt.result.then(
    (_) => false,
    onError: (Object error) => identical(expected, error),
  );
  expect(matched, isTrue, reason: 'Expected ${expected.name}');
}

Future<SiwcSession> _verified(SiwcAttempt attempt) async {
  try {
    return await attempt.result;
  } on SiwcFailure {
    rethrow;
  } catch (_) {
    fail('Unclassified authorization error');
  }
}

Uri _redirect(Uri uri) {
  try {
    final target = Uri.tryParse(uri.queryParameters['redirect_uri']!);
    if (target != null &&
        target.scheme == 'http' &&
        target.host == '127.0.0.1' &&
        target.port > 0 &&
        target.userInfo.isEmpty &&
        !target.hasQuery &&
        !target.hasFragment &&
        target.path == '/auth/callback') {
      return target;
    }
  } catch (_) {
    // Never include a malformed launch URL in an exception.
  }
  fail('Expected an owned IPv4 loopback callback');
}

Future<int> _send(
  Uri authorization,
  Map<String, dynamic> fields, {
  String method = 'GET',
  String? path,
  String? host,
}) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final int status;
  final bool safeHeaders, fixedBody;
  try {
    final uri = _redirect(authorization).replace(
      path: path,
      queryParameters: {
        'state': authorization.queryParameters['state'],
        ...fields,
      },
    );
    final req = await client.openUrl(method, uri);
    req.followRedirects = false;
    if (host != null) req.headers.set(HttpHeaders.hostHeader, host);
    final res = await req.close();
    status = res.statusCode;
    safeHeaders =
        res.headers.value('Cache-Control') == 'no-store' &&
        res.headers.value('Referrer-Policy') == 'no-referrer';
    final body = await utf8.decoder.bind(res).join();
    fixedBody =
        body ==
        (status == HttpStatus.ok
            ? 'Callback received. Return to ADELE.'
            : 'Callback not accepted. Return to ADELE.');
  } catch (_) {
    fail('Loopback callback transport or decoding failed');
  } finally {
    client.close(force: true);
  }
  expect(safeHeaders, isTrue, reason: 'Callback privacy headers');
  expect(
    fixedBody,
    isTrue,
    reason: 'Callback response must contain only fixed text',
  );
  return status;
}

Future<void> _expectClosed(Uri uri) => expectLater(
  Socket.connect(uri.host, uri.port).then((socket) => socket.destroy()),
  throwsA(isA<SocketException>()),
);

typedef _Exchange =
    FutureOr<Map<String, dynamic>> Function(Map<String, String>);

final class _Http implements SiwcHttp {
  _Http(this.tokens, [this.exchange, this.keys]);
  final SiwcTestTokens tokens;
  final _Exchange? exchange;
  final Future<Map<String, dynamic>>? keys;
  final posts = <(Uri, Map<String, String>)>[];
  final postStarted = Completer<void>(), keysStarted = Completer<void>();
  int metadataRequests = 0;
  bool closed = false;

  @override
  void close() => closed = true;
  @override
  Future<Map<String, dynamic>> postForm(
    Uri uri,
    Map<String, String> fields,
  ) async {
    posts.add((uri, fields));
    if (!postStarted.isCompleted) postStarted.complete();
    return exchange!(fields);
  }

  @override
  Future<Uri> metadataEndpoint(String field) async {
    metadataRequests++;
    expect(field == 'jwks_uri', isTrue);
    return SiwcTestJwksHttp.keys;
  }

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) async {
    expect(uri == SiwcTestJwksHttp.keys, isTrue);
    expect(bearer == null, isTrue);
    keysStarted.complete();
    if (keys != null) return keys!;
    return tokens.jwks;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _TrackedServer implements HttpServer {
  _TrackedServer(this.inner, {this.faults = const []});
  final HttpServer inner;
  final List<Symbol> faults;
  int _index = 0;
  final closed = Completer<void>();
  bool? force;
  @override
  InternetAddress get address => inner.address;
  @override
  int get port => inner.port;
  @override
  StreamSubscription<HttpRequest> listen(
    void Function(HttpRequest)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => inner.listen(
    (request) => onData?.call(
      _index < faults.length ? _Unreadable(request, faults[_index++]) : request,
    ),
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  Future<HttpServer> close({bool force = false}) async {
    this.force = force;
    await inner.close(force: force);
    closed.complete();
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Unreadable implements HttpRequest {
  _Unreadable(this.request, this.getter);
  final HttpRequest request;
  final Symbol getter;
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName;
    if (name == getter) {
      throw const FormatException('Synthetic request getter failure');
    }
    return switch (name) {
      #method => request.method,
      #uri => request.uri,
      #headers => request.headers,
      #response => request.response,
      _ => super.noSuchMethod(invocation),
    };
  }
}
