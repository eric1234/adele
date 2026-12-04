import 'dart:convert';

import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

final _now = DateTime.utc(2030);
const _modelsUrl = 'https://api.openai.com/v1/models';
const _responsesUrl = 'https://api.openai.com/v1/responses';
const _private = 'PRIVATE-PROVIDER-DATA';
const _message = {
  'type': 'message',
  'role': 'assistant',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': _private},
  ],
};

void main() {
  late SiwcSession session;
  late SiwcSession signInOnly;
  setUpAll(() async {
    final tokens = SiwcTestTokens();
    session = await tokens.session(now: _now);
    signInOnly = await tokens.session(
      now: _now,
      scope: 'openid profile',
      accessToken: null,
      refreshToken: null,
    );
  });

  Future<SiwcProbeResult> probe(_Http http, {String? model}) =>
      runSiwcProbe(http, session, model: model, now: () => _now);

  test('no HTTP without a current, plan-authorized token', () async {
    final http = _Http();
    await expectLater(
      runSiwcProbe(http, signInOnly, now: () => _now),
      throwsA(SiwcFailure.permission),
    );
    final expiry = session.expiresAt!;
    for (final time in [expiry, expiry.add(const Duration(seconds: 1))]) {
      await expectLater(
        runSiwcProbe(http, session, now: () => time),
        throwsA(SiwcFailure.credentialRejected),
      );
    }
    expect(http.calls, isEmpty);
  });

  test('expiry during catalog read blocks inference', () async {
    final http = _Http();
    await expectLater(
      runSiwcProbe(
        http,
        session,
        now: () => http.calls.isEmpty ? _now : session.expiresAt!,
      ),
      throwsA(SiwcFailure.credentialRejected),
    );
    expect(http.calls, [_modelsUrl]);
  });

  test('uses server order, fixed routes, minimal body and same bearer', () async {
    final http = _Http();
    final wire =
        ': comment\r\n\r\n'
        'data: {"type":"response.output_text.delta","delta":"$_private \u00e9"}\r\n\r\n'
        'event: response.completed\r\n'
        'data: {"type":"response.completed",\r\n'
        'data: "response":{"status":"completed","model":"effective-1.2","output":[${jsonEncode(_message)}]}}\r\n\r\n';
    // Split *every byte*, including UTF-8 and CRLF boundaries. No close/EOF
    // or sentinel is necessary for success after the first semantic terminal.
    var cancelled = false;
    Stream<List<int>> response() async* {
      try {
        for (final byte in utf8.encode(wire)) {
          yield [byte];
        }
        fail('probe read past terminal');
      } finally {
        cancelled = true;
      }
    }

    http.events = response();
    expect(
      await probe(http) ==
          (requestedModel: 'z-first', effectiveModel: 'effective-1.2'),
      isTrue,
    );
    expect(http.calls, [_modelsUrl, _responsesUrl]);
    expect(
      http.bearers.length == 2 &&
          http.bearers.every((b) => b == session.accessToken),
      isTrue,
    );
    expect(
      equals({
        'model': 'z-first',
        'input': [
          {'role': 'user', 'content': 'Say exactly: Hello, world!'},
        ],
        'store': false,
        'stream': true,
      }).matches(http.body, <Object?, Object?>{}),
      isTrue,
    );
    expect(cancelled, isTrue);
  });

  test(
    'explicit choice is visible and exact; no effective-model fallback',
    () async {
      final http = _Http();
      expect(
        await probe(http, model: 'a-second') ==
            (requestedModel: 'a-second', effectiveModel: null),
        isTrue,
      );
      expect(http.body?['model'] == 'a-second', isTrue);
      for (final model in ['hidden', 'A-SECOND', 'not-in-catalog']) {
        final http = _Http();
        await expectLater(
          probe(http, model: model),
          throwsA(SiwcFailure.unsupported),
        );
        expect(http.calls, [_modelsUrl]);
      }
    },
  );

  test(
    'rejects missing/malformed SIWC catalogs; no alternate billing or route',
    () async {
      for (final (catalog, failure) in <(Map<String, dynamic>, SiwcFailure)>[
        (
          {
            'data': [
              {'id': 'api-key-model'},
            ],
          },
          SiwcFailure.malformedResponse,
        ),
        ({'models': <String, Object?>{}}, SiwcFailure.malformedResponse),
        (
          {
            'models': [null],
          },
          SiwcFailure.malformedResponse,
        ),
        (
          {
            'models': [
              {'visibility': 'list', 'display_name': 'not-a-slug'},
            ],
          },
          SiwcFailure.malformedResponse,
        ),
        ({'models': <Object?>[]}, SiwcFailure.unsupported),
        (
          {
            'models': [
              {'slug': 'hidden', 'visibility': 'hide'},
            ],
          },
          SiwcFailure.unsupported,
        ),
      ]) {
        final http = _Http()..catalog = catalog;
        await expectLater(probe(http), throwsA(failure));
        expect(http.calls, [_modelsUrl]);
      }
    },
  );

  test('rejects unsafe or reflected identifiers at each boundary', () async {
    for (final id in [
      ' padded',
      'log\ninjection',
      'model\n',
      '/bad',
      'x' * 129,
      'pre-${session.accessToken}',
      'pre-${session.refreshToken}',
      session.idToken,
      'pre-${session.registration.clientId}',
      'pre-${session.registration.hostId}',
      'pre-${session.registration.subject}',
    ]) {
      final http = _Http()
        ..catalog = {
          'models': [
            {'visibility': 'list', 'slug': id},
          ],
        };
      await _expectFailure(probe(http, model: id), SiwcFailure.unsupported);
      expect(http.calls, isEmpty);
      await _expectFailure(probe(http), SiwcFailure.malformedResponse);
      expect(http.calls, [_modelsUrl]);
      final terminal = _Http()
        ..events = _event({
          'type': 'response.completed',
          'response': {
            'model': id,
            'output': [_message],
          },
        });
      await _expectFailure(probe(terminal), SiwcFailure.malformedResponse);
      expect(terminal.calls, [_modelsUrl, _responsesUrl]);
    }
  });

  test(
    'catalog and selection diagnostics expose conditions, not unvalidated values',
    () async {
      final log = <String>[];
      final http = _Http();
      Future<void> rejected(
        Map<String, dynamic> catalog,
        SiwcFailure failure,
        String condition,
      ) async {
        log.clear();
        http.catalog = catalog;
        await _expectFailure(
          runSiwcProbe(http, session, now: () => _now, onDiagnostic: log.add),
          failure,
        );
        expect(log.last.contains(condition), isTrue);
        expect(
          log.any(
            (line) =>
                line.contains(_private) || line.contains(session.accessToken!),
          ),
          isFalse,
        );
        expect(log.any((line) => line.contains('stage=inference')), isFalse);
      }

      await rejected(
        {
          'models': null,
          'object': 'list',
          'data': [
            {'id': _private, 'object': 'model', _private: _private},
          ],
        },
        SiwcFailure.malformedResponse,
        'condition=models-not-array models=null data=array objectIsList=true entries=1 firstId=string firstObjectIsModel=true',
      );
      await rejected(
        {
          'models': [7],
        },
        SiwcFailure.malformedResponse,
        'condition=not-object index=0',
      );
      await rejected(
        {
          'models': [
            {'slug': _private},
          ],
        },
        SiwcFailure.malformedResponse,
        'condition=invalid-visibility index=0 visibility=absent slug=string',
      );
      await rejected(
        {
          'models': [
            {'visibility': 'list', 'slug': session.accessToken},
          ],
        },
        SiwcFailure.malformedResponse,
        'condition=invalid-visible-slug',
      );
      await rejected(
        {'models': <Object?>[]},
        SiwcFailure.unsupported,
        'condition=no-visible-model',
      );
      log.clear();
      await runSiwcProbe(
        _Http(),
        session,
        now: () => _now,
        onDiagnostic: log.add,
      );
      expect(log.take(4).toList(), [
        'Probe: stage=discovery.http condition=request-start',
        'Probe: stage=discovery condition=catalog-validated entries=3 visible=2',
        'Probe: stage=selection condition=selected model=z-first',
        'Probe: stage=inference.http condition=request-start',
      ]);
    },
  );

  test('HTTP failures remain classified without retry or fallback', () async {
    for (final catalogFailure in [true, false]) {
      final http = _Http();
      if (catalogFailure) {
        http.catalogFailure = SiwcFailure.credentialRejected;
      } else {
        http.streamFailure = SiwcFailure.rateLimited;
      }
      await expectLater(
        probe(http),
        throwsA(
          catalogFailure
              ? SiwcFailure.credentialRejected
              : SiwcFailure.rateLimited,
        ),
      );
      expect(http.calls, [_modelsUrl, if (!catalogFailure) _responsesUrl]);
    }
  });

  test(
    'explicit incomplete and interrupted/malformed streams cannot succeed',
    () async {
      for (final (events, failure) in <(Stream<List<int>>, SiwcFailure)>[
        (
          _event({
            'type': 'response.incomplete',
            'response': {'status': 'incomplete'},
          }),
          SiwcFailure.incomplete,
        ),
        (
          _event({'type': 'response.output_text.delta', 'delta': _private}),
          SiwcFailure.malformedResponse,
        ),
        (_event({'type': 'response.completed'}), SiwcFailure.malformedResponse),
        (
          _event({
            'type': 'response.completed',
            'response': {
              'status': 'failed',
              'output': [_message],
            },
          }),
          SiwcFailure.malformedResponse,
        ),
        (
          _event({
            'type': 'response.completed',
            'response': {
              'output': [_message],
              'error': {'message': _private},
            },
          }),
          SiwcFailure.malformedResponse,
        ),
        (
          _event({
            'type': 'response.completed',
            'response': {
              'model': 7,
              'output': [_message],
            },
          }),
          SiwcFailure.malformedResponse,
        ),
        (
          _event({'event': 'response.completed'}),
          SiwcFailure.malformedResponse,
        ),
        (_wire('event: response.completed\n\n'), SiwcFailure.malformedResponse),
        (
          _wire('data: {"type":"response.completed","response":{}}\n'),
          SiwcFailure.malformedResponse,
        ),
        (_wire('data: [DONE]\n\n'), SiwcFailure.malformedResponse),
        (_wire('data: {$_private\n\n'), SiwcFailure.malformedResponse),
        (Stream.value([0xff]), SiwcFailure.malformedResponse),
        (Stream.error(SiwcFailure.temporary), SiwcFailure.temporary),
      ]) {
        final http = _Http()..events = events;
        await expectLater(probe(http), throwsA(failure));
        expect(http.calls, [_modelsUrl, _responsesUrl]);
      }
    },
  );

  test(
    'requires completed assistant text; deltas or a refusal do not count',
    () async {
      Map<String, Object?> done(Object? item) => {
        'type': 'response.output_item.done',
        'item': item,
      };
      Map<String, Object?> completed([Object? output]) => {
        'type': 'response.completed',
        'response': {'output': ?output},
      };
      Future<SiwcProbeResult> run(List<Map<String, Object?>> events) => probe(
        _Http()
          ..events = _wire(
            events.map((e) => 'data: ${jsonEncode(e)}\n\n').join(),
          ),
      );

      final itemDone = done(_message);
      expect(
        (await run([itemDone, completed()])).requestedModel == 'z-first',
        isTrue,
      );
      await _expectFailure(run([itemDone]), SiwcFailure.malformedResponse);
      await _expectFailure(run([completed()]), SiwcFailure.incomplete);
      for (final observation in [
        {'type': 'response.output_text.delta', 'delta': _private},
        {'type': 'response.output_text.done', 'text': _private},
        {'type': 'response.output_item.added', 'item': _message},
      ]) {
        await _expectFailure(
          run([observation, completed()]),
          SiwcFailure.incomplete,
        );
      }
      await _expectFailure(
        run([itemDone, completed(<Object?>[])]),
        SiwcFailure.incomplete,
      );
      await _expectFailure(
        run([itemDone, completed('not an item list')]),
        SiwcFailure.malformedResponse,
      );
      Map<String, Object?> withPart(Object? part) => {
        ..._message,
        'content': [part],
      };
      for (final (item, failure) in <(Object?, SiwcFailure)>[
        ({..._message, 'content': <Object?>[]}, SiwcFailure.incomplete),
        for (final text in ['', '  \t\n'])
          (
            withPart({'type': 'output_text', 'text': text}),
            SiwcFailure.incomplete,
          ),
        (
          withPart({'type': 'refusal', 'refusal': _private}),
          SiwcFailure.incomplete,
        ),
        ({..._message, 'role': 'user'}, SiwcFailure.incomplete),
        ({..._message, 'status': 'in_progress'}, SiwcFailure.incomplete),
        ({..._message, 'type': 'reasoning'}, SiwcFailure.incomplete),
        ('not a message', SiwcFailure.malformedResponse),
        ({..._message, 'content': _private}, SiwcFailure.malformedResponse),
        (
          withPart({'type': 'output_text', 'text': 9}),
          SiwcFailure.malformedResponse,
        ),
      ]) {
        await _expectFailure(run([done(item), completed()]), failure);
        await _expectFailure(
          run([
            completed([item]),
          ]),
          failure,
        );
      }
    },
  );

  test(
    'maps in-stream failure/error codes even after text, exposing no raw error',
    () async {
      for (final entry in {
        'subscription_sharing_usage_limit_exceeded': SiwcFailure.rateLimited,
        'subscription_sharing_usage_unavailable': SiwcFailure.temporary,
        'subscription_sharing_user_unavailable': SiwcFailure.temporary,
        'subscription_sharing_user_not_eligible': SiwcFailure.permission,
        'chatpass_v2_scope_not_authorized': SiwcFailure.permission,
        'chatpass_v2_invalid_authorization_context': SiwcFailure.permission,
        'subscription_sharing_invalid_user': SiwcFailure.credentialRejected,
        'subscription_sharing_route_not_supported': SiwcFailure.unsupported,
        'subscription_sharing_unsupported_capability': SiwcFailure.unsupported,
        _private: SiwcFailure.providerFailure,
      }.entries) {
        final error = {
          'code': entry.key,
          'message': _private,
          'param': _private,
        };
        for (final terminal in [
          {
            'type': 'response.failed',
            'response': {'error': error},
          },
          {'type': 'error', ...error},
          {'type': 'error', 'error': error},
        ]) {
          final http = _Http()
            ..events = _wire(
              'data: {"type":"response.output_text.delta","delta":"$_private"}\n\n'
              'data: ${jsonEncode(terminal)}\n\n'
              'data: {"type":"response.completed","response":{"output":[${jsonEncode(_message)}]}}\n\n',
            );
          await expectLater(probe(http), throwsA(entry.value));
          expect(http.calls, [_modelsUrl, _responsesUrl]);
        }
      }
    },
  );
}

// Do not let a failing matcher render a reflected model ID or raw payload.
Future<void> _expectFailure(
  Future<SiwcProbeResult> probe,
  SiwcFailure expected,
) async {
  SiwcFailure? actual;
  try {
    await probe;
  } on SiwcFailure catch (failure) {
    actual = failure;
  } catch (_) {
    fail('Unexpected unclassified probe failure');
  }
  expect(actual, expected);
}

Stream<List<int>> _wire(String sse) => Stream.value(utf8.encode(sse));
Stream<List<int>> _event(Map<String, Object?> event) =>
    _wire('data: ${jsonEncode(event)}\n\n');

final class _Http implements SiwcHttp {
  final calls = <String>[];
  final bearers = <String?>[];
  Map<String, dynamic> catalog = {
    'models': [
      {'visibility': 'hide', 'slug': 'hidden'},
      {'visibility': 'list', 'slug': 'z-first', 'display_name': _private},
      {'visibility': 'list', 'slug': 'a-second'},
    ],
  };
  Map<String, Object?>? body;
  Stream<List<int>> events = _event({
    'type': 'response.completed',
    'response': {
      'output': [_message],
    },
  });
  SiwcFailure? catalogFailure;
  SiwcFailure? streamFailure;

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) async {
    calls.add(uri.toString() == _modelsUrl ? _modelsUrl : 'unexpected GET URI');
    bearers.add(bearer);
    if (catalogFailure case final failure?) throw failure;
    return catalog;
  }

  @override
  Future<T> postStream<T>(
    Uri uri, {
    required String bearer,
    required Map<String, Object?> body,
    required Future<T> Function(Stream<List<int>>) consume,
  }) async {
    calls.add(
      uri.toString() == _responsesUrl ? _responsesUrl : 'unexpected POST URI',
    );
    bearers.add(bearer);
    this.body = body;
    if (streamFailure case final failure?) throw failure;
    return consume(events);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
