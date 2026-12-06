import 'dart:async';
import 'dart:convert';

import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import '../bin/src/siwc_text_validation.dart';
import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

const _sol = 'gpt-6.2-sol';
const _replacement = 'rotated-bearer-example';
const _rotation = 'rotated-renewable-example';
const _answer = 'PRIVATE-ANSWER';

void main() {
  final start = DateTime.utc(2030);
  late SiwcSession session;
  late SiwcAuth auth;
  late SiwcTextValidation proof;
  late _OAuth oauth;
  late _Catalog catalog;
  late SiwcProviderHttp inference;
  late SiwcProviderResponse response;
  late DateTime now;
  late List<String> log;
  late List<_GateTimer> timers;

  setUpAll(() async => session = await SiwcTestTokens().session(now: start));
  setUp(() {
    now = start;
    oauth = _OAuth(session);
    auth = SiwcAuth(session, http: oauth, now: () => now);
    catalog = _Catalog();
    proof = SiwcTextValidation(catalogHttp: catalog);
    response = SiwcProviderResponse();
    inference = SiwcProviderHttp([response]);
    log = [];
    timers = [];
  });

  Future<void> run({
    String? model,
    bool requireRenewal = true,
    Duration maxWait = const Duration(minutes: 65),
  }) => runZoned(
    () => proof.run(
      auth,
      session,
      requireRenewal: requireRenewal,
      now: () => now,
      onDiagnostic: log.add,
      model: model,
      httpClient: inference,
      maxWait: maxWait,
    ),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        // Gate only the CLI's wait and whole-operation deadline. Provider and
        // OAuth work are real code exercised against controlled, socket-free peers.
        if (duration == auth.renewalAt?.difference(start) ||
            duration == const Duration(minutes: 3)) {
          final timer = _GateTimer(() => zone.run(callback));
          timers.add(timer);
          return timer;
        }
        return parent.createTimer(zone, duration, callback);
      },
    ),
  );

  void publish() => oauth.reply.complete({
    'token_type': 'Bearer',
    'access_token': _replacement,
    'refresh_token': _rotation,
    'expires_in': 3600,
  });

  void complete({String? text = _answer, String? model = 'service-fixture'}) {
    response.send({'type': 'response.output_text.delta', 'delta': 'partial'});
    if (text != null) {
      response.send({
        'type': 'response.output_item.done',
        'output_index': 0,
        'item': {
          'type': 'message',
          'id': 'msg-fixture',
          'role': 'assistant',
          'status': 'completed',
          'content': [
            {'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
          ],
        },
      });
    }
    response.send({
      'type': 'response.completed',
      'response': {
        'id': 'resp-fixture',
        'status': 'completed',
        'model': ?model,
      },
    });
    response.end();
  }

  test(
    'catalog proof reports projected metadata, byte counts and completed provider evidence without rotating',
    () async {
      catalog.expectedBearer = session.accessToken!;
      final outcome = run(requireRenewal: false);
      await response.listening.future;
      expect(oauth.count, 0);
      expect(catalog.count, 1);
      expect(inference.urls, [
        Uri.parse('https://api.openai.com/v1/responses'),
      ]);
      final sent = inference.requests.single;
      expect(
        sent.headers.value('Authorization') == 'Bearer ${session.accessToken}',
        isTrue,
      );
      expect(jsonDecode(sent.body.toString())['model'], _sol);
      complete();
      await outcome;
      expect(
        log,
        contains(contains('visible=2 known-efforts=1 unknown-efforts=1')),
      );
      expect(
        log,
        contains(
          contains(
            'model=$_sol display-name="Fixture Sol" explicit-efforts=low,medium,high,xhigh,max',
          ),
        ),
      );
      expect(
        log,
        contains(
          contains(
            'model=other-visible display-name=null explicit-efforts=unknown',
          ),
        ),
      );
      expect(
        log,
        contains(
          contains(
            'active-sample utf8-bytes access=${session.accessToken!.length}',
          ),
        ),
      );
      expect(
        log.last,
        'Catalog validation: stage=inference condition=completed service-reported=service-fixture',
      );
      expect(
        log.any((s) => session.containsPrivateValue(s) || s.contains(_answer)),
        false,
      );
      expect(timers.every((t) => !t.isActive), isTrue);
      expect(await auth.signOut(), SiwcRevocation.confirmed);
      expect(oauth.revokedInitial, isTrue);
    },
  );

  test(
    'catalog proof rejects a model not advertised before inference',
    () async {
      catalog.expectedBearer = session.accessToken!;
      await expectLater(
        run(requireRenewal: false, model: 'not-listed'),
        throwsA(SiwcFailure.unsupported),
      );
      expect(catalog.count, 1);
      expect(inference.urls, isEmpty);
      expect(oauth.count, 0);
    },
  );

  test(
    'waits for actual due date, rotates, uses published bearer, and revokes latest',
    () async {
      final outcome = run();
      expect(timers.single.isActive, isTrue);
      expect(oauth.count, 0);
      now = auth.renewalAt!;
      timers.single.fire();
      await oauth.started.future;
      expect(catalog.count, 0);
      expect(inference.urls, isEmpty);
      final before = auth.revision;
      publish();
      await response.listening.future;
      expect(auth.revision, greaterThan(before));
      expect(inference.urls, [
        Uri.parse('https://api.openai.com/v1/responses'),
      ]);
      final sent = inference.requests.single;
      expect(
        sent.headers.value('Authorization') == 'Bearer $_replacement',
        isTrue,
      );
      final body = jsonDecode(sent.body.toString()) as Map<String, Object?>;
      expect(body['model'], _sol);
      expect(body['stream'], true);
      expect(body['store'], false);
      expect(body['tools'], isEmpty);
      complete();
      await outcome;
      expect(oauth.count, 1);
      expect(catalog.count, 1);
      expect(
        log.last ==
            'Renewal validation: stage=inference condition=completed service-reported=service-fixture',
        isTrue,
      );
      expect(timers.every((t) => !t.isActive), isTrue);
      expect(await auth.signOut(), SiwcRevocation.confirmed);
      expect(oauth.revokedLatest, true);
      for (final value in [
        _answer,
        session.accessToken!,
        session.refreshToken!,
        session.idToken,
        session.registration.subject,
        session.registration.hostId,
        session.registration.clientId,
        _replacement,
        _rotation,
      ]) {
        expect(log.any((s) => s.contains(value)), isFalse);
      }
    },
  );

  test(
    'interruption cancels window timer; no late renewal, catalog or inference',
    () async {
      final outcome = expectLater(run(), throwsA(SiwcFailure.cancelled));
      final wake = timers.single;
      proof.cancel();
      await outcome;
      expect(wake.isActive, false);
      now = auth.renewalAt!;
      wake.fire();
      expect(oauth.count, 0);
      expect(catalog.count, 0);
      expect(inference.urls, isEmpty);
    },
  );

  test(
    'aborts a window beyond the cap without scheduling a timer or early refresh',
    () async {
      await expectLater(
        run(maxWait: const Duration(minutes: 1)),
        throwsA(SiwcFailure.deadline),
      );
      expect(timers, isEmpty);
      expect(oauth.count, 0);
    },
  );

  test(
    'deadline interrupts consumer but sign-out settles and cleans up in-flight rotation',
    () async {
      now = auth.renewalAt!;
      final outcome = expectLater(run(), throwsA(SiwcFailure.deadline));
      await oauth.started.future;
      timers.single.fire();
      await outcome;
      final cleanup = auth.signOut();
      publish();
      expect(await cleanup, SiwcRevocation.confirmed);
      expect(oauth.revokedLatest, true);
      expect(catalog.count, 0);
      expect(inference.urls, isEmpty);
    },
  );

  test(
    'too early and unchanged revision is not a successful renewal',
    () async {
      now = auth.renewalAt!;
      final outcome = expectLater(run(), throwsA(SiwcFailure.incomplete));
      await oauth.started.future;
      oauth.reply.completeError(SiwcFailure.refreshTooEarly);
      await outcome;
      expect(oauth.count, 1);
      expect(catalog.count, 0);
      expect(inference.urls, isEmpty);
    },
  );

  for (final (description, text, model) in [
    ('delta only', null, 'service-fixture'),
    ('blank answer', '   ', 'service-fixture'),
    ('no service model', _answer, null),
    ('reflected new credential', _answer, _replacement),
    ('reflected old credential', _answer, 'access-example'),
  ]) {
    test('does not count $description as a completed proof', () async {
      now = auth.renewalAt!;
      final outcome = expectLater(run(), throwsA(isA<SiwcFailure>()));
      await oauth.started.future;
      publish();
      await response.listening.future;
      complete(text: text, model: model);
      await outcome;
      expect(inference.urls.length, 1);
      expect(
        log.any(
          (s) =>
              s.contains('service-reported=') ||
              s.contains(_replacement) ||
              s.contains(session.accessToken!),
        ),
        false,
      );
      expect(timers.every((t) => !t.isActive), isTrue);
    });
  }

  test(
    'service rejects requested visible model: no re-selection, rotation or retry',
    () async {
      now = auth.renewalAt!;
      response = SiwcProviderResponse(
        statusCode: 429,
        contentType: 'application/json',
      );
      inference = SiwcProviderHttp([response]);
      final outcome = expectLater(
        run(model: 'other-visible'),
        throwsA(SiwcFailure.rateLimited),
      );
      await oauth.started.future;
      publish();
      await response.listening.future;
      response.bytes.add(
        utf8.encode(
          '{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}',
        ),
      );
      response.end();
      await outcome;
      expect(oauth.count, 1);
      expect(catalog.count, 1);
      expect(inference.urls.length, 1);
      expect(
        jsonDecode(inference.requests.single.body.toString())['model'],
        'other-visible',
      );
    },
  );
}

final class _GateTimer implements Timer {
  _GateTimer(this._callback);
  final void Function() _callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;
  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    _callback();
  }

  @override
  void cancel() => isActive = false;
}

final class _OAuth implements SiwcHttp {
  _OAuth(this.initial);
  final SiwcSession initial;
  final started = Completer<void>();
  final reply = Completer<Map<String, dynamic>>();
  var count = 0, revokedLatest = false, revokedInitial = false;
  @override
  Future<Map<String, dynamic>> refresh(String refreshToken, String clientId) {
    count++;
    expect(
      refreshToken == initial.refreshToken &&
          clientId == initial.registration.clientId,
      true,
    );
    started.complete();
    return reply.future;
  }

  @override
  Future<void> revoke(String refreshToken, String clientId) async {
    revokedLatest =
        refreshToken == _rotation && clientId == initial.registration.clientId;
    revokedInitial =
        refreshToken == initial.refreshToken &&
        clientId == initial.registration.clientId;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Catalog implements SiwcHttp {
  var count = 0;
  var expectedBearer = _replacement;
  @override
  Future<Map<String, dynamic>> getModels(
    String Function() authorize, {
    required Future<void> Function() validate,
    required Future<void> cancelled,
  }) async {
    await validate();
    count++;
    expect(authorize() == expectedBearer, true);
    return {
      'models': [
        {'slug': 'other-visible', 'visibility': 'list'},
        {'slug': _sol, 'visibility': 'list', 'display_name': 'Fixture Sol'},
      ],
    };
  }

  @override
  void close() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
