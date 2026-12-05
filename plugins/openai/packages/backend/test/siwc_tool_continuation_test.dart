import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import '../bin/openai_siwc_development.dart'
    show SiwcDevelopmentMode, siwcDevelopmentOptions;
import '../bin/src/siwc_tool_continuation.dart';
import 'support/siwc_tokens.dart';

const _sol = 'gpt-6.2-sol';
const _alternate = 'another-model';
const _reported = 'effective-fixture';
const _private = 'PRIVATE-NATIVE-REPLAY';
typedef _Json = Map<String, Object?>;

void main() {
  test(
    'tool test requires explicit selection, separate from text and returning',
    () {
      expect(siwcDevelopmentOptions(['live']), (
        mode: SiwcDevelopmentMode.probe,
        model: null,
      ));
      expect(siwcDevelopmentOptions(['live', '--returning']), (
        mode: SiwcDevelopmentMode.returning,
        model: null,
      ));
      expect(siwcDevelopmentOptions(['live', '--tool-continuation']), (
        mode: SiwcDevelopmentMode.tools,
        model: null,
      ));
      expect(
        siwcDevelopmentOptions([
          'live',
          '--tool-continuation',
          '--model',
          _sol,
        ]),
        (mode: SiwcDevelopmentMode.tools, model: _sol),
      );
      expect(siwcDevelopmentOptions(['live', '--renewal']), (
        mode: SiwcDevelopmentMode.renewal,
        model: null,
      ));
      expect(siwcDevelopmentOptions(['live', '--renewal', '--model', _sol]), (
        mode: SiwcDevelopmentMode.renewal,
        model: _sol,
      ));
      expect(siwcDevelopmentOptions(['live', '--catalog']), (
        mode: SiwcDevelopmentMode.catalog,
        model: null,
      ));
      expect(siwcDevelopmentOptions(['live', '--catalog', '--model', _sol]), (
        mode: SiwcDevelopmentMode.catalog,
        model: _sol,
      ));
      for (final invalid in [
        ['live', '--model', _sol],
        ['live', '--tool-continuation', '--model'],
        ['live', '--returning', '--tool-continuation'],
        ['live', '--tool-continuation', '--model', '--returning'],
        ['live', '--renewal', '--returning'],
        ['live', '--tool-continuation', '--renewal'],
        ['live', '--renewal', '--model', '--tool-continuation'],
        ['--catalog'],
        ['live', '--catalog', '--renewal'],
        ['live', '--catalog', '--model'],
        ['live', '--catalog', '--model', '--returning'],
      ]) {
        expect(siwcDevelopmentOptions(invalid), isNull);
      }
    },
  );

  group('development tool continuation', () {
    final now = DateTime.utc(2030);
    late SiwcSession session;
    late HttpServer server;
    late SiwcToolContinuation validation;
    late _LoopbackClient client;
    late List<_Json> requests;
    late List<String> log;
    late void Function(HttpResponse, _Json) respond;
    setUpAll(() async => session = await SiwcTestTokens().session(now: now));
    setUp(() async {
      requests = [];
      log = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final http = SiwcHttp.forTesting((uri) => _local(uri, server.port));
      addTearDown(http.close);
      client = _LoopbackClient(server.port);
      addTearDown(() => client.close(force: true));
      validation = SiwcToolContinuation(catalogHttp: http);
      addTearDown(validation.cancel);
      server.listen((request) async {
        expect(
          request.headers.value('authorization') ==
              'Bearer ${session.accessToken}',
          isTrue,
        );
        if (request.uri.path == '/v1/models') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'models': [
                {'slug': 'hidden-model', 'visibility': 'hide'},
                {'slug': _alternate, 'visibility': 'list'},
                {'slug': _sol, 'visibility': 'list'},
              ],
            }),
          );
          await request.response.close();
        } else {
          expect(request.uri.path, '/v1/responses');
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as _Json;
          requests.add(body);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
          );
          respond(request.response, body);
        }
      });
    });
    Future<void> run({
      String? model,
      Duration deadline = const Duration(seconds: 10),
    }) => validation.run(
      SiwcAuth(session, now: () => now).bind(),
      model: model,
      onDiagnostic: log.add,
      httpClient: client,
      deadline: deadline,
    );

    for (final withNative in [true, false]) {
      test(
        'actual provider sends two invocations and proves consumption (native=$withNative)',
        () async {
          final items = <_Json>[
            if (withNative)
              {
                'type': 'reasoning',
                'id': 'rs-1',
                'encrypted_content': _private,
                'summary': [],
              },
            if (withNative)
              {
                ..._message('Checking.'),
                'id': 'msg-checking',
                'phase': 'commentary',
              },
            _call('call-z'),
            _call('call-a'),
          ];
          respond = (res, body) {
            if (requests.length == 1) {
              _complete(res, items);
            } else {
              final input = (body['input']! as List).cast<_Json>();
              final answer = input
                  .where((i) => i['type'] == 'function_call_output')
                  .map((i) => i['output'])
                  .join('\n');
              _complete(res, [
                if (withNative)
                  {
                    ..._message('Returning receipts.'),
                    'id': 'msg-returning',
                    'phase': 'commentary',
                  },
                {..._message(answer), if (withNative) 'phase': 'final_answer'},
              ]);
            }
          };
          final selected = withNative ? _sol : _alternate;
          await run(model: withNative ? null : selected);
          expect(requests.length, 2);
          final first = requests.first;
          final second = requests.last;
          for (final body in requests) {
            expect(body['model'], selected);
            expect(body['store'], false);
            expect(body['stream'], true);
            if (withNative) {
              expect(body['reasoning'], {'effort': 'medium'});
            } else {
              expect(body.containsKey('reasoning'), false);
            }
          }
          final namespace = (first['tools']! as List).single as _Json;
          expect(namespace['type'], 'namespace');
          expect(namespace['name'], 'adele');
          expect(
            (namespace['tools']! as List).cast<_Json>().map((t) => t['name']),
            ['adele_validation_echo', 'adele_validation_ping'],
          );
          expect(first['tools'], second['tools']);
          expect(first['tool_choice'], 'auto');
          expect(second['tool_choice'], 'none');
          final inputs = (second['input']! as List).cast<_Json>();
          final prefix = (first['input']! as List).cast<_Json>();
          expect(prefix.map((i) => i['role']), ['developer', 'user']);
          expect(inputs.take(prefix.length), prefix);
          final replay = inputs.skip(prefix.length);
          expect(replay.take(items.length), items);
          final outcomes = replay.skip(items.length);
          expect(outcomes.map((i) => i['type']), [
            'function_call_output',
            'function_call_output',
          ]);
          expect(outcomes.map((i) => i['call_id']), ['call-z', 'call-a']);
          final receipts = outcomes.map((i) => i['output']! as String).toSet();
          expect(receipts.length, 2);
          for (final receipt in receipts) {
            expect(jsonEncode(first).contains(receipt), false);
          }
          final n = withNative ? 1 : 0;
          expect(
            log.last,
            'Tool validation: stage=continuation condition=outcome-confirmed invocations=2 outcomes=2 native-items-replayed=$n encrypted-reasoning-replayed=$n',
          );
          expect(
            log,
            contains(
              'Tool validation: stage=proposal condition=completed service-reported=$_reported',
            ),
          );
          expect(
            log,
            contains(
              'Tool validation: stage=continuation condition=completed service-reported=$_reported',
            ),
          );
          for (final value in [
            _private,
            'call-z',
            session.accessToken!,
            session.refreshToken!,
            session.idToken,
            session.registration.clientId,
            session.registration.hostId,
            session.registration.subject,
            ...receipts,
          ]) {
            expect(log.any((line) => line.contains(value)), false);
          }
        },
      );
    }

    test(
      'explicit hidden or unavailable model cannot substitute a visible one',
      () async {
        for (final model in ['hidden-model', 'NOT-LISTED']) {
          await expectLater(
            run(model: model),
            throwsA(SiwcFailure.unsupported),
          );
        }
        expect(requests, isEmpty);
      },
    );

    test(
      'authoritative final text must contain the actual receipt, not a delta or argument',
      () async {
        respond = (res, body) {
          if (requests.length == 1) {
            _complete(res, [_call('call-z')]);
          } else {
            final outcome = (body['input']! as List).last as _Json;
            _event(res, {
              'type': 'response.output_text.delta',
              'delta': outcome['output'],
            });
            _complete(res, [
              {
                ..._message(outcome['output']! as String),
                'id': 'msg-commentary',
                'phase': 'commentary',
              },
              {..._message('adele-validation'), 'phase': 'final_answer'},
            ]);
          }
        };
        await expectLater(run(), throwsA(SiwcFailure.incomplete));
        expect(requests.length, 2);
        expect(
          log.last,
          'Tool validation: stage=continuation condition=outcome-not-confirmed',
        );
      },
    );

    for (final (label, calls) in [
      (
        'other declared tool',
        [
          {..._call('call-z'), 'name': 'adele_validation_ping'},
        ],
      ),
      (
        'wrong arguments',
        [
          {..._call('call-z'), 'arguments': '{"value":"$_private"}'},
        ],
      ),
      (
        'duplicate ID',
        [
          _call('call-z'),
          {..._call('call-z'), 'id': 'other-item'},
        ],
      ),
    ]) {
      test('does not continue $label', () async {
        respond = (res, _) => _complete(res, calls);
        await expectLater(run(), throwsA(isA<SiwcFailure>()));
        expect(requests.length, 1);
        expect(log.last.contains('stage=proposal'), true);
        expect(log.join().contains(_private), false);
      });
    }

    test(
      'reported failure is stage, safe service code and status, never raw details',
      () async {
        respond = (res, _) {
          res.statusCode = 429;
          res.headers.contentType = ContentType.json;
          res.headers.set('x-request-id', 'req-known');
          res.write(
            jsonEncode({
              'error': {
                'code': 'subscription_sharing_usage_limit_exceeded',
                'param': 'tools',
                'message': '${session.refreshToken} $_private',
              },
            }),
          );
          unawaited(res.close());
        };
        await expectLater(run(), throwsA(SiwcFailure.rateLimited));
        expect(requests.length, 1);
        expect(
          log.last,
          'Tool validation: stage=proposal condition=failed kind=rateLimited '
          'code=subscription_sharing_usage_limit_exceeded param=tools '
          'transport-stage=error_body request-id=req-known status=429 http-attempts=1 transport-retries=0',
        );
        expect(
          log.any(
            (line) =>
                line.contains(session.refreshToken!) || line.contains(_private),
          ),
          false,
        );
      },
    );

    test(
      'unknown service values and reflected request ID stay out of failure diagnostics',
      () async {
        respond = (res, _) {
          res.statusCode = 400;
          res.headers.contentType = ContentType.json;
          res.headers.set(
            'x-request-id',
            'req-${session.registration.subject}',
          );
          res.write(
            jsonEncode({
              'error': {
                'code': _private,
                'param': _private,
                'message': session.accessToken,
              },
            }),
          );
          unawaited(res.close());
        };
        await expectLater(run(), throwsA(SiwcFailure.providerFailure));
        expect(
          log.last,
          contains('condition=failed kind=invalidRequest code=http_400'),
        );
        for (final value in [
          _private,
          session.registration.subject,
          session.accessToken!,
          'request-id=',
          'param=',
        ]) {
          expect(log.any((line) => line.contains(value)), false);
        }
      },
    );

    test('output count is bounded before any continuation', () async {
      respond = (res, _) =>
          _complete(res, [for (var i = 0; i < 33; i++) _call('call-$i')]);
      await expectLater(run(), throwsA(SiwcFailure.incomplete));
      expect(requests.length, 1);
      expect(
        log.last,
        'Tool validation: stage=proposal condition=output-limit',
      );
    });

    test(
      'cancellation fences a pending invocation before tool continuation',
      () async {
        final pending = Completer<void>();
        respond = (res, _) {
          res.write(': waiting\n\n');
          unawaited(res.flush().then((_) => pending.complete()));
        };
        final outcome = expectLater(run(), throwsA(SiwcFailure.cancelled));
        await pending.future;
        validation.cancel();
        await outcome;
        expect(requests.length, 1);
        expect(log.last, 'Tool validation: stage=proposal condition=cancelled');
      },
    );

    test(
      'absolute deadline cancels pending discovery without any inference',
      () async {
        await expectLater(
          run(deadline: Duration.zero),
          throwsA(SiwcFailure.deadline),
        );
        expect(requests, isEmpty);
        expect(log.last, 'Tool validation: stage=discovery condition=deadline');
      },
    );
  });
}

Uri _local(Uri uri, int port) =>
    uri.replace(scheme: 'http', host: '127.0.0.1', port: port);

final class _LoopbackClient implements HttpClient {
  _LoopbackClient(this.port);
  final int port;
  final _inner = HttpClient()..findProxy = (_) => 'DIRECT';
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    expect(url.toString(), 'https://api.openai.com/v1/responses');
    return _inner.postUrl(_local(url, port));
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

_Json _call(String callId) => {
  'type': 'function_call',
  'id': 'fc-$callId',
  'call_id': callId,
  'namespace': 'adele',
  'name': 'adele_validation_echo',
  'arguments': '{"value":"adele-validation"}',
  'status': 'completed',
};

_Json _message(String text) => {
  'type': 'message',
  'id': 'msg-final',
  'role': 'assistant',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': text, 'annotations': <Object?>[]},
  ],
};

void _event(HttpResponse response, _Json data) =>
    response.write('data: ${jsonEncode(data)}\n\n');

void _complete(HttpResponse response, List<_Json> items) {
  for (var i = 0; i < items.length; i++) {
    _event(response, {
      'type': 'response.output_item.done',
      'output_index': i,
      'item': items[i],
    });
  }
  _event(response, {
    'type': 'response.completed',
    'response': {
      'id': 'resp',
      'status': 'completed',
      'model': _reported,
      'output': items,
    },
  });
  unawaited(response.close());
}
