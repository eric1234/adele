import 'dart:convert';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/openai_replay.dart';
import 'package:openai_model_provider_backend/src/openai_request_continuity.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart';

const _key = 'openai.requestContinuity.v1';
const _developer = {
  'role': 'developer',
  'content': 'private\u00b5\u{10000}\ud800',
};
const _user = {'role': 'user', 'content': 'secret'};
const _native = {'type': 'reasoning', 'encrypted_content': 'opaque-secret'};
const _comment = {
  'role': 'assistant',
  'phase': 'commentary',
  'content': 'progress',
};
const _call = {
  'type': 'function_call',
  'call_id': 'private-id',
  'arguments': ' {"x": 1} ',
};
const _output = {
  'type': 'function_call_output',
  'call_id': 'private-id',
  'output': 'result',
};
const _items = [_developer, _user, _native, _comment, _call, _output];
const _tool = {
  'name': 'internal',
  'parameters': {'type': 'object'},
};
const _tools = [
  _tool,
  {'name': 'second'},
];
const _body = <String, Object?>{
  'input': _items,
  'tools': _tools,
  'reasoning': {'effort': 'high'},
  'stream': true,
};

ModelProviderAffinity _route([
  ModelProviderNativeEnvelope? state,
  String id = '1cc840af-65fb-44e5-ad89-b466182817e6',
]) => ModelProviderAffinity(id: id, state: state);

void main() {
  late OpenAiContinuity store;
  late Object owner;
  var now = 0;
  setUp(() {
    now = 0;
    store = OpenAiContinuity(elapsedMs: () => now);
    owner = Object();
  });

  (ModelProviderNativeEnvelope, Map<String, Object?>) send(
    ModelProviderAffinity affinity, [
    Map<String, Object?> body = _body,
  ]) {
    final attempt = store.begin(affinity);
    final encoded = jsonEncode(body);
    attempt.capture(body, encoded, owner);
    attempt.submitted(
      profile: OpenAiRequestProfile.siwc,
      sessionIdHeaderSent: true,
    );
    final details = attempt.details(const {}, 1, 0);
    final local = (details[_key] as Map)['local'] as Map<String, Object?>;
    expect(local['requestBytes'], utf8.encode(encoded).length);
    final state = attempt.finish(true)!;
    final evidence = jsonEncode(details);
    for (final marker in [
      affinity.id,
      'private',
      'secret',
      'progress',
      'internal',
      'result',
      'opaque',
      ...state.data.values.cast<String>(),
    ]) {
      expect(evidence.contains(marker), isFalse);
    }
    return (state, local);
  }

  test('append and identical requests preserve exact items and time', () {
    final (first, start) = send(_route(), {
      ..._body,
      'input': [_developer, _user],
    });
    expect(start['status'], 'initial');
    expect(start.containsKey('matchingItems'), false);
    now = 153;
    final (second, match) = send(_route(first));
    expect(match, {
      'profile': 'siwc',
      'sessionIdHeaderSent': true,
      'status': 'match',
      'inputItems': 6,
      'previousInputItems': 2,
      'matchingItems': 2,
      'inputPrefix': true,
      'ownerCompatible': true,
      'intervalMs': 153,
      'instructionsChanged': false,
      'toolsChanged': false,
      'settingsChanged': false,
      'appendedItems': 4,
      'appendedTypes': {
        'reasoning': 1,
        'assistant': 1,
        'function_call': 1,
        'function_call_output': 1,
      },
      'requestBytes': utf8.encode(jsonEncode(_body)).length,
      'reasoningEffort': 'high',
      'httpAttempts': 1,
      'transportRetries': 0,
    });
    final (_, same) = send(_route(second));
    expect(same['status'], 'match');
    expect(same['appendedItems'], 0);
    expect(same['appendedTypes'], isEmpty);
  });

  for (final (index, field, replacement, type) in [
    (0, 'content', 'other', 'developer'),
    (2, 'encrypted_content', 'different', 'reasoning'),
    (3, 'phase', 'final_answer', 'assistant'),
    (4, 'arguments', '{"x":1}', 'function_call'),
    (5, 'call_id', 'other', 'function_call_output'),
    (5, 'output', 'result ', 'function_call_output'),
  ]) {
    test('detects $type $field at $index', () {
      final items = [..._items]
        ..[index] = {..._items[index], field: replacement};
      final (_, local) = send(_route(send(_route()).$1), {
        ..._body,
        'input': items,
      });
      expect(local['status'], 'mismatch');
      expect(local['inputPrefix'], false);
      expect(local['matchingItems'], index);
      expect(local['previousType'], type);
      expect(local['currentType'], type);
      expect(local['instructionsChanged'], index == 0);
      expect(local.containsKey('appendedItems'), false);
    });
  }

  test('detects omission, reordering, truncation and duplication', () {
    for (final (items, common, next) in [
      ([..._items]..removeAt(2), 2, 'assistant'),
      ([_developer, _native, _user, ..._items.skip(3)], 1, 'reasoning'),
      (_items.sublist(0, 3), 3, 'end'),
      ([_developer, ..._items], 1, 'developer'),
    ]) {
      final (_, local) = send(_route(send(_route()).$1), {
        ..._body,
        'input': items,
      });
      expect(local['matchingItems'], common);
      expect(local['currentType'], next);
      expect(local['status'], 'mismatch');
    }
  });

  test('configuration or tools alone can break whole continuity', () {
    for (final (field, value, change) in <(String, Object, String)>[
      ('instructions', 'different', 'instructionsChanged'),
      ('tools', _tools.reversed.toList(), 'toolsChanged'),
      (
        'tools',
        [
          {
            ..._tool,
            'parameters': {'type': 'string'},
          },
          _tools.last,
        ],
        'toolsChanged',
      ),
      (
        'tools',
        [
          {..._tool, 'description': 'changed'},
          _tools.last,
        ],
        'toolsChanged',
      ),
      ('reasoning', {'effort': 'low'}, 'settingsChanged'),
      ('model', 'different', 'settingsChanged'),
      ('parallel_tool_calls', false, 'settingsChanged'),
    ]) {
      final (_, local) = send(_route(send(_route()).$1), {
        ..._body,
        field: value,
      });
      expect(local['inputPrefix'], true);
      expect(local['status'], 'mismatch');
      for (final key in [
        'instructionsChanged',
        'toolsChanged',
        'settingsChanged',
      ]) {
        expect(local[key], key == change);
      }
    }
  });

  test(
    'one-use handles isolate overlapping Sessions and Runs on the same route',
    () {
      final a = send(_route()).$1;
      final b = send(_route(), {
        ..._body,
        'input': [_user],
      }).$1;
      final c = send(_route(null, 'other')).$1;
      expect(send(_route(a, 'other')).$2['status'], 'unavailable');
      expect(send(_route(c, 'other')).$2['status'], 'match');
      expect(send(_route(b)).$2['previousInputItems'], 1);
      expect(send(_route(a)).$2['status'], 'match');
      expect(send(_route(a)).$2['status'], 'unavailable');
    },
  );

  test(
    'lost, malformed, expired, retired and foreign references never fall back',
    () {
      final a = send(_route()).$1;
      store.begin(_route(a)); // No terminal.
      expect(send(_route(a)).$2['status'], 'unavailable');
      final b = send(_route()).$1;
      expect(
        send(
          _route(
            ModelProviderNativeEnvelope(
              kind: b.kind,
              compatibility: {},
              data: {...b.data, 'other': 0},
            ),
          ),
        ).$2['status'],
        'unavailable',
      );
      now += 1800000;
      expect(send(_route(b)).$2['status'], 'unavailable');
      final c = send(_route()).$1;
      owner = Object();
      expect(send(_route(c)).$2['ownerCompatible'], false);
      final d = send(_route()).$1;
      store.clear();
      expect(send(_route(d)).$2['status'], 'unavailable');
      final e = send(_route()).$1;
      store = OpenAiContinuity();
      expect(send(_route(e)).$2['status'], 'unavailable');
    },
  );

  test(
    'capacity and diagnostic failure degrade to unavailable, then recover',
    () {
      final first = send(_route()).$1;
      for (var i = 0; i < 16; i++) {
        send(_route());
      }
      expect(send(_route(first)).$2['status'], 'unavailable');
      final (gap, large) = send(_route(), {
        'input': List.filled(4097, _native),
      });
      expect(large['status'], 'unavailable');
      expect(gap.data, isEmpty);
      final (next, missing) = send(_route(gap));
      expect(missing['status'], 'unavailable');
      expect(send(_route(next)).$2['status'], 'match');
      store = OpenAiContinuity(elapsedMs: () => throw StateError('clock'));
      expect(send(_route()).$2['status'], 'unavailable');
    },
  );

  test(
    'configured API key owner rotation and registration replacement break comparison',
    () async {
      final http = SiwcProviderHttp([for (var i = 0; i < 5; i++) _reply()]);
      var keys = OpenAiApiKeyReplay();
      ModelProviderNativeEnvelope? state;
      for (final (key, expected) in [
        ('a', 'initial'),
        ('a', 'match'),
        ('b', 'unavailable'),
        ('a', 'unavailable'),
        ('new registration', 'unavailable'),
      ]) {
        if (key == 'new registration') {
          keys = OpenAiApiKeyReplay();
          store = OpenAiContinuity();
        }
        final provider = OpenAiModelProvider(
          apiKey: key == 'b' ? 'key-b' : 'key-a',
          httpClient: http,
          apiKeyReplay: keys,
          continuity: store,
        );
        final terminal =
            (await provider.invoke(_request(state)).last).terminal!;
        provider.close();
        expect(_local(terminal)['status'], expected);
        expect(_local(terminal)['profile'], 'officialApiKey');
        expect(_local(terminal)['sessionIdHeaderSent'], isFalse);
        expect(http.requests.last.headers['session_id'] == null, isTrue);
        state = terminal.affinityState;
      }
      expect(http.requests.map((r) => r.body.toString()).toSet(), hasLength(1));
    },
  );

  for (final ending in ['completed', 'incomplete', 'failed']) {
    test(
      'passive evidence on response.$ending is isolated from usage',
      () async {
        final response = SiwcProviderResponse()
          ..send({
            'type': 'response.$ending',
            'response': {
              'status': ending,
              'prompt_cache_key': 'private',
              'profile': 'siwc',
              'sessionIdHeaderSent': true,
              if (ending == 'failed') 'error': {'code': 'failure'},
              if (ending == 'incomplete')
                'incomplete_details': {'reason': 'max_output_tokens'},
              'usage': {
                'input_tokens': 10,
                'input_tokens_details': {
                  'cached_tokens': 0,
                  'cache_write_tokens_details': {'ttl_30m_tokens': 0},
                },
              },
              'service_tier': 'default',
              'reasoning': {'context': 'all_turns', 'effort': 'medium'},
              'prompt_cache_diagnostics': {
                'type': 'cache_hit',
                'comparison_response_id': 'private',
              },
              'input_transformations': [
                {
                  'type': 'reasoning',
                  'id': 'private',
                  'action': 'removed',
                  'reason': 'prefix_mismatch',
                },
              ],
            },
          });
        final http = SiwcProviderHttp([response]);
        final provider = OpenAiModelProvider(apiKey: 'key', httpClient: http);
        addTearDown(provider.close);
        final terminal = (await provider.invoke(_request(null)).last).terminal!;
        expect(terminal.settlement.name, ending);
        expect(terminal.usage!.cacheReadTokens, 0);
        expect(terminal.usage!.cacheWriteTokens, isNull);
        expect(_local(terminal)['profile'], 'officialApiKey');
        expect(_local(terminal)['sessionIdHeaderSent'], isFalse);
        expect(_local(terminal).containsKey('reasoningEffort'), isFalse);
        expect((terminal.usage!.providerDetails[_key] as Map)['reported'], {
          'serviceTier': 'default',
          'reasoningContext': 'all_turns',
          'reasoningEffort': 'medium',
          'promptCacheDiagnosticType': 'cache_hit',
          'inputTransformationCount': 1,
          'reasoningRemovedCount': 1,
          'reasoningRemovedPrefixMismatchCount': 1,
          'cacheWriteTtl30mTokens': 0,
        });
      },
    );
  }

  test(
    'cancellation or missing terminal cannot advance or reuse the baseline',
    () async {
      final pending = SiwcProviderResponse();
      final http = SiwcProviderHttp([
        _reply(),
        pending,
        _reply(),
        SiwcProviderResponse()..end(),
        SiwcProviderResponse()..end(),
        _reply(),
      ]);
      final provider = OpenAiModelProvider(apiKey: 'test', httpClient: http);
      addTearDown(provider.close);
      final first = (await provider.invoke(_request(null)).last).terminal!;
      final cancelled = provider
          .invoke(_request(first.affinityState))
          .listen(null);
      await pending.listening.future;
      await cancelled.cancel();
      final next =
          (await provider.invoke(_request(first.affinityState)).last).terminal!;
      expect(_local(next)['status'], 'unavailable');
      final missing =
          (await provider.invoke(_request(next.affinityState)).last).terminal!;
      expect(missing.failure?.providerCode, 'missing_terminal');
      expect(missing.failure?.providerDetails['httpAttemptCount'], 2);
      expect(missing.usage, isNull);
      final after =
          (await provider.invoke(_request(missing.affinityState)).last)
              .terminal!;
      expect(_local(after)['status'], 'unavailable');
    },
  );
}

ModelProviderRequest _request(ModelProviderNativeEnvelope? state) =>
    ModelProviderRequest(
      model: 'model',
      instructions: 'test',
      input: const [],
      historicalReplay: const [],
      tools: const [],
      toolChoice: ModelProviderToolChoice.auto,
      maxOutputTokens: null,
      reasoningEffort: null,
      providerOptions: const {},
      nativeState: null,
      affinity: _route(state),
    );

SiwcProviderResponse _reply() => SiwcProviderResponse()
  ..send({
    'type': 'response.completed',
    'response': {
      'status': 'completed',
      'usage': {'input_tokens': 10},
    },
  });

Map<String, Object?> _local(ModelProviderTerminal terminal) =>
    (terminal.usage!.providerDetails[_key] as Map)['local']
        as Map<String, Object?>;
