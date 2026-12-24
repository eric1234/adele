import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_consumer_store.dart';
import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

final _now = DateTime.utc(2026, 11, 15);
final _endpoint = Uri.parse('https://api.openai.com/v1/responses');
const _model = 'gpt-6.2-sol';
const _remote = 'untrusted-remote-marker';
const _renewedAccess = 'rotated-access-fixture';
const _renewedRefresh = 'rotated-refresh-fixture';
const _route = '1cc840af-65fb-44e5-ad89-b466182817e6';

ModelProviderAffinity _affinity([String id = _route]) =>
    ModelProviderAffinity(id: id, state: null);

String _sessionId(SiwcProviderRequest request) {
  expect(request.headers['session-id'] == null, isTrue);
  expect(request.headers['session_id']?.length, 1);
  final id = request.headers.value('session_id')!;
  expect(
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    ).hasMatch(id),
    isTrue,
  );
  expect(request.body.toString().contains(id), isFalse);
  return id;
}

Map<String, dynamic> _replacement() => {
  'access_token': _renewedAccess,
  'refresh_token': _renewedRefresh,
  'expires_in': 3600,
  'token_type': 'Bearer',
};

void main() {
  late SiwcTestTokens tokens;
  late SiwcSession session;
  setUpAll(() async {
    tokens = SiwcTestTokens();
    session = await tokens.session(now: _now);
  });

  group('selected SIWC authorization', () {
    test('only valid Session routes add a hint, never to JSON', () async {
      final hints = [
        null,
        _affinity('not-a-route'),
        _affinity(_route.replaceAll('-', '')),
        _affinity(_route.replaceFirst('-4', '-5')),
        _affinity(_route.replaceFirst('-a', '-c')),
        _affinity(' $_route'),
        _affinity('$_route\r\nother: injected'),
        _affinity(),
      ];
      final http = SiwcProviderHttp([
        for (final _ in hints) _measuredResponse(),
      ]);
      final provider = _provider(http, session);
      for (final hint in hints) {
        final terminal =
            (await provider.invoke(_request(affinity: hint)).last).terminal!;
        expect(terminal.settlement, ModelProviderSettlement.completed);
        final eligible = hint?.id == _route;
        final outgoing = http.requests.last;
        expect(outgoing.headers.fields.keys.toSet(), {
          'accept',
          'content-type',
          'authorization',
          if (eligible) 'session_id',
        });
        expect(_continuity(terminal)['profile'], 'siwc');
        expect(_continuity(terminal)['sessionIdHeaderSent'], eligible);
        if (eligible) {
          final id = _sessionId(outgoing);
          expect(id == _route, isFalse);
          _safeTerminal(terminal, [_route, id]);
        }
      }
      _expectPosts(http, hints.length);
      expect(http.requests.map((r) => r.body.toString()).toSet().length, 1);
    });

    test(
      'overlapping requests isolate route, exact model and registration',
      () async {
        final auth = SiwcAuth(
          session,
          now: () => _now,
          http: SiwcProviderAuthHttp(),
        );
        addTearDown(auth.retire);
        final binding = auth.bind();
        final pending = SiwcProviderResponse();
        final http = SiwcProviderHttp([
          pending,
          for (var i = 0; i < 4; i++) _measuredResponse(),
        ]);
        final provider = _boundProvider(http, binding);
        final request = _request(affinity: _affinity());
        final first = provider.invoke(request).last;
        await pending.listening.future;
        await provider
            .invoke(_request(affinity: _affinity('2${_route.substring(1)}')))
            .last;
        await provider
            .invoke(
              _request(affinity: _affinity(), model: _model.toUpperCase()),
            )
            .last;
        await _boundProvider(http, binding).invoke(request).last;
        final next = (await provider.invoke(request).last).terminal!;
        expect(_continuity(next)['status'], 'initial');
        final ids = http.requests.map(_sessionId).toList();
        expect(ids.take(4).toSet().length, 4);
        expect(ids.first == ids.last, isTrue);
        pending
          ..send(_message('Late.'))
          ..complete();
        expect(
          (await first).terminal!.settlement,
          ModelProviderSettlement.completed,
        );
      },
    );

    test(
      'the same URL does not bridge profiles and custom endpoints never opt in',
      () async {
        final http = SiwcProviderHttp([
          _priorResponse(),
          _priorResponse(),
          _success(),
          _measuredResponse(),
          _measuredResponse(),
        ]);
        final plan = _provider(http, session);
        final planReplay = _priorReplay(await plan.invoke(_request()).toList());
        OpenAiModelProvider api(Uri url) {
          final client = OpenAiModelProvider(
            apiKey: 'fixture',
            endpoint: url,
            httpClient: http,
          );
          addTearDown(client.close);
          return client;
        }

        final stock = api(_endpoint);
        final apiReplay = _priorReplay(
          await stock
              .invoke(_request(prior: planReplay, affinity: _affinity()))
              .toList(),
        );
        expect(http.requests.last.headers['session_id'] == null, isTrue);
        expect(http.requests.last.headers['session-id'] == null, isTrue);
        expect(apiReplay.scope, isNot(planReplay.scope));
        await plan.invoke(_request(prior: apiReplay)).last;
        for (final endpoint in [
          Uri.parse('https://example.test/v1/responses'),
          _endpoint.replace(query: 'version=custom'),
        ]) {
          final terminal =
              (await api(endpoint)
                      .invoke(_request(prior: apiReplay, affinity: _affinity()))
                      .last)
                  .terminal!;
          expect(terminal.settlement, ModelProviderSettlement.completed);
          expect(terminal.replayScope, isNull);
          expect(_continuity(terminal)['profile'], 'customOrUnknown');
          expect(_continuity(terminal)['sessionIdHeaderSent'], false);
          expect(http.requests.last.headers['session_id'] == null, isTrue);
        }
        for (final outgoing in http.requests.skip(1)) {
          expect(outgoing.body.toString(), contains('Prior answer.'));
          expect(outgoing.body.toString(), isNot(contains('opaque-history')));
          expect(outgoing.body.toString(), isNot(contains('msg-prior')));
        }
      },
    );

    for (final siwc in [false, true]) {
      test(
        'siwc=$siwc rejects replay without leaking it or retrying without it',
        () async {
          const reflection = 'rejected-opaque-history';
          const error = {'code': reflection, 'message': reflection};
          final http = SiwcProviderHttp([
            _priorResponse(),
            _jsonError(400, {'error': error})
              ..headers.set('x-request-id', reflection)
              ..headers.set('retry-after', reflection),
            SiwcProviderResponse()
              ..headers.set('x-request-id', reflection)
              ..send({
                'type': 'response.failed',
                'response': {
                  'error': error,
                  'model': reflection,
                  'id': reflection,
                },
              }),
          ]);
          final client = siwc
              ? _provider(http, session)
              : OpenAiModelProvider(apiKey: 'fixture-key', httpClient: http);
          if (!siwc) addTearDown(client.close);
          final prior = _priorReplay(await client.invoke(_request()).toList());
          for (final kind in [
            ModelProviderFailureKind.invalidRequest,
            ModelProviderFailureKind.providerFailure,
          ]) {
            final events = await client.invoke(_request(prior: prior)).toList();
            final failure = _failed(events, kind);
            expect(failure.providerDetails['httpAttemptCount'], 1);
            _safeTerminal(events.single.terminal!, [
              prior.scope,
              'opaque-history',
            ]);
            expect(
              http.requests.last.body.toString(),
              contains('opaque-history'),
            );
          }
          _expectPosts(http, 3);
        },
      );
    }

    test('incompatible API output remains current-Run evidence only', () async {
      final responses = [
        for (final model in [
          'gpt-6.2-astra',
          '$_model-mini',
          '$_model-2026-11-99',
          '',
          1,
        ])
          SiwcProviderResponse()
            ..send(_message('Done.'))
            ..send({
              'type': 'response.completed',
              'response': {'model': model},
            }),
        for (final native in [
          {'type': 'compaction', 'encrypted_content': 'opaque-context'},
          {'type': 'compaction'},
          {'type': 'reasoning', 'id': 'rs-id-only'},
          {'type': 'reasoning', 'encrypted_content': 7},
        ])
          SiwcProviderResponse()
            ..send(_item(native))
            ..complete(),
      ];
      final http = SiwcProviderHttp(responses);
      final api = OpenAiModelProvider(apiKey: 'fixture-key', httpClient: http);
      addTearDown(api.close);
      for (final _ in responses) {
        final events = await api.invoke(_request()).toList();
        expect(events.first.output, isNotNull);
        expect(
          _terminal(events, ModelProviderSettlement.completed).replayScope,
          isNull,
        );
      }
    });

    test(
      'replay follows renewal and retry but never another sign-in',
      () async {
        var now = _now;
        final oauth = SiwcProviderAuthHttp(_replacement);
        final auth = SiwcAuth(session, now: () => now, http: oauth);
        addTearDown(auth.retire);
        final source = _BindingSource(auth.bind());
        final reset = SiwcProviderResponse();
        final pending = SiwcProviderResponse();
        final http = SiwcProviderHttp([
          _priorResponse(),
          reset,
          _measuredResponse(),
          pending,
          _measuredResponse(),
        ]);
        final provider = _boundProvider(http, source);
        ModelProviderAffinity route([ModelProviderTerminal? previous]) =>
            ModelProviderAffinity(id: _route, state: previous?.affinityState);
        final first = await provider
            .invoke(_request(affinity: route()))
            .toList();
        final prior = _priorReplay(first);
        expect(first.last.terminal!.usage, isNull);
        _safeTerminal(first.last.terminal!, _private(session));
        final request = _request(
          prior: prior,
          affinity: route(first.last.terminal),
        );
        final retried = provider.invoke(request).last;
        await reset.listening.future;
        now = auth.renewalAt!;
        reset.bytes.addError(const SocketException('reset'));
        final second = (await retried).terminal!;
        expect(second.replayScope, prior.scope);
        final local = _continuity(second);
        expect(local['profile'], 'siwc');
        expect(local['sessionIdHeaderSent'], isTrue);
        expect(local['httpAttempts'], 2);
        expect(local['transportRetries'], 1);
        expect(local['ownerCompatible'], true);
        expect(local['previousInputItems'], 2);
        expect(local['inputItems'], 4); // Includes historical native replay.
        expect(local['matchingItems'], 1);
        expect(local['previousType'], 'user');
        expect(local['currentType'], 'reasoning');
        expect(local['status'], 'mismatch');
        expect(
          local['requestBytes'],
          utf8.encode(http.requests[2].body.toString()).length,
        );
        expect(oauth.refreshes, 1);
        expect(
          http.requests[2].headers.value('authorization') ==
              'Bearer $_renewedAccess',
          true,
        );
        expect(
          http.requests[2].body.toString(),
          http.requests[1].body.toString(),
        );
        expect(http.requests[2].body.toString(), contains('opaque-history'));

        final old = provider.invoke(request).last;
        await pending.listening.future;
        expect(http.requests.last.body.toString(), contains('opaque-history'));
        // Identical account and even identical tokens are not a renewed grant.
        await auth.reauthorize((_, previous) async => previous!);
        source.binding = auth.bind();
        final fresh =
            (await provider
                    .invoke(_request(prior: prior, affinity: route(second)))
                    .last)
                .terminal!;
        expect(_continuity(fresh)['status'], 'unavailable');
        expect(_continuity(fresh)['ownerCompatible'], false);
        expect(fresh.replayScope, isNotNull);
        expect(fresh.replayScope, isNot(prior.scope));
        expect(
          http.requests.last.body.toString(),
          isNot(contains('opaque-history')),
        );
        expect(http.requests.last.body.toString(), contains('Prior answer.'));
        pending
          ..send(_message('Late.'))
          ..complete();
        expect((await old).terminal!.replayScope, prior.scope);
        _expectPosts(http, 5);
        final ids = http.requests.map(_sessionId).toList();
        expect(ids.take(4).toSet().length, 1);
        expect(ids.first == ids.last, isFalse);
        _safeTerminal(second, [_route, ...ids]);
        _safeTerminal(fresh, [_route, ...ids]);
      },
    );

    test(
      'account replacement during replay submission validation aborts before write',
      () async {
        final store = SiwcConsumerStore(session);
        final auth = await SiwcAuth.open(
          store,
          http: SiwcProviderAuthHttp(),
          now: () => _now,
        );
        addTearDown(auth.retire);
        final http = SiwcProviderHttp([_priorResponse(), _success()]);
        final provider = _boundProvider(http, auth.bind());
        final prior = _priorReplay(await provider.invoke(_request()).toList());
        final acquire = store.gateNextRead();
        final result = provider
            .invoke(_request(prior: prior, affinity: _affinity()))
            .toList();
        await acquire.entered.future;
        final validation = store.gateNextRead();
        acquire.release.complete();
        await validation.entered.future;
        await store.replace(
          await tokens.session(
            now: _now,
            subject: 'another-account',
            accessToken: 'different-access',
          ),
        );
        validation.release.complete();
        final failure = _failed(
          await result,
          ModelProviderFailureKind.authentication,
        );
        expect(failure.providerCode, 'siwc_sessionChanged');
        expect(http.requests, hasLength(2));
        final aborted = http.requests.last;
        await aborted.aborted.future;
        expect(aborted.headers.fields, isEmpty);
        expect(aborted.body.isEmpty, true);
        expect(aborted.submitted, false);
      },
    );

    test(
      'only the selected bearer goes to the fixed Responses endpoint',
      () async {
        final other = await tokens.session(
          now: _now,
          clientId: 'oaiapp_other',
          subject: 'other-subject',
          accessToken: 'other-access-token',
        );
        final http = SiwcProviderHttp([
          for (var i = 0; i < 2; i++)
            _success()..headers.set('x-codex-turn-state', 'server-turn'),
        ]);
        final request = _request(
          affinity: ModelProviderAffinity(
            id: 'foreign-scope',
            state: ModelProviderNativeEnvelope(
              kind: 'openai.chatgpt.affinity.v1',
              compatibility: {'version': 1},
              data: {
                'accountId': 'foreign-account',
                'turnState': 'foreign-turn',
                'fedRamp': true,
              },
            ),
          ),
        );

        for (final selected in [session, other]) {
          final events = await _provider(
            http,
            selected,
          ).invoke(request).toList();
          final terminal = _terminal(events, ModelProviderSettlement.completed);
          expect(terminal.affinityState?.kind, 'openai.continuity.v1');
          expect(terminal.nativeState, isNull);
          final outgoing = http.requests.last;
          expect(outgoing.followRedirects, isFalse);
          // Compare privately: runner failures must never render credentials.
          expect(
            outgoing.headers.value('authorization') ==
                'Bearer ${selected.accessToken}',
            isTrue,
          );
          expect(outgoing.headers.contentType?.mimeType, 'application/json');
          expect(outgoing.headers.value('accept'), 'text/event-stream');
          expect(
            outgoing.headers.fields.keys.toSet().difference({
              'authorization',
              'accept',
              'content-type',
            }).isEmpty,
            isTrue,
            reason: 'No API-key, account, FedRAMP, or Codex affinity headers',
          );
          for (final private in [
            ..._private(selected),
            'foreign-scope',
            'foreign-account',
            'foreign-turn',
            'server-turn',
          ]) {
            expect(outgoing.body.toString().contains(private), isFalse);
          }
        }
        expect(http.urls.length, 2);
        expect(http.urls.every((url) => url == _endpoint), isTrue);
      },
    );

    test(
      'identity-only, withheld grant and nonrenewable expiry stop before HTTP',
      () async {
        final identity = await tokens.session(
          now: _now,
          scope: 'openid',
          accessToken: null,
          refreshToken: null,
        );
        final ungranted = await tokens.session(
          now: _now,
          scope: 'openid profile email resource.invoke',
        );
        final nonrenewable = await tokens.session(
          now: _now,
          scope: 'openid resource.invoke chatgpt.tokens.use.direct',
          refreshToken: null,
        );
        for (final (selected, now, kind) in [
          (identity, _now, ModelProviderFailureKind.permission),
          (ungranted, _now, ModelProviderFailureKind.permission),
          (
            nonrenewable,
            nonrenewable.expiresAt!,
            ModelProviderFailureKind.authentication,
          ),
        ]) {
          final http = SiwcProviderHttp([]);
          final events = await _provider(
            http,
            selected,
            now: () => now,
          ).invoke(_request()).toList();
          _failed(events, kind);
          expect(http.urls.length, 0);
        }
      },
    );

    test('failed renewal cannot disclose its exception or fall back', () async {
      final oauth = SiwcProviderAuthHttp(
        () => throw StateError('${session.idToken} $_remote'),
      );
      final auth = SiwcAuth(
        session,
        now: () => session.expiresAt!,
        http: oauth,
      );
      addTearDown(auth.retire);
      final http = SiwcProviderHttp([]);
      final events = await _boundProvider(
        http,
        auth.bind(),
      ).invoke(_request()).toList();
      _terminal(events, ModelProviderSettlement.failed);
      _safeTerminal(events.single.terminal!, [..._private(session), _remote]);
      expect(oauth.refreshes, 1);
      expect(http.urls.length, 0);
    });

    for (final close in [false, true]) {
      test(
        '${close ? 'close' : 'cancel'} waiting provider fences only its invocation, not shared renewal',
        () async {
          final gate = Completer<Map<String, dynamic>>();
          final oauth = SiwcProviderAuthHttp(() => gate.future);
          final auth = SiwcAuth(
            session,
            now: () => session.expiresAt!,
            http: oauth,
          );
          addTearDown(auth.retire);
          final http = SiwcProviderHttp([]);
          final provider = _boundProvider(http, auth.bind());
          final events = <ModelProviderEvent>[];
          final done = Completer<void>();
          final sub = provider
              .invoke(_request())
              .listen(events.add, onDone: done.complete);
          await oauth.refreshing.future;
          final peerHttp = SiwcProviderHttp([_success(), _success()]);
          final peer = _boundProvider(peerHttp, auth.bind());
          final surviving = peer.invoke(_request()).toList();
          await _turn(); // Both consumers are now waiting on the same refresh.
          if (close) {
            provider.close();
            await done.future;
          } else {
            await sub.cancel();
          }
          gate.complete(_replacement());
          _terminal(await surviving, ModelProviderSettlement.completed);
          _terminal(
            await peer.invoke(_request()).toList(),
            ModelProviderSettlement.completed,
          );
          expect(events.length, 0);
          expect(http.urls.length, 0);
          expect(http.closes, 0);
          expect(oauth.refreshes, 1);
          expect(oauth.revocations, 0);
          _expectPosts(peerHttp, 2);
          expect(
            peerHttp.requests.every(
              (r) =>
                  r.headers.value('authorization') == 'Bearer $_renewedAccess',
            ),
            isTrue,
          );
        },
      );
    }

    for (final fence in [
      'cancel',
      'close',
      'expiry',
      'sign-out',
      'rotation',
      'reauthorize',
    ]) {
      test(
        '$fence during acquisition prevents late bearer submission',
        () async {
          final gate = Completer<void>();
          var now = _now;
          final oauth = SiwcProviderAuthHttp(_replacement);
          final auth = SiwcAuth(session, now: () => now, http: oauth);
          addTearDown(auth.retire);
          final http = SiwcProviderHttp([_success()], acquisition: gate.future);
          final provider = _boundProvider(http, auth.bind());
          final events = <ModelProviderEvent>[];
          final done = Completer<void>();
          final sub = provider
              .invoke(_request())
              .listen(events.add, onDone: done.complete);
          await http.acquiring.future;
          switch (fence) {
            case 'cancel':
              await sub.cancel();
            case 'close':
              provider.close();
              await done.future;
            case 'expiry':
              now = session.expiresAt!;
            case 'sign-out':
              await auth.signOut();
            case 'rotation':
              // The previous bearer is still unexpired but no longer current.
              now = session.expiresAt!.subtract(const Duration(seconds: 1));
              await auth.bind().acquire();
            case 'reauthorize':
              await auth.reauthorize(
                (_, _) => tokens.session(
                  now: now,
                  accessToken: _renewedAccess,
                  refreshToken: _renewedRefresh,
                ),
              );
          }
          gate.complete();
          await http.requests.single.aborted.future;
          expect(http.urls.length, 1);
          expect(
            http.requests.single.headers.fields.containsKey('authorization'),
            isFalse,
          );
          expect(http.requests.single.body.isEmpty, isTrue);
          expect(http.requests.single.submitted, isFalse);
          if (fence == 'cancel' || fence == 'close') {
            expect(events.length, 0);
          } else {
            await done.future;
            _failed(events, ModelProviderFailureKind.authentication);
          }
          expect(oauth.refreshes, fence == 'rotation' ? 1 : 0);
          if (fence == 'reauthorize') {
            // Even a subsequent invocation must not move to the new lifecycle.
            _failed(
              await provider.invoke(_request()).toList(),
              ModelProviderFailureKind.authentication,
            );
            _expectPosts(http, 1);
          }
        },
      );
    }

    for (final fence in ['external rotation', 'cancel', 'close']) {
      test('$fence during protected submission check prevents POST', () async {
        final store = SiwcConsumerStore(session);
        final oauth = SiwcProviderAuthHttp();
        final auth = await SiwcAuth.open(store, http: oauth, now: () => _now);
        addTearDown(auth.retire);
        final connection = Completer<void>();
        final http = SiwcProviderHttp([
          _success(),
        ], acquisition: connection.future);
        final provider = _boundProvider(http, auth.bind());
        final events = <ModelProviderEvent>[];
        final done = Completer<void>();
        final sub = provider
            .invoke(_request())
            .listen(events.add, onDone: done.complete);
        await http.acquiring.future;
        final validation = store.gateNextRead();
        connection.complete();
        await validation.entered.future;
        switch (fence) {
          case 'external rotation':
            await store.replace(
              await tokens.session(
                now: _now,
                accessToken: _renewedAccess,
                refreshToken: _renewedRefresh,
              ),
            );
          case 'cancel':
            await sub.cancel();
          case 'close':
            provider.close();
            await done.future;
        }
        validation.release.complete();
        await http.requests.single.aborted.future;
        await _turn(); // Drain the released validation and submission continuation.
        expect(http.requests.single.submitted, isFalse);
        expect(http.requests.single.headers.value('authorization'), isNull);
        expect(http.requests.single.body.isEmpty, isTrue);
        if (fence == 'external rotation') {
          await done.future;
          _terminal(events, ModelProviderSettlement.failed);
        } else {
          expect(events, isEmpty);
        }
        _expectPosts(http, 1);
        expect(oauth.refreshes, 0);
        expect(oauth.revocations, 0);
      });
    }

    test('admitted SSE events use no further protected reads', () async {
      final store = SiwcConsumerStore(session);
      final auth = await SiwcAuth.open(
        store,
        http: SiwcProviderAuthHttp(),
        now: () => _now,
      );
      addTearDown(auth.retire);
      final response = SiwcProviderResponse();
      final provider = _boundProvider(
        SiwcProviderHttp([response]),
        auth.bind(),
      );
      final result = provider.invoke(_request()).toList();
      await response.listening.future;
      final atSubmission = store.reads;
      response
        ..send(_delta('One'))
        ..send(_delta(' two.'))
        ..send(_message('One two.'))
        ..complete();
      _terminal(await result, ModelProviderSettlement.completed);
      expect(store.reads, atSubmission);
    });

    test('pre-output transport retry uses the peer-committed bearer', () async {
      final store = SiwcConsumerStore(session);
      final oauth = SiwcProviderAuthHttp();
      final auth = await SiwcAuth.open(store, http: oauth, now: () => _now);
      addTearDown(auth.retire);
      final first = SiwcProviderResponse();
      final http = SiwcProviderHttp([first, _success()]);
      final provider = _boundProvider(http, auth.bind());
      final result = provider.invoke(_request()).toList();
      await first.listening.future;
      await store.replace(
        await tokens.session(
          now: _now,
          accessToken: _renewedAccess,
          refreshToken: _renewedRefresh,
        ),
      );
      first.bytes.addError(const SocketException('reset'));
      _terminal(await result, ModelProviderSettlement.completed);
      _expectPosts(http, 2);
      expect(
        http.requests.first.headers.value('authorization') ==
            'Bearer ${session.accessToken}',
        isTrue,
      );
      expect(
        http.requests.last.headers.value('authorization') ==
            'Bearer $_renewedAccess',
        isTrue,
      );
      expect(oauth.refreshes, 0);
    });

    test('redirect never changes endpoint or resubmits credentials', () async {
      final redirect = SiwcProviderResponse(statusCode: 307)
        ..headers.set(
          'location',
          'https://chatgpt.com/backend-api/codex/responses',
        )
        ..end();
      final http = SiwcProviderHttp([redirect, _success()]);
      final events = await _provider(http, session).invoke(_request()).toList();
      _terminal(events, ModelProviderSettlement.failed);
      expect(http.urls.length, 1);
      expect(http.urls.single == _endpoint, isTrue);
      expect(http.requests.single.followRedirects, isFalse);
    });
  });

  group('SIWC stream admission and semantic terminal', () {
    for (final type in [null, 'Text/Event-Stream; charset=utf-8']) {
      test(
        'ordered observation, output and terminal with ${type ?? 'absent Content-Type'}',
        () async {
          final response = SiwcProviderResponse(contentType: type)
            ..headers.set('x-request-id', 'req-fixture')
            ..send(_delta('Partial'))
            ..send(_message('Authoritative.'))
            ..send({
              'type': 'response.completed',
              'response': {
                'status': 'completed',
                'model': 'reported-model',
                'id': 'response-fixture',
                'usage': {
                  'input_tokens': 11,
                  'output_tokens': 5,
                  'total_tokens': 16,
                  'input_tokens_details': {'cached_tokens': 2},
                  'output_tokens_details': {'reasoning_tokens': 1},
                },
              },
            })
            ..send(_delta('after terminal'))
            ..send({'type': 'error', 'message': _remote});
          final http = SiwcProviderHttp([response]);
          final events = await _provider(
            http,
            session,
          ).invoke(_request()).toList();
          final terminal = _terminal(events, ModelProviderSettlement.completed);
          expect(events.map((e) => e.kind), [
            ModelProviderEventKind.observation,
            ModelProviderEventKind.output,
            ModelProviderEventKind.terminal,
          ]);
          expect(events.first.observation!.textDelta, 'Partial');
          expect(events[1].output!.text, 'Authoritative.');
          expect(terminal.requestId, 'req-fixture');
          expect(terminal.responseId, 'response-fixture');
          expect(terminal.effectiveModel, 'reported-model');
          expect(terminal.usage!.inputTokens, 11);
          expect(terminal.usage!.outputTokens, 5);
          expect(terminal.usage!.cacheReadTokens, 2);
          expect(terminal.usage!.providerDetails, {
            'totalTokens': 16,
            'reasoningTokens': 1,
            'openai.requestContinuity.v1': {
              'local': {
                'profile': 'siwc',
                'sessionIdHeaderSent': false,
                'status': 'unavailable',
                'inputItems': 2,
                'requestBytes': utf8
                    .encode(http.requests.single.body.toString())
                    .length,
                'httpAttempts': 1,
                'transportRetries': 0,
              },
            },
          });
          await response.disposed.future;
          expect(http.urls.length, 1);
        },
      );
    }

    test(
      'incompatible, empty or ambiguous Content-Type rejects even valid SSE',
      () async {
        for (final header in <Object>[
          '',
          'application/json',
          'text/html',
          'text/event-stream-bogus',
          ['text/event-stream', 'application/json'],
        ]) {
          final response = _success()..headers.set('content-type', header);
          final http = SiwcProviderHttp([response]);
          final events = await _provider(
            http,
            session,
          ).invoke(_request()).toList();
          _failed(events, ModelProviderFailureKind.malformedResponse);
          await response.disposed.future;
          expect(http.urls.length, 1);
        }
      },
    );

    for (final (label, bytes, attempts) in [
      ('HTML', utf8.encode('<html>not SSE</html>'), 1),
      ('invalid UTF-8', [0xff, 0xfe], 1),
      ('invalid JSON', utf8.encode('data: {invalid}\n\n'), 1),
      (
        'unterminated record',
        utf8.encode('data: {"type":"response.completed"}\n'),
        1,
      ),
      ('sentinel without terminal', utf8.encode('data: [DONE]\n\n'), 1),
      (
        'incomplete stream',
        utf8.encode('data: {"type":"response.created"}\n\n'),
        2,
      ),
    ]) {
      test('untyped $label is not successful inference', () async {
        final http = SiwcProviderHttp([
          for (var i = 0; i < attempts; i++)
            SiwcProviderResponse(contentType: null)
              ..bytes.add(bytes)
              ..end(),
        ]);
        final events = await _provider(
          http,
          session,
        ).invoke(_request()).toList();
        _failed(events, ModelProviderFailureKind.malformedResponse);
        expect(http.urls.length, attempts);
      });
    }

    test('refusal and incomplete are not coerced to successful text', () async {
      final refusal = SiwcProviderResponse()
        ..send(_message('Declined.', refusal: true))
        ..complete();
      final incomplete = SiwcProviderResponse()
        ..send(_delta('Partial'))
        ..send({
          'type': 'response.incomplete',
          'response': {
            'status': 'incomplete',
            'incomplete_details': {'reason': 'max_output_tokens'},
          },
        });
      final http = SiwcProviderHttp([refusal, incomplete]);
      final provider = _provider(http, session);
      final first = await provider.invoke(_request()).toList();
      final rejected = _terminal(first, ModelProviderSettlement.refused);
      expect(first.length, 2);
      expect(first.first.output!.text, 'Declined.');
      expect(rejected.usage, isNull);
      expect(rejected.replayScope, isNull);
      expect(rejected.effectiveModel, isNull);
      final second = await provider.invoke(_request()).toList();
      final partial = _terminal(second, ModelProviderSettlement.incomplete);
      expect(second.length, 2);
      expect(second.first.observation!.textDelta, 'Partial');
      expect(
        partial.incompleteReason,
        ModelProviderIncompleteReason.outputLimit,
      );
      expect(partial.effectiveModel, isNull);
      expect(partial.replayScope, isNull);
      expect(http.urls.length, 2);
    });
  });

  _serviceFailureTests(() => session);
  _reliabilityTests(() => session);
  _reflectionTests(() => session);
  _rotationTests(() => session);
}

OpenAiModelProvider _provider(
  SiwcProviderHttp http,
  SiwcSession session, {
  DateTime Function()? now,
  Duration open = const Duration(seconds: 5),
  Duration idle = const Duration(seconds: 5),
  Duration retry = Duration.zero,
  Duration cleanup = const Duration(seconds: 5),
}) {
  final oauth = SiwcProviderAuthHttp();
  final auth = SiwcAuth(session, now: now ?? () => _now, http: oauth);
  addTearDown(auth.retire);
  addTearDown(() => expect(oauth.refreshes, 0));
  return _boundProvider(
    http,
    auth.bind(),
    open: open,
    idle: idle,
    retry: retry,
    cleanup: cleanup,
  );
}

OpenAiModelProvider _boundProvider(
  SiwcProviderHttp http,
  SiwcBindingSource binding, {
  Duration open = const Duration(seconds: 5),
  Duration idle = const Duration(seconds: 5),
  Duration retry = Duration.zero,
  Duration cleanup = const Duration(seconds: 5),
}) {
  final provider = OpenAiModelProvider.siwc(
    authorization: binding,
    httpClient: http,
    responseOpenTimeout: open,
    inactivityTimeout: idle,
    transportRetryDelay: retry,
    cleanupTimeout: cleanup,
  );
  addTearDown(provider.close);
  return provider;
}

final class _BindingSource implements SiwcBindingSource {
  _BindingSource(this.binding);
  SiwcAuthBinding binding;

  @override
  SiwcAuthBinding selectBinding() => binding;
}

SiwcProviderResponse _priorResponse() => SiwcProviderResponse()
  ..send(_native(encrypted: 'opaque-history'))
  ..send(_message('Prior answer.', id: 'msg-prior', phase: 'final_answer'))
  ..complete();

ModelProviderReplay _priorReplay(List<ModelProviderEvent> events) =>
    ModelProviderReplay(
      scope: events.last.terminal!.replayScope!,
      items: [
        for (final output in events.map((e) => e.output).nonNulls)
          ModelProviderReplayItem(
            inputIndex: 0,
            independent: output.kind == ModelProviderOutputKind.nativeItem,
            itemId: output.itemId,
            nativeMetadata: output.nativeMetadata,
          ),
      ],
    );

ModelProviderRequest _request({
  ModelProviderAffinity? affinity,
  ModelProviderReplay? prior,
  String model = _model,
}) => ModelProviderRequest(
  historicalReplay: prior == null ? const [] : [prior],
  model: model,
  instructions: 'Fixture.',
  input: [
    if (prior != null)
      ModelProviderInput(
        kind: ModelProviderInputKind.message,
        message: ModelProviderMessage(
          role: ModelProviderMessageRole.assistant,
          content: [
            ModelProviderContent(
              kind: ModelProviderContentKind.text,
              text: 'Prior answer.',
            ),
          ],
        ),
        toolProposal: null,
        toolOutcome: null,
        itemId: null,
        nativeMetadata: null,
      ),
    ModelProviderInput(
      kind: ModelProviderInputKind.message,
      message: ModelProviderMessage(
        role: ModelProviderMessageRole.user,
        content: [
          ModelProviderContent(
            kind: ModelProviderContentKind.text,
            text: 'Hello.',
          ),
        ],
      ),
      toolProposal: null,
      toolOutcome: null,
      itemId: null,
      nativeMetadata: null,
    ),
  ],
  tools: [
    ModelProviderTool(
      name: 'inspect',
      description: 'Describe a value.',
      argumentsSchema: {'type': 'object'},
    ),
  ],
  toolChoice: ModelProviderToolChoice.auto,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: const {},
  nativeState: null,
  affinity: affinity,
);

ModelProviderTerminal _terminal(
  List<ModelProviderEvent> events,
  ModelProviderSettlement settlement,
) {
  expect(events.where((e) => e.terminal != null).length, 1);
  expect(events.last.kind, ModelProviderEventKind.terminal);
  final terminal = events.last.terminal!;
  expect(terminal.settlement, settlement);
  if (settlement != ModelProviderSettlement.completed) {
    expect(terminal.replayScope, isNull);
  }
  return terminal;
}

ModelProviderFailure _failed(
  List<ModelProviderEvent> events,
  ModelProviderFailureKind kind, {
  int published = 0,
}) {
  expect(events.length, published + 1);
  final failure = _terminal(events, ModelProviderSettlement.failed).failure!;
  expect(failure.kind, kind);
  return failure;
}

Map<String, Object?> _delta(String text) => {
  'type': 'response.output_text.delta',
  'delta': text,
  'item_id': 'msg-test',
};

Map<String, Object?> _item(Map<String, Object?> item) => {
  'type': 'response.output_item.done',
  'item': item,
};

Map<String, Object?> _message(
  String text, {
  bool refusal = false,
  String? phase,
  String id = 'msg-test',
}) => _item({
  'type': 'message',
  'role': 'assistant',
  'id': id,
  'status': 'completed',
  'phase': ?phase,
  'content': [
    if (refusal)
      {'type': 'refusal', 'refusal': text}
    else
      {'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
  ],
});

SiwcProviderResponse _success() => SiwcProviderResponse()
  ..send(_message('Final.'))
  ..complete();

SiwcProviderResponse _measuredResponse() => SiwcProviderResponse()
  ..send(_message('Final.'))
  ..send({
    'type': 'response.completed',
    'response': {
      'status': 'completed',
      'usage': {'input_tokens': 42},
    },
  });

Map<String, Object?> _continuity(ModelProviderTerminal terminal) {
  final details =
      terminal.usage!.providerDetails['openai.requestContinuity.v1'] as Map;
  return details['local'] as Map<String, Object?>;
}

List<String> _private(SiwcSession session) => [
  ?session.accessToken,
  ?session.refreshToken,
  session.idToken,
  session.registration.hostId,
  session.registration.clientId,
  session.registration.subject,
  ?session.registration.email,
];

Future<void> _turn() => Future<void>(() {});

void _expectPosts(SiwcProviderHttp http, int count) {
  expect(http.urls.length, count);
  // On failure print neither an unexpected URL nor any bearer in its query.
  expect(http.urls.every((uri) => uri == _endpoint), isTrue);
}

void _serviceFailureTests(SiwcSession Function() selected) {
  group('SIWC admission and subscription failures', () {
    const cases = [
      (
        'subscription_sharing_user_not_eligible',
        403,
        ModelProviderFailureKind.permission,
      ),
      (
        'subscription_sharing_usage_limit_exceeded',
        429,
        ModelProviderFailureKind.rateLimited,
      ),
      (
        'subscription_sharing_usage_unavailable',
        503,
        ModelProviderFailureKind.unavailable,
      ),
      (
        'subscription_sharing_unsupported_capability',
        400,
        ModelProviderFailureKind.unsupportedRequest,
      ),
      (
        'subscription_sharing_route_not_supported',
        403,
        ModelProviderFailureKind.unsupportedRequest,
      ),
      (
        'subscription_sharing_invalid_user',
        401,
        ModelProviderFailureKind.authentication,
      ),
      (
        'chatpass_v2_scope_not_authorized',
        403,
        ModelProviderFailureKind.permission,
      ),
      (
        'chatpass_v2_invalid_authorization_context',
        403,
        ModelProviderFailureKind.permission,
      ),
      (
        'subscription_sharing_user_unavailable',
        503,
        ModelProviderFailureKind.unavailable,
      ),
    ];
    for (final channel in ['http', 'error', 'response.failed']) {
      test(
        '$channel preserves documented service codes without auth/transport retries',
        () async {
          for (final (code, status, kind) in cases) {
            final error = {'code': code, 'message': _remote, 'param': 'tools'};
            final response = switch (channel) {
              'http' => _jsonError(status, {'error': error}),
              'error' =>
                SiwcProviderResponse()..send({'type': 'error', ...error}),
              _ =>
                SiwcProviderResponse()..send({
                  'type': 'response.failed',
                  'response': {
                    'id': 'resp-test',
                    'status': 'failed',
                    'error': error,
                  },
                }),
            }..headers.set('x-request-id', 'req-test');
            final http = SiwcProviderHttp([response]);
            final events = await _provider(
              http,
              selected(),
            ).invoke(_request()).toList();
            final failure = _failed(events, kind);
            _safeTerminal(events.last.terminal!, [_remote]);
            expect(events.last.terminal!.requestId == 'req-test', isTrue);
            expect(failure.providerCode == code, isTrue, reason: code);
            expect(
              failure.providerDetails['status'],
              channel == 'http' ? status : 200,
            );
            expect(failure.providerDetails['param'] == 'tools', isTrue);
            expect(http.urls.length, 1);
            expect(http.urls.single == _endpoint, isTrue);
          }
        },
      );
    }

    test(
      'direct-admission prose and unknown remote codes remain untrusted',
      () async {
        for (final (status, kind) in [
          (401, ModelProviderFailureKind.authentication),
          (403, ModelProviderFailureKind.permission),
          (503, ModelProviderFailureKind.unavailable),
        ]) {
          for (final body in [
            {'detail': 'subscription_sharing_usage_limit_exceeded: $_remote'},
            {
              'error': {
                'type': _remote,
                'code': _remote,
                'param': _remote,
                'message': _remote,
              },
            },
          ]) {
            final http = SiwcProviderHttp([
              _jsonError(status, body)
                ..headers.set('x-oai-request-id', 'req-test'),
            ]);
            final events = await _provider(
              http,
              selected(),
            ).invoke(_request()).toList();
            final failure = _failed(events, kind);
            final terminal = events.single.terminal!;
            _safeTerminal(terminal, [
              _remote,
              'subscription_sharing_usage_limit_exceeded',
            ]);
            expect(terminal.requestId == 'req-test', isTrue);
            expect(failure.providerDetails['status'], status);
            expect(
              failure.providerDetails['bodyShape'] == body.keys.single,
              isTrue,
            );
            expect(http.urls.length, 1);
          }
        }
      },
    );

    test(
      'a stalled or oversized HTTP error retains the status without leaking or retrying',
      () async {
        for (final stall in [false, true]) {
          final deadline = _ProviderTimer();
          final response = SiwcProviderResponse(
            statusCode: 403,
            contentType: 'application/json',
          );
          final http = SiwcProviderHttp([response]);
          final session = selected();
          final work = deadline.run(
            () => _provider(
              http,
              session,
              open: deadline.delay,
            ).invoke(_request()).toList(),
          );
          await response.listening.future;
          response.bytes.add(
            utf8.encode('{"detail":"${session.idToken}$_remote'),
          );
          if (stall) {
            deadline.fire();
          } else {
            response.bytes.add(List.filled(16 * 1024 + 1, 65));
          }
          final events = await work;
          final failure = _failed(events, ModelProviderFailureKind.permission);
          expect(failure.providerDetails['responseBodyTruncated'], isTrue);
          expect(failure.providerDetails['status'], 403);
          _safeTerminal(events.single.terminal!, [
            ..._private(session),
            _remote,
          ]);
          await response.disposed.future;
          expect(http.urls.length, 1);
        }
      },
    );
  });
}

SiwcProviderResponse _jsonError(int status, Map<String, Object?> body) =>
    SiwcProviderResponse(statusCode: status, contentType: 'application/json')
      ..bytes.add(utf8.encode(jsonEncode(body)))
      ..end();

void _reliabilityTests(SiwcSession Function() selected) {
  group('SIWC shared stream lifecycle', () {
    for (final expire in [false, true]) {
      test(
        'pre-output reset ${expire ? 'renews before retry' : 'reuses fresh token'} without changing the request',
        () async {
          var now = _now;
          final first = SiwcProviderResponse();
          final http = SiwcProviderHttp([first, _success()]);
          final session = selected();
          final oauth = SiwcProviderAuthHttp(_replacement);
          final auth = SiwcAuth(session, now: () => now, http: oauth);
          addTearDown(auth.retire);
          final result = _boundProvider(
            http,
            auth.bind(),
          ).invoke(_request()).toList();
          await first.listening.future;
          first.send({'type': 'response.created'});
          if (expire) now = session.expiresAt!;
          first.bytes.addError(const SocketException(_remote));
          final events = await result;
          await first.disposed.future;
          _terminal(events, ModelProviderSettlement.completed);
          _expectPosts(http, 2);
          expect(oauth.refreshes, expire ? 1 : 0);
          expect(
            http.requests.first.body.toString() ==
                http.requests.last.body.toString(),
            isTrue,
          );
          expect(
            http.requests.first.headers.value('authorization') ==
                'Bearer ${session.accessToken}',
            isTrue,
          );
          expect(
            http.requests.last.headers.value('authorization') ==
                'Bearer ${expire ? _renewedAccess : session.accessToken}',
            isTrue,
          );
        },
      );
    }

    final items = {
      'observation': _delta('Published'),
      'text': _message('Published.'),
      'native': _item({
        'type': 'reasoning',
        'id': 'rs-test',
        'summary': [],
        'encrypted_content': 'opaque',
      }),
      'proposal': _call(),
    };
    for (final entry in items.entries) {
      test(
        'published ${entry.key} prevents retry on transport failure',
        () async {
          final response = SiwcProviderResponse()
            ..send(entry.value)
            ..bytes.addError(const HttpException(_remote));
          final http = SiwcProviderHttp([response, _success()]);
          final events = await _provider(
            http,
            selected(),
          ).invoke(_request()).toList();
          final failure = _failed(
            events,
            ModelProviderFailureKind.transport,
            published: 1,
          );
          expect(failure.providerDetails['outputPublished'], isTrue);
          expect(failure.providerDetails['transportRetryCount'], 0);
          expect(http.urls.length, 1);
        },
      );
    }

    test(
      'bounded connection wait aborts late acquisition before bearer submission',
      () async {
        final deadline = _ProviderTimer();
        final gate = Completer<void>();
        final http = SiwcProviderHttp([
          _success(),
          _success(),
        ], acquisition: gate.future);
        final result = deadline.run(
          () => _provider(
            http,
            selected(),
            open: deadline.delay,
          ).invoke(_request()).toList(),
        );
        await http.acquiring.future;
        deadline.fire();
        // Transport retries once. Wait for the second deadline rather than relying
        // on a wall-clock interval or the relative order of zero-duration timers.
        await deadline.next.future;
        deadline.fire();
        final failure = _failed(
          await result,
          ModelProviderFailureKind.transport,
        );
        expect(failure.providerCode, 'response_open_timeout');
        expect(http.urls.length, 2);
        gate.complete();
        for (final request in http.requests) {
          await request.aborted.future;
          expect(request.headers.fields.isEmpty, isTrue);
          expect(request.submitted, isFalse);
        }
      },
    );

    test(
      'partial bytes reset inactivity; pause suspends and resume rearms the watchdog',
      () async {
        final watchdog = _ProviderTimer();
        final response = SiwcProviderResponse();
        final http = SiwcProviderHttp([response]);
        final events = <ModelProviderEvent>[];
        final done = Completer<void>();
        final sub = watchdog.run(
          () => _provider(
            http,
            selected(),
            idle: watchdog.delay,
          ).invoke(_request()).listen(events.add, onDone: done.complete),
        );
        addTearDown(sub.cancel);
        await response.listening.future;
        final first = watchdog.timer!;
        response.bytes.add(utf8.encode(': partial'));
        expect(first.isActive, isFalse);
        expect(watchdog.timer!.isActive, isTrue);
        response.bytes.add(utf8.encode('\n\n'));
        response.send(_delta('Published.'));
        await _turn();
        expect(events.length, 1);
        sub.pause();
        expect(response.bytes.isPaused, isTrue);
        expect(watchdog.timer!.isActive, isFalse);
        watchdog.run(sub.resume);
        await _turn();
        expect(response.bytes.isPaused, isFalse);
        watchdog.fire();
        await done.future;
        final failure = _failed(
          events,
          ModelProviderFailureKind.transport,
          published: 1,
        );
        expect(failure.providerCode, 'sse_inactivity');
        expect(http.urls.length, 1);
        await response.disposed.future;
      },
    );

    for (final stage in ['streaming', 'cleanup', 'retry delay']) {
      test(
        'cancellation fences $stage without retrying or closing shared client',
        () async {
          final cleanup = Completer<void>();
          final retry = _ProviderTimer();
          final response = SiwcProviderResponse(
            cleanup: stage == 'cleanup' ? cleanup.future : null,
          );
          final http = SiwcProviderHttp([response, _success()]);
          final events = <ModelProviderEvent>[];
          final sub = retry.run(
            () => _provider(
              http,
              selected(),
              retry: retry.delay,
            ).invoke(_request()).listen(events.add),
          );
          await response.listening.future;
          if (stage != 'streaming') {
            response.bytes.addError(const SocketException('reset'));
            await response.disposed.future;
            if (stage == 'retry delay') await retry.next.future;
          }
          final cancelled = sub.cancel();
          cleanup.complete();
          await cancelled;
          await response.disposed.future;
          expect(retry.timer?.isActive ?? false, isFalse);
          response.send(_message('Stale.'));
          response.complete();
          await _turn();
          expect(events.length, 0);
          expect(http.urls.length, 1);
          expect(http.closes, 0);
        },
      );
    }
  });
}

/// Drive one injected provider duration explicitly, preserving normal timer
/// cancellation and leaving package:test deadlines and all other timers alone.
final class _ProviderTimer {
  final delay = const Duration(days: 1);
  Timer? timer;
  late void Function() _callback;
  Completer<void> next = Completer<void>();

  T run<T>(T Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        final handle = parent.createTimer(zone, duration, callback);
        if (duration == delay) {
          timer = handle;
          _callback = () => zone.run(callback);
          if (!next.isCompleted) next.complete();
        }
        return handle;
      },
    ),
  );

  void fire() {
    expect(timer?.isActive, isTrue);
    timer!.cancel();
    next = Completer<void>();
    _callback();
  }
}

void _reflectionTests(SiwcSession Function() selected) {
  group('SIWC reflected credentials and verified registration context', () {
    final channels = <String, Map<String, Object?> Function(String)>{
      'observation text': _delta,
      'observation identifier': (v) => {..._delta('Ordinary.'), 'item_id': v},
      'completed text': (v) => _message(v),
      'refusal': (v) => _message(v, refusal: true),
      'completed identifier': (v) => _message('Ordinary.', id: v),
      'message metadata': (v) => _message('Ordinary.', phase: v),
      'tool call identifier': (v) => _call(callId: v),
      'tool item identifier': (v) => _call(id: v),
      'tool name': (v) => _call(name: v),
      'tool namespace': (v) => _call(namespace: v),
      'tool argument key': (v) => _call(
        arguments: {
          'array': [
            {v: true},
          ],
        },
      ),
      'tool argument value': (v) => _call(
        arguments: {
          'array': [v],
        },
      ),
      'native encrypted content': (v) => _native(encrypted: v),
      'native summary and presentation': (v) => _native(summary: v),
      'native replay object key': (v) => _native(
        extra: {
          'nested': [
            {v: 'ordinary'},
          ],
        },
      ),
    };
    test(
      'routing reflections never become output, diagnostics or replay',
      () async {
        final http = SiwcProviderHttp([_success()]);
        final provider = _provider(http, selected());
        final request = _request(affinity: _affinity());
        await provider.invoke(request).last;
        final id = _sessionId(http.requests.single);
        final private = [
          id,
          id.toUpperCase(),
          id.replaceAll('-', ''),
          id.replaceAll('-', '').toUpperCase(),
        ];
        final lines = <String>[];
        Future<List<ModelProviderEvent>> send(
          SiwcProviderResponse response,
        ) async {
          http.responses.add(response);
          final events = await runZoned(
            () => provider.invoke(request).toList(),
            zoneSpecification: ZoneSpecification(
              print: (_, _, _, text) => lines.add(text),
            ),
          );
          _expectPosts(http, http.responses.length);
          expect(_sessionId(http.requests.last) == id, isTrue);
          _safeTerminal(events.last.terminal!, private);
          return events;
        }

        for (final reflected in private) {
          for (final channel in channels.values) {
            final events = await send(
              SiwcProviderResponse()
                ..send(channel('prefix-$reflected-suffix'))
                ..complete(),
            );
            _failed(events, ModelProviderFailureKind.malformedResponse);
          }
          final split = await send(
            SiwcProviderResponse()
              ..send(_delta(reflected.substring(0, 10)))
              ..send(_delta(reflected.substring(10)))
              ..complete(),
          );
          _failed(
            split,
            ModelProviderFailureKind.malformedResponse,
            published: 1,
          );
          final error = {
            'code': reflected,
            'message': reflected,
            'param': reflected,
          };
          final rejected = await send(
            _jsonError(400, {'error': error})
              ..headers.set('x-request-id', 'req-$reflected'),
          );
          _failed(rejected, ModelProviderFailureKind.invalidRequest);
          final failed = await send(
            SiwcProviderResponse()..send({
              'type': 'response.failed',
              'response': {'error': error},
            }),
          );
          _failed(failed, ModelProviderFailureKind.providerFailure);
          const ordinary = 'Ticket 29055fd3-e9eb-4d8a-b5cf-0637db762af6';
          final success = await send(
            SiwcProviderResponse()
              ..headers.set('x-oai-request-id', 'req-$reflected')
              ..send(_message(ordinary))
              ..send({
                'type': 'response.completed',
                'response': {
                  'prompt_cache_key': id,
                  'id': 'resp-$reflected',
                  'model': 'model-$reflected',
                  'usage': {'input_tokens': 42},
                },
              }),
          );
          final terminal = _terminal(
            success,
            ModelProviderSettlement.completed,
          );
          expect(success.first.output?.text == ordinary, isTrue);
          expect(
            terminal.requestId == null &&
                terminal.responseId == null &&
                terminal.effectiveModel == null,
            isTrue,
          );
          expect(_continuity(terminal)['sessionIdHeaderSent'], isTrue);
        }
        expect(private.any(lines.join().contains), isFalse);
      },
    );

    for (final channel in channels.entries) {
      test(
        '${channel.key} cannot publish, log or silently rewrite a reflected value',
        () async {
          final session = selected();
          final private = _private(session);
          for (var index = 0; index < private.length; index++) {
            final response = SiwcProviderResponse()
              ..send(channel.value('prefix-${private[index]}-suffix'))
              ..complete();
            final http = SiwcProviderHttp([response]);
            final lines = <String>[];
            final events = await runZoned(
              () => _provider(http, session).invoke(_request()).toList(),
              zoneSpecification: ZoneSpecification(
                print: (_, _, _, text) => lines.add(text),
              ),
            );
            expect(
              events.length,
              1,
              reason: '${channel.key}, private field $index',
            );
            final terminal = _terminal(events, ModelProviderSettlement.failed);
            _safeTerminal(terminal, private);
            expect(
              private.any((value) => lines.any((line) => line.contains(value))),
              isFalse,
            );
            expect(http.urls.length, 1);
          }
        },
      );
    }

    test(
      'a bearer fragmented across adjacent deltas is not reconstructed downstream',
      () async {
        final session = selected();
        final bearer = session.accessToken!;
        final split = bearer.length ~/ 2;
        final response = SiwcProviderResponse()
          ..send(_delta('Ordinary. '))
          ..send(_delta('prefix ${bearer.substring(0, split)}'))
          ..send(_delta('${bearer.substring(split)} suffix'))
          ..complete();
        final http = SiwcProviderHttp([response]);
        final events = await _provider(
          http,
          session,
        ).invoke(_request()).toList();
        final terminal = _terminal(events, ModelProviderSettlement.failed);
        _safeTerminal(terminal, _private(session));
        final observations = events
            .map((e) => e.observation?.textDelta ?? '')
            .join();
        expect(observations.startsWith('Ordinary. '), isTrue);
        expect(observations.contains(bearer), isFalse);
        expect(http.urls.length, 1);
      },
    );

    test(
      'reflected header and terminal IDs never substitute a model or leak secrets',
      () async {
        final session = selected();
        for (final secret in _private(session)) {
          final reflected = 'reflect-$secret';
          final response = SiwcProviderResponse()
            ..headers.set('x-request-id', reflected)
            ..send(_message('Ordinary.'))
            ..send({
              'type': 'response.completed',
              'response': {
                'id': reflected,
                'model': reflected,
                'status': 'completed',
              },
            });
          final http = SiwcProviderHttp([response]);
          final events = await _provider(
            http,
            session,
          ).invoke(_request()).toList();
          final terminal = _terminal(events, ModelProviderSettlement.completed);
          _safeTerminal(terminal, _private(session));
          expect(terminal.effectiveModel == null, isTrue);
          expect(terminal.responseId == null, isTrue);
          expect(terminal.requestId == null, isTrue);
          expect(http.urls.length, 1);
        }
      },
    );

    test(
      'absent or syntactically invalid model identity is not inferred',
      () async {
        for (final model in [null, '', 'not an id', 'bad\nmodel', 7]) {
          final response = SiwcProviderResponse()
            ..send(_message('Ordinary.'))
            ..send({
              'type': 'response.completed',
              'response': {'id': 'resp', 'model': ?model},
            });
          final http = SiwcProviderHttp([response]);
          final terminal = _terminal(
            await _provider(http, selected()).invoke(_request()).toList(),
            ModelProviderSettlement.completed,
          );
          expect(terminal.effectiveModel, isNull);
        }
      },
    );

    test(
      'error fields, usage, stop reasons, IDs and transport errors never disclose private diagnostics',
      () async {
        final session = selected();
        final private = _private(session);
        for (final secret in private) {
          final reflected = 'prefix-$secret-suffix';
          final error = {
            'code': reflected,
            'message': reflected,
            'param': reflected,
            'type': reflected,
          };
          final responses = [
            (
              _jsonError(401, {'error': error, 'detail': reflected})
                ..headers.set('retry-after', reflected),
              ModelProviderSettlement.failed,
            ),
            (
              SiwcProviderResponse()..send({'type': 'error', 'error': error}),
              ModelProviderSettlement.failed,
            ),
            (
              SiwcProviderResponse()..send({
                'type': 'response.failed',
                'response': {
                  'id': reflected,
                  'model': reflected,
                  'error': error,
                },
              }),
              ModelProviderSettlement.failed,
            ),
            (
              SiwcProviderResponse()..send({
                'type': 'response.incomplete',
                'response': {
                  'id': reflected,
                  'model': reflected,
                  'incomplete_details': {'reason': reflected},
                  'usage': {reflected: reflected},
                },
              }),
              ModelProviderSettlement.incomplete,
            ),
            (
              SiwcProviderResponse()
                ..bytes.addError(HandshakeException(reflected)),
              ModelProviderSettlement.failed,
            ),
            (
              SiwcProviderResponse()..send({'type': reflected}),
              ModelProviderSettlement.failed,
            ),
          ];
          for (final (response, expected) in responses) {
            response.headers.set('x-oai-request-id', reflected);
            final http = SiwcProviderHttp([response]);
            final events = await _provider(
              http,
              session,
            ).invoke(_request()).toList();
            expect(events.length, 1);
            _safeTerminal(_terminal(events, expected), private);
            expect(http.urls.length, 1);
          }
        }
      },
    );
  });
}

void _rotationTests(SiwcSession Function() selected) {
  test(
    'a stale admission 401 does not rotate or invalidate the new bearer',
    () async {
      final initial = selected();
      var now = _now;
      final oauth = SiwcProviderAuthHttp(_replacement);
      final auth = SiwcAuth(initial, now: () => now, http: oauth);
      addTearDown(auth.retire);
      final rejection = SiwcProviderResponse(
        statusCode: 401,
        contentType: 'application/json',
      );
      final http = SiwcProviderHttp([rejection, _success(), _success()]);
      final provider = _boundProvider(http, auth.bind());
      final rejected = provider.invoke(_request()).toList();
      await rejection.listening.future;
      now = initial.expiresAt!.subtract(const Duration(seconds: 1));
      _terminal(
        await provider.invoke(_request()).toList(),
        ModelProviderSettlement.completed,
      );
      // No evidence that refreshing would fix this direct-admission rejection.
      rejection.bytes.add(
        utf8.encode(
          jsonEncode({'detail': '${initial.accessToken} $_renewedAccess'}),
        ),
      );
      rejection.end();
      final events = await rejected;
      final failure = _failed(events, ModelProviderFailureKind.authentication);
      _safeTerminal(events.single.terminal!, [
        ..._private(initial),
        _renewedAccess,
        _renewedRefresh,
      ]);
      expect(failure.providerDetails['httpAttemptCount'], 1);
      _terminal(
        await provider.invoke(_request()).toList(),
        ModelProviderSettlement.completed,
      );
      expect(oauth.refreshes, 1);
      _expectPosts(http, 3);
      expect(
        http.requests.first.headers.value('authorization') ==
            'Bearer ${initial.accessToken}',
        isTrue,
      );
      expect(
        http.requests
            .skip(1)
            .every(
              (r) =>
                  r.headers.value('authorization') == 'Bearer $_renewedAccess',
            ),
        isTrue,
      );
    },
  );

  test(
    'loss of plan permission during renewal blocks inference and fallback',
    () async {
      final initial = selected();
      final oauth = SiwcProviderAuthHttp(
        () => {..._replacement(), 'scope': 'openid offline_access'},
      );
      final auth = SiwcAuth(
        initial,
        now: () => initial.expiresAt!,
        http: oauth,
      );
      addTearDown(auth.retire);
      final http = SiwcProviderHttp([]);
      final provider = _boundProvider(http, auth.bind());
      for (var i = 0; i < 2; i++) {
        _failed(
          await provider.invoke(_request()).toList(),
          ModelProviderFailureKind.permission,
        );
      }
      expect(oauth.refreshes, 1);
      _expectPosts(http, 0);
    },
  );

  for (final reflectTerminal in [false, true]) {
    test(
      'rotation keeps both attempts\' ${reflectTerminal ? 'terminal' : 'output'} reflection guards',
      () async {
        final initial = selected();
        var now = _now;
        final oauth = SiwcProviderAuthHttp(_replacement);
        final auth = SiwcAuth(initial, now: () => now, http: oauth);
        addTearDown(auth.retire);
        final old = SiwcProviderResponse();
        final renewed = SiwcProviderResponse();
        final http = SiwcProviderHttp([old, renewed]);
        final provider = _boundProvider(http, auth.bind());
        final first = provider.invoke(_request()).toList();
        await old.listening.future;
        now = initial.expiresAt!;
        final second = provider.invoke(_request()).toList();
        await renewed.listening.future;
        expect(oauth.refreshes, 1);
        final private = [..._private(initial), _renewedAccess, _renewedRefresh];
        for (final (response, result, access, refresh) in [
          (old, first, initial.accessToken!, initial.refreshToken!),
          (renewed, second, _renewedAccess, _renewedRefresh),
        ]) {
          if (reflectTerminal) {
            response.send(_message('Ordinary.'));
            response.send({
              'type': 'response.completed',
              'response': {
                'id': refresh,
                'model': access,
                'status': 'completed',
              },
            });
            final t = _terminal(
              await result,
              ModelProviderSettlement.completed,
            );
            _safeTerminal(t, private);
            expect(t.responseId == null && t.effectiveModel == null, isTrue);
          } else {
            response.send(
              _call(
                arguments: {
                  'private': [access, refresh],
                },
              ),
            );
            final events = await result;
            _failed(events, ModelProviderFailureKind.malformedResponse);
            _safeTerminal(events.single.terminal!, private);
          }
        }
        _expectPosts(http, 2);
      },
    );
  }
}

Map<String, Object?> _call({
  String callId = 'call-test',
  String name = 'inspect',
  String id = 'fc-test',
  String namespace = 'adele',
  Map<String, Object?> arguments = const {},
}) => _item({
  'type': 'function_call',
  'status': 'completed',
  'id': id,
  'namespace': namespace,
  'name': name,
  'call_id': callId,
  'arguments': jsonEncode(arguments),
});

Map<String, Object?> _native({
  String encrypted = 'opaque',
  String summary = 'Visible.',
  Map<String, Object?> extra = const {},
}) => _item({
  'type': 'reasoning',
  'id': 'rs-test',
  'encrypted_content': encrypted,
  'summary': [
    {'type': 'summary_text', 'text': summary},
  ],
  ...extra,
});

// Match only booleans outside this boundary. Never hand the test runner a raw
// terminal string, native payload, token, or remote error when asserting safety.
void _safeTerminal(ModelProviderTerminal t, List<String> private) {
  final evidence = jsonEncode([
    t.failure?.providerCode,
    t.failure?.providerMessage,
    t.failure?.providerDetails,
    t.requestId,
    t.responseId,
    t.effectiveModel,
    t.replayScope,
    t.providerStopReason,
    t.usage?.providerDetails,
    for (final envelope in [t.nativeState, t.affinityState].nonNulls)
      [envelope.kind, envelope.compatibility, envelope.data],
  ]);
  expect(private.any(evidence.contains), isFalse);
}
