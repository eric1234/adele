import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import '../bin/openai_siwc_development.dart'
    show
        SiwcDevelopmentMode,
        closeSiwcDevelopmentSession,
        siwcDevelopmentOptions;
import '../bin/src/siwc_cache_comparison.dart';
import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

const _model = 'gpt-6.3-astra';
const _id = 'resp_synthetic_reference';
const _private = 'untrusted-output';
const _message = {
  'type': 'message',
  'role': 'assistant',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': _private},
  ],
};
const _usage = {'input_tokens': 2250, 'output_tokens': 20};
String _event(String type, Map<String, Object?> data) =>
    'data: ${jsonEncode({'type': type, ...data})}\n\n';
String _done([Map<String, Object?> extra = const {}]) =>
    _event('response.completed', {
      'response': {
        'id': _id,
        'status': 'completed',
        'model': _model,
        'usage': _usage,
        'output': [_message],
        ...extra,
      },
    });

void main() {
  final now = DateTime.utc(2026, 12, 1);
  late SiwcSession session;
  setUpAll(() async => session = await SiwcTestTokens().session(now: now));

  test('one explicit mode, no model, reference or option overrides', () {
    expect(siwcDevelopmentOptions(['live', '--cache-comparison']), (
      mode: SiwcDevelopmentMode.cacheComparison,
      model: null,
    ));
    const variant = ['live', '--cache-comparison', '--session-id-header'];
    expect(siwcDevelopmentOptions(variant), (
      mode: SiwcDevelopmentMode.cacheSessionIdHeader,
      model: null,
    ));
    for (final args in [
      ['live', '--session-id-header'],
      ['live', '--session-id-header', '--cache-comparison'],
      ['live', '--cache-comparison', '--session-id-header=value'],
      [...variant, 'value'],
      [...variant, '--session-id-header'],
      [...variant, '--model', _model],
      [...variant, '--returning'],
      ['--cache-comparison'],
      ['live', '--cache-comparison', '--model', _model],
      ['live', '--cache-comparison', _id],
      ['live', '--cache-comparison', '--returning'],
    ]) {
      expect(siwcDevelopmentOptions(args), isNull);
    }
  });

  late HttpServer server;
  late SiwcHttp http;
  late SiwcProviderAuthHttp oauth;
  late SiwcAuth owner;
  late Completer<void> stop;
  late Completer<void Function()> paused;
  late Timer pauseTimer;
  late DateTime clock;
  late List<String> reports, posts;
  late List<String> headerValues;
  late List<Set<String>> postHeaders;
  late bool expectHeader;
  late int discoveries;
  late String visibility;
  late void Function(int, HttpResponse) reply;
  setUp(() async {
    stop = Completer<void>();
    paused = Completer<void Function()>();
    reports = [];
    posts = [];
    headerValues = [];
    postHeaders = [];
    expectHeader = false;
    discoveries = 0;
    visibility = 'list';
    clock = now;
    oauth = SiwcProviderAuthHttp();
    owner = SiwcAuth(session, http: oauth, now: () => clock);
    addTearDown(owner.retire);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    http = SiwcHttp.forTesting((uri) {
      expect(uri.origin == Uri.parse(siwcResource).origin, isTrue);
      return uri.replace(scheme: 'http', host: '127.0.0.1', port: server.port);
    });
    addTearDown(http.close);
    reply = (_, res) => res.write(_done());
    server.listen((req) async {
      expect(
        req.headers.value('authorization') == 'Bearer ${session.accessToken}',
        isTrue,
      );
      final res = req.response;
      expect(req.headers['session-id'] == null, isTrue);
      final values = req.headers['session_id'];
      if (expectHeader && req.method == 'POST') {
        expect(values?.length, 1);
        final value = values!.single;
        expect(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ).hasMatch(value),
          isTrue,
        );
        headerValues.add(value);
      } else {
        expect(values == null, isTrue);
      }
      if (req.method == 'GET') {
        discoveries++;
        expect(req.uri.path, '/v1/models');
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'models': [
              {'visibility': 'list', 'slug': 'another-model'},
              {'visibility': visibility, 'slug': _model},
            ],
          }),
        );
      } else {
        expect(req.method, 'POST');
        expect(req.uri.path, '/v1/responses');
        expect(req.headers.value('accept'), 'text/event-stream');
        final names = <String>{};
        req.headers.forEach((name, _) => names.add(name));
        postHeaders.add(names);
        posts.add(await utf8.decoder.bind(req).join());
        expect(headerValues.any(posts.last.contains), isFalse);
        expect(posts.length, lessThanOrEqualTo(2));
        res.headers.contentType = ContentType('text', 'event-stream');
        reply(posts.length, res);
      }
      await res.close();
    });
  });

  Future<void> run({
    bool consent = true,
    bool hold = false,
    void Function()? afterFirst,
  }) => runSiwcCacheComparison(
    http,
    owner.bind(),
    session,
    sessionIdHeader: expectHeader,
    confirm: (phrase) async {
      expect(phrase, 'Run cache comparison');
      expect(discoveries, 0);
      return consent;
    },
    cancelled: stop.future,
    startTimer: (delay, release) {
      expect(delay, const Duration(seconds: 15));
      expect(posts.length, 1);
      expect(reports.length, 1);
      paused.complete(release);
      return pauseTimer = Timer(hold ? delay : Duration.zero, release);
    },
    onDiagnostic: (line) {
      expect(session.containsPrivateValue(line), isFalse);
      expect(headerValues.any(line.contains), isFalse);
      expect(line.contains('mode=siwc_session_id_header'), expectHeader);
      expect(
        [_id, _private, 'Day 1:', 'boat', 'opaque'].any(line.contains),
        isFalse,
      );
      reports.add(line);
      if (reports.length == 1) afterFirst?.call();
    },
  );

  test(
    'only the two POSTs share a UUID; independent pairs rotate it',
    () async {
      await run();
      final control = List.of(posts);
      final headers = List.of(postHeaders);
      expectHeader = true;
      for (var pair = 0; pair < 2; pair++) {
        discoveries = 0;
        paused = Completer<void Function()>();
        reports.clear();
        posts.clear();
        postHeaders.clear();
        await run();
        expect(discoveries, 1);
        expect(posts.length, 2);
        for (var i = 0; i < 2; i++) {
          expect(posts[i] == control[i], isTrue);
          expect(postHeaders[i], {...headers[i], 'session_id'});
        }
        expect(headerValues[2 * pair] == headerValues[2 * pair + 1], isTrue);
      }
      expect(headerValues.first == headerValues.last, isFalse);
      expect(oauth.refreshes, 0);
    },
  );

  test('declining the header variant skips discovery and inference', () async {
    expectHeader = true;
    await run(consent: false);
    expect(discoveries, 0);
    expect(posts, isEmpty);
  });

  for (final kind in ['matches_header', 'different', 'absent', 'invalid']) {
    for (final reads in [0, 2179, null]) {
      test('top-level key $kind independent of reads $reads', () async {
        expectHeader = true;
        reply = (n, res) {
          final value = headerValues.last;
          res.write(
            _done({
              if (kind != 'absent' || n == 2)
                'prompt_cache_key': switch (kind) {
                  'matches_header' => value,
                  'different' => _private,
                  'invalid' => n == 1 ? '' : 'x' * 257,
                  _ => null,
                },
              'usage': {
                ..._usage,
                'input_tokens_details': {
                  'cached_tokens': ?reads,
                  'cache_write_tokens': 0,
                },
              },
              'prompt_cache_diagnostics': {
                'type': 'unavailable',
                'prompt_cache_key': value,
              },
            }),
          );
        };
        await run();
        expect(reports.length, 2);
        for (final line in reports) {
          expect(line, contains('cached=${reads ?? 'unknown'} writes=0'));
          expect(line, endsWith('diagnostic=unavailable returned_key=$kind'));
        }
      });
    }
  }

  test(
    'non-string and whitespace keys are invalid but do not gate repeat',
    () async {
      expectHeader = true;
      reply = (n, res) => res.write(
        _done({
          'prompt_cache_key': n == 1
              ? {'nested': headerValues.last}
              : ' ${headerValues.last}',
        }),
      );
      await run();
      expect(posts.length, 2);
      expect(
        reports.every((line) => line.endsWith('returned_key=invalid')),
        isTrue,
      );
    },
  );

  for (final compact in [false, true]) {
    test(
      'reflected header in baseline ID stops before pause (compact=$compact)',
      () async {
        expectHeader = true;
        reply = (_, res) {
          final value = headerValues.single;
          res.write(
            _done({
              'id':
                  'resp_${compact ? value.replaceAll('-', '').toUpperCase() : value}',
              'prompt_cache_key': value,
              'prompt_cache_diagnostics': {
                'type': 'cache_miss',
                'reason': value,
              },
            }),
          );
        };
        await expectLater(run(), throwsA(SiwcFailure.malformedResponse));
        expect(posts.length, 1);
        expect(paused.isCompleted, isFalse);
        expect(reports.single, endsWith('returned_key=matches_header'));
      },
    );
  }

  for (final attempt in [1, 2]) {
    test('header rejection on attempt $attempt never falls back', () async {
      expectHeader = true;
      reply = (n, res) {
        if (n != attempt) return res.write(_done());
        res.statusCode = 400;
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'error': {'param': 'session_id', 'message': headerValues.last},
          }),
        );
      };
      await expectLater(run(), throwsA(SiwcFailure.unsupported));
      expect(posts.length, attempt);
      expect(reports.last, contains('status=request_rejected'));
      expect(reports.last, isNot(contains('returned_key=')));
    });
  }

  for (final failure in [
    SiwcFailure.cancelled,
    SiwcFailure.credentialRejected,
    SiwcFailure.sessionChanged,
  ]) {
    test('header pause stops on ${failure.name}', () async {
      expectHeader = true;
      final pair = run(hold: true);
      final release = await paused.future;
      if (failure == SiwcFailure.cancelled) {
        stop.complete();
      } else {
        if (failure == SiwcFailure.credentialRejected) {
          clock = session.expiresAt!;
        } else {
          await owner.fenceDataPlane();
        }
        release();
      }
      await expectLater(
        pair.timeout(const Duration(seconds: 2)),
        throwsA(failure),
      );
      expect(pauseTimer.isActive, isFalse);
      expect(headerValues.length, 1);
      expect(oauth.refreshes, 0);
    });
  }

  test('interrupted header repeat never retries', () async {
    expectHeader = true;
    reply = (n, res) => res.write(
      n == 1
          ? _done()
          : _event('response.output_text.delta', {'delta': headerValues.last}),
    );
    await expectLater(run(), throwsA(SiwcFailure.malformedResponse));
    expect(posts.length, 2);
    expect(reports.last, contains('completed=false'));
  });

  test('declined plan use skips discovery and both submissions', () async {
    await run(consent: false);
    expect(discoveries, 0);
    expect(posts, isEmpty);
    expect(reports, isEmpty);
  });

  test('no alternate choice when Astra is not visible', () async {
    visibility = 'hide';
    await expectLater(run(), throwsA(SiwcFailure.unsupported));
    expect(discoveries, 1);
    expect(posts, isEmpty);
  });

  test('only the fresh terminal reference differs; absence is not zero', () async {
    reply = (n, res) {
      res.headers.removeAll(HttpHeaders.contentTypeHeader);
      res.write(
        _event('response.created', {
          'response': {'id': 'resp_not_authoritative'},
        }),
      );
      res.write(_event('response.output_item.done', {'item': _message}));
      res.write(
        _done({
          'id': n == 1 ? _id : 'resp_other',
          'output': [
            {'type': 'reasoning', 'encrypted_content': 'opaque'},
            _message,
          ],
          if (n == 2) ...{
            'usage': {
              ..._usage,
              'input_tokens_details': {
                'cached_tokens': 2179,
                'cache_write_tokens': 0,
                'cache_write_tokens_details': {
                  'ttl_30m_tokens': 0,
                  'ttl_12h_tokens': 0,
                },
              },
              'output_tokens_details': {'reasoning_tokens': 0},
            },
            'prompt_cache_diagnostics': {
              'type': 'cache_hit',
              'reason': _private,
              'id': _id,
            },
          },
        }),
      );
    };
    final pair = run(hold: true);
    final release = await paused.future;
    await Future<void>.delayed(Duration.zero);
    expect(posts.length, 1);
    expect(pauseTimer.isActive, isTrue);
    release();
    await pair;
    expect(pauseTimer.isActive, isFalse);
    expect(discoveries, 1);
    expect(posts.length, 2);
    final first = jsonDecode(posts.first) as Map<String, dynamic>;
    final input =
        (first['input'] as List<Object?>).single as Map<String, dynamic>;
    final text = input['content'] as String;
    expect(text.split('\n').length, 161);
    expect(
      jsonEncode({
            'model': _model,
            'input': [
              {'role': 'user', 'content': text},
            ],
            'reasoning': {'effort': 'low'},
            'store': false,
            'stream': true,
          }) ==
          posts.first,
      isTrue,
    );
    expect(
      jsonEncode({
            ...first,
            'prompt_cache_options': {'comparison_response_id': _id},
          }) ==
          posts.last,
      isTrue,
    );
    expect(reports, [
      'Cache: attempt=1 comparison_requested=false http=200 completed=true expected_model=true usage=present input=2250 output=20 reasoning=unknown cached=unknown writes=unknown writes_30m=unknown writes_12h=unknown diagnostic=omitted',
      matches(
        RegExp(
          r'^Cache: attempt=2 comparison_requested=true validated_baseline_to_repeat_start_ms=\d+ http=200 completed=true expected_model=true usage=present input=2250 output=20 reasoning=0 cached=2179 writes=0 writes_30m=0 writes_12h=0 diagnostic=cache_hit$',
        ),
      ),
    ]);
    expect(oauth.refreshes, 0);
    expect(await closeSiwcDevelopmentSession(owner), SiwcRevocation.confirmed);
    expect(oauth.revocations, 1);
  });

  for (final (type, label) in [
    (null, 'omitted'),
    (_private, 'unrecognized'),
    ('unavailable', 'unavailable'),
    ('comparison_response_not_found', 'comparison_response_not_found'),
    ('cache_miss', 'cache_miss reason=input_changed reusable=2244 missed=0'),
  ]) {
    test('repeat classification: $label', () async {
      reply = (n, res) => res.write(
        _done({
          if (n == 2 && type != null)
            'prompt_cache_diagnostics': {
              'type': type,
              'reason': 'input_changed',
              'comparison_reusable_tokens': 2244,
              'cache_missed_tokens': 0,
            },
        }),
      );
      await run();
      expect(posts.length, 2);
      expect(reports.last, endsWith('diagnostic=$label'));
    });
  }

  test(
    'unknown miss fields cannot reflect identifiers or arbitrary text',
    () async {
      reply = (_, res) => res.write(
        _done({
          'prompt_cache_diagnostics': {
            'type': 'cache_miss',
            'reason': _id,
            'comparison_reusable_tokens': _private,
            'cache_missed_tokens': -1,
          },
        }),
      );
      await run();
      expect(
        reports.last,
        endsWith(
          'diagnostic=cache_miss reason=unrecognized reusable=unknown missed=unknown',
        ),
      );
    },
  );

  test(
    'reject unsafe, missing and inconsistent baselines before repeat',
    () async {
      for (final invalid in <Map<String, Object?>>[
        for (final id in [
          null,
          '',
          'other',
          'resp_bad id',
          'resp_${'x' * 252}',
          'resp_${session.accessToken}',
          'resp_${session.registration.subject}',
        ])
          {'id': id},
        {'model': null},
        {'model': 'different'},
        {'usage': null},
        {'usage': {}},
        {'status': 'incomplete'},
        {'status': null},
        {
          'error': {'message': _private},
        },
        for (final changes in [
          {'input_tokens': 1023},
          {'input_tokens': 3001},
          {'output_tokens': 500},
          {'output_tokens': 0},
          {'output_tokens': null},
          {'total_tokens': 10},
          {
            'output_tokens_details': {'reasoning_tokens': 21},
          },
          {
            'input_tokens_details': {'cached_tokens': -1},
          },
          {
            'input_tokens_details': {'cached_tokens': 2251},
          },
          {
            'input_tokens_details': {
              'cache_write_tokens': 5,
              'cache_write_tokens_details': {
                'ttl_30m_tokens': 0,
                'ttl_12h_tokens': 0,
              },
            },
          },
        ])
          {
            'usage': {..._usage, ...changes},
          },
        {'output': []},
        {
          'output': [
            _message,
            {..._message, 'status': 'incomplete'},
          ],
        },
        {
          'output': [
            _message,
            {
              ..._message,
              'content': [
                {'type': 'output_text', 'text': _private},
                {'type': 'refusal', 'refusal': _private},
              ],
            },
          ],
        },
      ]) {
        posts.clear();
        discoveries = 0;
        reports.clear();
        reply = (_, res) => res.write(_done(invalid));
        await expectLater(run(), throwsA(isA<SiwcFailure>()));
        expect(paused.isCompleted, isFalse);
        expect(posts.length, 1);
        expect(reports.length, 1);
      }
    },
  );

  test('SSE failure, refusal, invalid JSON and EOF never retry', () async {
    for (final wire in [
      'data: [DONE]\n\n',
      'data: {"type":"response.completed","type":"response.failed"}\n\n',
      _event('response.output_text.delta', {'delta': _private}),
      _event('response.refusal.done', {'refusal': _private}) + _done(),
      _event('response.failed', {
        'response': {
          'error': {'message': _private},
        },
      }),
      _event('response.incomplete', {}),
      _event('error', {'message': _id}),
    ]) {
      discoveries = 0;
      posts.clear();
      reports.clear();
      reply = (_, res) => res.write(wire);
      await expectLater(run(), throwsA(isA<SiwcFailure>()));
      expect(posts.length, 1);
      expect(reports.single, contains('completed=false'));
    }
  });

  for (final (status, param, outcome) in [
    (400, 'prompt_cache_options.comparison_response_id', 'comparison_rejected'),
    (400, 'prompt_cache_options', 'request_rejected'),
    (403, 'prompt_cache_options.comparison_response_id', 'request_rejected'),
    (429, _id, 'request_rejected'),
    (503, null, 'temporary'),
  ]) {
    test('repeat HTTP $status: $outcome without a third submission', () async {
      reply = (n, res) {
        if (n == 1) return res.write(_done());
        res.statusCode = status;
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'error': {
              'param': param,
              'code': _private,
              'message':
                  'prompt_cache_options.comparison_response_id $_id ${session.accessToken}',
            },
          }),
        );
      };
      await expectLater(run(), throwsA(isA<SiwcFailure>()));
      expect(posts.length, 2);
      expect(
        reports.last,
        contains('http=$status status=$outcome completed=false'),
      );
    });
  }

  test(
    'cancellation at baseline stops the repeat but not revocation',
    () async {
      await expectLater(
        run(afterFirst: stop.complete),
        throwsA(SiwcFailure.cancelled),
      );
      expect(posts.length, 1);
      expect(reports.length, 1);
      expect(
        await closeSiwcDevelopmentSession(owner),
        SiwcRevocation.confirmed,
      );
      expect(oauth.revocations, 1);
    },
  );

  test('an authorization fence invalidates the completed baseline', () async {
    await expectLater(
      run(afterFirst: () => unawaited(owner.fenceDataPlane())),
      throwsA(SiwcFailure.sessionChanged),
    );
    expect(posts.length, 1);
    expect(reports.length, 1);
  });

  test(
    'Ctrl-C during the pause cancels the timer and allows cleanup',
    () async {
      final pair = run(hold: true);
      await paused.future;
      stop.complete();
      await expectLater(
        pair.timeout(const Duration(seconds: 2)),
        throwsA(SiwcFailure.cancelled),
      );
      expect(pauseTimer.isActive, isFalse);
      expect(posts.length, 1);
      expect(reports.length, 1);
      expect(
        await closeSiwcDevelopmentSession(owner),
        SiwcRevocation.confirmed,
      );
      expect(oauth.revocations, 1);
    },
  );

  for (final failure in [
    SiwcFailure.credentialRejected,
    SiwcFailure.sessionChanged,
  ]) {
    test('${failure.name} during the pause prevents the repeat', () async {
      final pair = run(hold: true);
      final release = await paused.future;
      if (failure == SiwcFailure.credentialRejected) {
        clock = session.expiresAt!;
      } else {
        await owner.fenceDataPlane();
      }
      release();
      await expectLater(pair, throwsA(failure));
      expect(pauseTimer.isActive, isFalse);
      expect(posts.length, 1);
      expect(reports.length, 1);
      expect(oauth.refreshes, 0);
    });
  }

  test('baseline redirects and rejections are never followed', () async {
    for (final code in [307, 400]) {
      discoveries = 0;
      posts.clear();
      reports.clear();
      reply = (_, res) {
        res.statusCode = code;
        res.headers.set('location', '/v1/responses');
        res.headers.contentType = ContentType.json;
        res.write(
          '{"error":{"param":"prompt_cache_options.comparison_response_id"}}',
        );
      };
      await expectLater(run(), throwsA(SiwcFailure.unsupported));
      expect(posts.length, 1);
      expect(reports.single, isNot(contains('comparison_rejected')));
    }
  });

  test('an interrupted comparison stream never retries', () async {
    reply = (n, res) => res.write(
      n == 1
          ? _done()
          : _event('response.output_item.done', {'item': _message}),
    );
    await expectLater(run(), throwsA(SiwcFailure.malformedResponse));
    expect(posts.length, 2);
    expect(reports.last, contains('completed=false'));
  });

  test('expired snapshot cannot renew or submit the repeat', () async {
    await expectLater(
      run(afterFirst: () => clock = session.expiresAt!),
      throwsA(SiwcFailure.credentialRejected),
    );
    expect(posts.length, 1);
    expect(oauth.refreshes, 0);
  });
}
