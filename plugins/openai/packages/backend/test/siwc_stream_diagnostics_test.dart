import 'dart:convert';

import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

const _private = 'UNTRUSTED-provider-data';
const _bad = SiwcFailure.malformedResponse;
const _message = {
  'type': 'message',
  'role': 'assistant',
  'content': [
    {'type': 'output_text', 'text': _private},
  ],
};

void main() {
  final now = DateTime.utc(2030);
  late SiwcSession session;
  setUpAll(() async => session = await SiwcTestTokens().session(now: now));

  Future<void> check(
    Stream<List<int>> input, {
    String seen = 'none',
    String? diagnostic,
    SiwcFailure? failure,
  }) async {
    final http = _StreamHttp(input);
    final lines = <String>[];
    final probe = runSiwcProbe(
      http,
      session,
      now: () => now,
      onDiagnostic: (line) {
        if (http.consuming) lines.add(line);
      },
    );
    if (failure != null) {
      await expectLater(probe, throwsA(failure));
    } else {
      expect((await probe).requestedModel, 'test-model');
    }
    // Avoid printing a raw diagnostic in a failed assertion. The complete
    // allowlisted output must match, not just exclude a few known secrets.
    final expected = [
      if (diagnostic != null) 'Probe: stage=$diagnostic',
      'Probe: stage=sse_events condition=summary seen=$seen',
    ];
    expect(
      equals(expected).matches(lines, <Object?, Object?>{}),
      isTrue,
      reason: 'Expected only $expected',
    );
  }

  test(
    'distinguishes framing, event decoding, EOF, and interruption',
    () async {
      for (final (input, diagnostic, failure) in [
        (
          _wire('event: $_private\n\n'),
          'sse_framing condition=premature_eof',
          _bad,
        ),
        (
          _wire('data: $_private\n'),
          'sse_framing condition=unterminated_event',
          _bad,
        ),
        (
          _wire('data: [DONE]\n\n'),
          'sse_framing condition=premature_done',
          _bad,
        ),
        (Stream.value([0xff]), 'sse_framing condition=invalid_utf8', _bad),
        (
          _wire('data: {$_private\n\n'),
          'sse_event condition=invalid_json',
          _bad,
        ),
        (
          _wire('data: ["$_private"]\n\n'),
          'sse_event condition=not_object',
          _bad,
        ),
        (
          _wire(_event({_private: _private})),
          'sse_event condition=invalid_type',
          _bad,
        ),
        (
          Stream<List<int>>.error(const FormatException(_private)),
          'sse_stream condition=interrupted',
          _bad,
        ),
        (
          Stream<List<int>>.error(SiwcFailure.temporary),
          'sse_stream condition=interrupted',
          SiwcFailure.temporary,
        ),
      ]) {
        await check(input, diagnostic: diagnostic, failure: failure);
      }
    },
  );

  test('invalid item and terminal fields identify their source', () async {
    for (final (item, diagnostic) in <(Object?, String)>[
      (_private, 'item_not_object'),
      ({_private: _private}, 'invalid_item_type'),
      ({..._message, 'content': _private}, 'invalid_content'),
      (
        {
          ..._message,
          'content': [_private],
        },
        'part_not_object',
      ),
      (
        {
          ..._message,
          'content': [
            {_private: _private},
          ],
        },
        'invalid_part_type',
      ),
      (
        {
          ..._message,
          'content': [
            {
              'type': 'output_text',
              'text': {_private: _private},
            },
          ],
        },
        'invalid_text',
      ),
    ]) {
      await check(
        _wire(_itemDone(item)),
        seen: 'response.output_item.done',
        diagnostic: 'completed_item condition=$diagnostic',
        failure: _bad,
      );
      await check(
        _wire(
          _completed({
            'output': [item],
          }),
        ),
        seen: 'response.completed',
        diagnostic: 'terminal_output condition=$diagnostic',
        failure: _bad,
      );
    }
    for (final (response, diagnostic) in <(Object?, String)>[
      (_private, 'invalid_response'),
      ({'status': _private}, 'invalid_status'),
      (
        {
          'error': {_private: _private},
        },
        'error_present',
      ),
      ({'incomplete_details': _private}, 'incomplete_details_present'),
      (
        {
          'output': {_private: _private},
        },
        'invalid_output',
      ),
      (
        {
          'output': [_message],
          'model': session.accessToken,
        },
        'invalid_model',
      ),
    ]) {
      await check(
        _wire(_completed(response)),
        seen: 'response.completed',
        diagnostic: 'terminal condition=$diagnostic',
        failure: _bad,
      );
    }
  });

  test('missing text explains why authoritative evidence fell short', () async {
    for (final (item, reason) in [
      ({'type': _private}, 'nonMessage'),
      ({..._message, 'role': _private}, 'nonAssistant'),
      ({..._message, 'status': _private}, 'notCompleted'),
      ({..._message, 'content': <Object?>[]}, 'emptyContent'),
      (
        {
          ..._message,
          'content': [
            {'type': _private},
          ],
        },
        'noOutputText',
      ),
      (
        {
          ..._message,
          'content': [
            {'type': 'refusal', 'refusal': _private},
          ],
        },
        'refusalOnly',
      ),
      (
        {
          ..._message,
          'content': [
            {'type': 'output_text', 'text': '  \n'},
          ],
        },
        'blankOutputText',
      ),
    ]) {
      await check(
        _wire(_itemDone(item) + _completed({})),
        seen: 'response.output_item.done,response.completed',
        diagnostic:
            'terminal condition=no_nonblank_text source=completed_item reason=$reason',
        failure: SiwcFailure.incomplete,
      );
    }
    await check(
      _wire(_itemDone(_message) + _completed({'output': <Object?>[]})),
      seen: 'response.output_item.done,response.completed',
      diagnostic:
          'terminal condition=no_nonblank_text source=terminal_output reason=noItems',
      failure: SiwcFailure.incomplete,
    );
  });

  test(
    'structured failures retain classification, not provider fields',
    () async {
      for (final (payload, type, diagnostic, failure) in [
        (
          {'type': 'error', 'code': _private, _private: session.idToken},
          'error',
          'sse_event condition=error_event',
          SiwcFailure.providerFailure,
        ),
        (
          {
            'type': 'response.failed',
            'response': {
              'error': {
                'code': 'subscription_sharing_usage_limit_exceeded',
                'message': _private,
              },
            },
          },
          'response.failed',
          'terminal condition=response_failed',
          SiwcFailure.rateLimited,
        ),
        (
          {
            'type': 'response.incomplete',
            'response': {_private: _private},
          },
          'response.incomplete',
          'terminal condition=response_incomplete',
          SiwcFailure.incomplete,
        ),
      ]) {
        await check(
          _wire(_event(payload)),
          seen: type,
          diagnostic: diagnostic,
          failure: failure,
        );
      }
    },
  );

  test(
    'many events and adversarial names/keys produce one fixed summary',
    () async {
      final wire = StringBuffer(': $_private\r\nevent: $_private\r\n');
      for (var i = 0; i < 2000; i++) {
        wire.write(
          _event({
            'type': 'response.output_text.delta',
            'delta': '$_private\n${session.accessToken}',
          }),
        );
        wire.write(
          _event({
            'type': '$_private-$i\r\nProbe: forged',
            '$_private-$i': session.registration.subject,
          }),
        );
      }
      // Earlier items may not override terminal output. Within the terminal,
      // validation still stops at the first accepted item.
      wire.write(
        _completed({
          'output': [_message, _private],
          _private: session.idToken,
        }),
      );
      await check(
        _wire(wire.toString()),
        seen: 'response.output_text.delta,other,response.completed',
      );
    },
  );
}

String _event(Map<String, Object?> value) => 'data: ${jsonEncode(value)}\n\n';
String _itemDone(Object? item) =>
    _event({'type': 'response.output_item.done', 'item': item});
String _completed(Object? response) =>
    _event({'type': 'response.completed', 'response': response});
Stream<List<int>> _wire(String text) => Stream.value(utf8.encode(text));

final class _StreamHttp implements SiwcHttp {
  _StreamHttp(this.input);
  final Stream<List<int>> input;
  bool consuming = false;

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) async => {
    'models': [
      {'visibility': 'list', 'slug': 'test-model'},
    ],
  };

  @override
  Future<T> postStream<T>(
    Uri uri, {
    required String bearer,
    required Map<String, Object?> body,
    required Future<T> Function(Stream<List<int>>) consume,
  }) async {
    consuming = true;
    try {
      return await consume(input);
    } finally {
      consuming = false;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
