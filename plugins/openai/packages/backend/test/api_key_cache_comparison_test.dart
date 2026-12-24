import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:test/test.dart';

import '../bin/openai_api_key_cache_comparison.dart' show runApiKeyControl;
import '../bin/src/siwc_cache_comparison.dart';
import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

const _secret = 'synthetic-control-bearer';
const _id = 'resp_control_only';
const _otherId = 'resp_other_chain';
const _confirm = 'Run two billable API requests';
const _gate = 'ADELE_OPENAI_API_CACHE_CONTROL';
const _env = {_gate: '1', 'OPENAI_API_KEY': _secret};
const _model = 'gpt-6.3-astra';
const _usage = {'input_tokens': 2257, 'output_tokens': 5};

String _event(String type, Map<String, Object?> response) =>
    'data: ${jsonEncode({'type': type, 'response': response})}\n\n';

String _done([Map<String, Object?> extra = const {}]) =>
    _event('response.completed', {
      'status': 'completed',
      'model': _model,
      'id': _id,
      'usage': _usage,
      'output': [
        {
          'type': 'message',
          'role': 'assistant',
          'status': 'completed',
          'content': [
            {'type': 'output_text', 'text': 'private-output $_secret $_id'},
          ],
        },
      ],
      ...extra,
    });

// Only the test zone can substitute a peer. No host or fixture option exists
// in the developer entry point, and this suite never reads Platform.environment.
final class _Loopback implements HttpClient {
  _Loopback(this.client, this.port);
  final HttpClient client;
  final int port;
  bool closed = false;
  bool opened = false;

  @override
  set connectionTimeout(Duration? duration) {
    expect(duration, const Duration(seconds: 45));
    client.connectionTimeout = duration;
  }

  @override
  set findProxy(String Function(Uri)? proxy) => client.findProxy = proxy;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    expect(opened, isFalse);
    opened = true;
    expect(method, 'POST');
    expect(url.toString() == 'https://api.openai.com/v1/responses', isTrue);
    return client.openUrl(method, Uri.http('127.0.0.1:$port', '/v1/responses'));
  }

  @override
  void close({bool force = false}) {
    closed = force;
    client.close(force: force);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected HTTP operation');
}

void main() {
  late HttpServer server;
  late List<String> posts, reports;
  late List<_Loopback> clients;
  late Completer<void> stop;
  late Completer<void Function()> pause;
  late Timer timer;
  late void Function(int, HttpResponse) reply;

  setUp(() async {
    posts = [];
    reports = [];
    clients = [];
    stop = Completer<void>();
    pause = Completer<void Function()>();
    reply = (_, res) => res.write(_done());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      expect(req.method, 'POST');
      expect(req.uri.path, '/v1/responses');
      expect(req.headers.value('authorization') == 'Bearer $_secret', isTrue);
      expect(req.headers['session_id'] == null, isTrue);
      expect(req.headers['session-id'] == null, isTrue);
      expect(req.headers.value('accept'), 'text/event-stream');
      posts.add(await utf8.decoder.bind(req).join());
      expect(posts.length, lessThanOrEqualTo(2));
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      reply(posts.length, res);
      await res.close();
    });
    addTearDown(() {
      expect(clients.every((c) => c.closed), isTrue);
      expect(clients.length, posts.length);
      expect(
        [
          _secret,
          _id,
          _otherId,
          'private-output',
          'Day 1:',
          'boat',
          'Bearer',
          'resp_',
        ].any(reports.join().contains),
        isFalse,
      );
    });
  });

  Future<int> run({
    Map<String, String> environment = _env,
    List<String> args = const ['live'],
    bool interactive = true,
    String consent = _confirm,
    Stream<String>? pendingInput,
    bool hold = false,
  }) {
    final outside = Zone.current;
    return HttpOverrides.runZoned(
      () => runApiKeyControl(
        args,
        environment: environment,
        interactive: interactive,
        lines: pendingInput ?? Stream.value(consent),
        report: reports.add,
        cancelled: stop.future,
        startTimer: (duration, release) {
          expect(duration, const Duration(seconds: 15));
          expect(posts.length, 1);
          pause.complete(release);
          return timer = Timer(hold ? duration : Duration.zero, release);
        },
      ),
      createHttpClient: (_) {
        final client = _Loopback(outside.run(() => HttpClient()), server.port);
        clients.add(client);
        return client;
      },
    );
  }

  test('the key alone, non-local mode and arguments cannot opt in', () async {
    for (final env in [
      {'OPENAI_API_KEY': _secret},
      {..._env, _gate: 'true'},
      {..._env, 'CI': ''},
      {..._env, 'SSH_TTY': 'remote'},
      {_gate: '1'},
      {..._env, 'OPENAI_API_KEY': ' '},
      {..._env, 'OPENAI_API_KEY': '$_secret\n'},
    ]) {
      expect(await run(environment: env), 64);
    }
    expect(await run(args: const []), 64);
    expect(await run(args: const ['live', _secret]), 64);
    expect(await run(interactive: false), 64);
    expect(await run(consent: 'Run cache comparison'), 0);
    expect(await run(consent: '$_confirm '), 0);
    expect(clients, isEmpty);
  });

  test(
    'independent SIWC capture differs only by output cap and fresh ID',
    () async {
      final siwc = await _captureSiwc();
      final snapshot = Map.of(_env);
      reply = (n, res) => res.write(
        _done({
          'id': n == 1 ? _id : 'resp_finished',
          'usage': {
            ..._usage,
            'output_tokens': n == 1 ? 256 : 5,
            'input_tokens_details': {
              'cached_tokens': n == 1 ? 0 : 2179,
              'cache_write_tokens': n == 1 ? 2179 : 0,
              'cache_write_tokens_details': {
                'ttl_30m_tokens': n == 1 ? 2179 : 0,
                'ttl_12h_tokens': 0,
              },
            },
            if (n == 2) 'output_tokens_details': {'reasoning_tokens': 0},
          },
          if (n == 2)
            'prompt_cache_diagnostics': {'type': 'cache_hit', 'id': _id},
        }),
      );
      final result = run(hold: true, environment: snapshot);
      final release = await pause.future;
      expect(posts.length, 1);
      expect(clients.single.closed, isTrue);
      snapshot.clear();
      release();
      expect(await result, 0);
      expect(timer.isActive, isFalse);
      expect(posts.length, 2);
      for (var i = 0; i < 2; i++) {
        final api = jsonDecode(posts[i]) as Map<String, dynamic>;
        expect(api.remove('max_output_tokens'), 256);
        if (i == 1) {
          expect(
            api['prompt_cache_options']['comparison_response_id'] == _id,
            isTrue,
          );
          api['prompt_cache_options']['comparison_response_id'] = _otherId;
        }
        expect(jsonEncode(api) == siwc[i], isTrue);
        expect(posts[i].contains(_otherId), isFalse);
      }
      expect(
        reports[2],
        'Cache: route=api_key attempt=1 comparison_requested=false http=200 completed=true expected_model=true usage=present input=2257 output=256 reasoning=unknown cached=0 writes=2179 writes_30m=2179 writes_12h=0 diagnostic=omitted',
      );
      expect(
        reports[3],
        matches(
          RegExp(
            r'^Cache: route=api_key attempt=2 comparison_requested=true validated_baseline_to_repeat_start_ms=\d+ http=200 completed=true expected_model=true usage=present input=2257 output=5 reasoning=0 cached=2179 writes=0 writes_30m=0 writes_12h=0 diagnostic=cache_hit$',
          ),
        ),
      );
    },
  );

  for (final (type, label) in [
    (null, 'omitted'),
    (_secret, 'unrecognized'),
    ('unavailable', 'unavailable'),
    ('comparison_response_not_found', 'comparison_response_not_found'),
    ('cache_miss', 'cache_miss reason=input_changed reusable=2111 missed=0'),
  ]) {
    test('optional fields remain unknown; comparison $label', () async {
      reply = (n, res) => res.write(
        _done({
          if (n == 2 && type != null)
            'prompt_cache_diagnostics': {
              'type': type,
              'reason': 'input_changed',
              'comparison_reusable_tokens': 2111,
              'cache_missed_tokens': 0,
            },
        }),
      );
      expect(await run(), 0);
      expect(posts.length, 2);
      expect(
        reports.last,
        endsWith(
          'cached=unknown writes=unknown writes_30m=unknown writes_12h=unknown diagnostic=$label',
        ),
      );
    });
  }

  test('cancellation disposes the pause without another connection', () async {
    final result = run(hold: true);
    await pause.future;
    stop.complete();
    expect(await result.timeout(const Duration(seconds: 2)), 1);
    expect(timer.isActive, isFalse);
    expect(posts.length, 1);
    expect(reports.last, contains('cancelled'));
  });

  test('cancellation interrupts confirmation before any HTTP client', () async {
    final input = StreamController<String>();
    final result = run(pendingInput: input.stream);
    stop.complete();
    expect(await result.timeout(const Duration(seconds: 2)), 1);
    expect(input.hasListener, isFalse);
    expect(clients, isEmpty);
    await input.close();
  });

  test('cancellation interrupts a pending baseline with no repeat', () async {
    reply = (_, res) {
      stop.complete();
      res.write(_done());
    };
    expect(await run().timeout(const Duration(seconds: 2)), 1);
    expect(posts.length, 1);
    expect(pause.isCompleted, isFalse);
    expect(reports.last, contains('cancelled'));
  });

  test('over-cap repeat is reported but never retried', () async {
    reply = (n, res) => res.write(
      n == 1
          ? _done()
          : _done({
              'usage': {..._usage, 'output_tokens': 257},
              'prompt_cache_diagnostics': {
                'type': 'cache_miss',
                'reason': _id,
                'comparison_reusable_tokens': _secret,
                'cache_missed_tokens': -1,
              },
            }),
    );
    expect(await run(), 1);
    expect(posts.length, 2);
    expect(
      reports[3],
      endsWith(
        'diagnostic=cache_miss reason=unrecognized reusable=unknown missed=unknown',
      ),
    );
  });

  for (final (name, body) in [
    ('missing ID', _done({'id': null})),
    ('reflected key', _done({'id': 'resp_$_secret'})),
    ('padded ID', _done({'id': '$_id '})),
    ('oversize ID', _done({'id': 'resp_${'x' * 252}'})),
    ('changed ID', _event('response.created', {'id': _otherId}) + _done()),
    ('wrong model', _done({'model': _secret})),
    ('different model', _done({'model': 'other'})),
    ('missing usage', _done({'usage': null})),
    (
      'inconsistent usage',
      _done({
        'usage': {..._usage, 'total_tokens': 2},
      }),
    ),
    (
      'input too small',
      _done({
        'usage': {..._usage, 'input_tokens': 1999},
      }),
    ),
    (
      'input over estimate',
      _done({
        'usage': {..._usage, 'input_tokens': 3001},
      }),
    ),
    (
      'excess output',
      _done({
        'usage': {..._usage, 'output_tokens': 257},
      }),
    ),
    (
      'capped',
      _event('response.incomplete', {
        'incomplete_details': {'reason': 'max_output_tokens'},
      }),
    ),
    ('refusal', _event('response.refusal.done', {}) + _done()),
    (
      'failed',
      _event('response.failed', {
        'error': {'message': _secret},
      }),
    ),
    ('truncated', 'data: {"type":"response.completed"'),
  ]) {
    test('$name cannot authorize a repeat', () async {
      reply = (_, res) => res.write(body);
      expect(await run(), 1);
      expect(pause.isCompleted, isFalse);
      expect(posts.length, 1);
    });
  }

  for (final (status, param, outcome) in [
    (400, 'prompt_cache_options.comparison_response_id', 'comparison_rejected'),
    (400, _secret, 'request_rejected'),
    (429, _id, 'request_rejected'),
    (307, _secret, 'unsupported'),
    (503, _id, 'temporary'),
  ]) {
    test('repeat HTTP $status $outcome has no retry or fallback', () async {
      reply = (n, res) {
        if (n == 1) return res.write(_done());
        res.statusCode = status;
        res.headers.set('location', '/v1/responses');
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'error': {'param': param, 'message': '$_secret $_id'},
          }),
        );
      };
      expect(await run(), 1);
      expect(posts.length, 2);
      expect(
        reports[3],
        contains('http=$status status=$outcome completed=false'),
      );
    });
  }

  test('interrupted repeat cannot trigger a third submission', () async {
    reply = (n, res) => res.write(n == 1 ? _done() : 'data: [DONE]\n\n');
    expect(await run(), 1);
    expect(posts.length, 2);
    expect(reports[3], contains('completed=false'));
  });
}

Future<List<String>> _captureSiwc() async {
  final now = DateTime.utc(2026, 12, 1);
  final session = await SiwcTestTokens().session(now: now);
  final owner = SiwcAuth(session, http: SiwcProviderAuthHttp(), now: () => now);
  addTearDown(owner.retire);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final posts = <String>[];
  server.listen((req) async {
    final res = req.response;
    if (req.method == 'GET') {
      res.headers.contentType = ContentType.json;
      res.write(
        jsonEncode({
          'models': [
            {'slug': _model, 'visibility': 'list'},
          ],
        }),
      );
    } else {
      posts.add(await utf8.decoder.bind(req).join());
      res.headers.contentType = ContentType('text', 'event-stream');
      res.write(
        _done({
          'id': _otherId,
          'output': [
            {
              'type': 'message',
              'role': 'assistant',
              'content': [
                {'type': 'output_text', 'text': 'ok'},
              ],
            },
          ],
        }),
      );
    }
    await res.close();
  });
  final http = SiwcHttp.forTesting(
    (url) => Uri.http('127.0.0.1:${server.port}', url.path),
  );
  addTearDown(http.close);
  await runSiwcCacheComparison(
    http,
    owner.bind(),
    session,
    confirm: (_) async => true,
    cancelled: Completer<void>().future,
    onDiagnostic: (_) {},
    startTimer: (_, release) => Timer(Duration.zero, release),
  );
  expect(posts.length, 2);
  return posts;
}
