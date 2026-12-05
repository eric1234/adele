import 'dart:convert';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_contract/openai_contract.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart';
import 'support/siwc_tokens.dart';

typedef _Json = Map<String, Object?>;

final _now = DateTime.utc(2030);
const _instructions = 'Use the supplied functions.';
const _schema = {
  'type': 'object',
  'properties': {
    'text': {'type': 'string'},
    'label': {'type': 'string'},
  },
  'required': ['text'],
  'additionalProperties': false,
};
final _tools = [
  for (final name in ['lookup', 'echo'])
    ModelProviderTool(
      name: name,
      description: 'Perform $name.',
      argumentsSchema: _schema,
    ),
];
final _user = _messageInput(ModelProviderMessageRole.user, 'Use both.');
const _commentary = {
  'type': 'message',
  'role': 'assistant',
  'id': 'msg_1',
  'phase': 'commentary',
  'status': 'completed',
  'content': [
    {'type': 'output_text', 'text': 'Checking.', 'annotations': <Object?>[]},
  ],
};
const _reasoning = {
  'type': 'reasoning',
  'id': 'rs_1',
  'encrypted_content': 'opaque-test-ciphertext',
  'summary': [
    {'type': 'summary_text', 'text': 'Compare the results.'},
  ],
  'private_extension': {'opaque': true},
};
const _compaction = {
  'type': 'compaction',
  'id': 'cp_1',
  'encrypted_content': 'opaque-context',
};

void main() {
  late SiwcSession session;
  setUpAll(() async => session = await SiwcTestTokens().session(now: _now));

  OpenAiModelProvider provider(SiwcProviderHttp http) {
    final authHttp = SiwcProviderAuthHttp();
    final auth = SiwcAuth(session, now: () => _now, http: authHttp);
    addTearDown(auth.retire);
    addTearDown(() => expect(authHttp.refreshes, 0));
    final result = OpenAiModelProvider.siwc(
      authorization: auth.bind(),
      httpClient: http,
    );
    addTearDown(result.close);
    return result;
  }

  test(
    'namespaces declarations, publishes only completed proposals, replays ordered native history and correlated outcomes',
    () async {
      final callZ = _call('lookup', 'z', arguments: '{ "text": "abc" }');
      final callA = _call('echo', 'a', arguments: '{"text":"abc","label":"a"}');
      final items = <_Json>[_commentary, callZ, _reasoning, callA, _compaction];
      final first = SiwcProviderResponse()
        ..send({
          'type': 'response.output_item.added',
          'item': {..._reasoning, 'encrypted_content': 'partial-ciphertext'},
        })
        ..send({
          'type': 'response.function_call_arguments.delta',
          'item_id': 'fc_z',
          'delta': '{',
        })
        ..send({
          'type': 'response.function_call_arguments.done',
          'item_id': 'fc_z',
          'arguments': '{}',
        });
      for (final item in items) {
        first.send(_done(item));
      }
      first.send({
        'type': 'response.completed',
        'response': {
          'status': 'completed',
          'output': items,
          'model': 'effective-model',
        },
      });
      final http = SiwcProviderHttp([
        first,
        SiwcProviderResponse()
          ..send(_done(_commentary))
          ..complete(),
      ]);
      final client = provider(http);
      final events = await client.invoke(_request()).toList();
      expect(events.map((e) => e.kind), [
        ...List.filled(items.length, ModelProviderEventKind.output),
        ModelProviderEventKind.terminal,
      ]);
      expect(
        events.last.terminal!.settlement,
        ModelProviderSettlement.completed,
      );
      expect(events.last.terminal!.effectiveModel, 'effective-model');
      final outputs = [for (final event in events) ?event.output];
      expect(outputs.map((o) => o.itemId), [
        'msg_1',
        'fc_z',
        'rs_1',
        'fc_a',
        'cp_1',
      ]);
      expect(outputs[2].nativeMetadata!.data['item'], _reasoning);
      expect(
        outputs[2].nativePresentation!.compactText,
        'Compare the results.',
      );
      expect(outputs[4].nativePresentation, isNull);
      expect(outputs[1].toolProposal!.name, 'lookup');
      expect(outputs[1].toolProposal!.arguments, {'text': 'abc'});
      expect(outputs[3].toolProposal!.name, 'echo');
      expect(outputs[3].toolProposal!.arguments, {'text': 'abc', 'label': 'a'});
      expect(outputs[1].nativeMetadata!.data['namespace'], 'adele');
      expect(outputs[3].nativeMetadata!.data['namespace'], 'adele');
      expect(
        outputs
            .where((o) => o.toolProposal != null)
            .map((o) => o.toolProposal!.callId),
        ['call_z', 'call_a'],
      );

      // Correlation is by provider call ID, not tool name, output item ID, or
      // position. Return results in the caller's chosen order, not proposal order.
      final continuation = await client
          .invoke(
            _request(
              input: [
                _user,
                ...outputs.map(_replay),
                _outcome(outputs[3].toolProposal!.callId, 'echo result'),
                _outcome(outputs[1].toolProposal!.callId, 'lookup result'),
              ],
            ),
          )
          .toList();
      expect(
        continuation.last.terminal!.settlement,
        ModelProviderSettlement.completed,
      );
      expect(continuation.last.terminal!.effectiveModel, isNull);
      final bodies = http.requests
          .map((r) => jsonDecode(r.body.toString()) as _Json)
          .toList();
      const userWire = {
        'type': 'message',
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': 'Use both.'},
        ],
      };
      const developerWire = {'role': 'developer', 'content': _instructions};
      final expected = <String, Object?>{
        'model': 'gpt-6.2-sol',
        'input': [developerWire, userWire],
        'tools': [
          {
            'type': 'namespace',
            'name': 'adele',
            'description': isA<String>().having(
              (s) => s.isNotEmpty,
              'nonempty',
              true,
            ),
            'tools': [
              for (final tool in _tools)
                {
                  'type': 'function',
                  'name': tool.name,
                  'description': tool.description,
                  'parameters': _schema,
                  'strict': false,
                },
            ],
          },
        ],
        'tool_choice': 'auto',
        'parallel_tool_calls': true,
        'store': false,
        'stream': true,
        'reasoning': {'effort': 'medium'},
        'include': ['reasoning.encrypted_content'],
      };
      expect(bodies.first, expected);
      expect(bodies.last, {
        ...expected,
        'input': [
          developerWire,
          userWire,
          ...items,
          {
            'type': 'function_call_output',
            'call_id': 'call_a',
            'output': 'echo result',
          },
          {
            'type': 'function_call_output',
            'call_id': 'call_z',
            'output': 'lookup result',
          },
        ],
      });
    },
  );

  test(
    'empty declarations never produce empty namespaces; disabled declarations stay in the prefix',
    () async {
      for (final tools in [<ModelProviderTool>[], _tools]) {
        for (final choice in ModelProviderToolChoice.values) {
          final http = SiwcProviderHttp([
            SiwcProviderResponse()
              ..send(_done(_commentary))
              ..complete(),
          ]);
          final terminal =
              (await provider(http)
                      .invoke(
                        _request(
                          instructions: '',
                          tools: tools,
                          choice: choice,
                        ),
                      )
                      .last)
                  .terminal!;
          expect(terminal.settlement, ModelProviderSettlement.completed);
          final body =
              jsonDecode(http.requests.single.body.toString()) as _Json;
          expect(body.containsKey('instructions'), isFalse);
          expect(body['input'], hasLength(1));
          expect(body['tool_choice'], choice.name);
          final groups = body['tools']! as List<Object?>;
          expect(groups.length, tools.isEmpty ? 0 : 1);
          if (groups.isNotEmpty) {
            expect((groups.single as _Json)['tools'], hasLength(2));
          }
        }
      }
    },
  );

  test(
    'effort, summaries and encrypted continuation are independent',
    () async {
      for (final (model, effort, expected)
          in <(String, ModelReasoningEffort?, _Json?)>[
            ('gpt-6.2-sol', null, null),
            ('gpt-6.2-sol', ModelReasoningEffort.low, {'effort': 'low'}),
            (
              'gpt-6.2-astra',
              ModelReasoningEffort.medium,
              {'summary': 'auto', 'effort': 'medium'},
            ),
            ('gpt-5.4', null, {'summary': 'auto'}),
            (
              'unknown-advertised-model',
              ModelReasoningEffort.max,
              {'effort': 'max'},
            ),
            (
              'unknown-advertised-model',
              ModelReasoningEffort.none,
              {'effort': 'none'},
            ),
          ]) {
        final http = SiwcProviderHttp([
          SiwcProviderResponse()
            ..send(_done(_commentary))
            ..complete(),
        ]);
        final terminal = (await provider(
          http,
        ).invoke(_request(model: model, effort: effort)).last).terminal!;
        expect(terminal.settlement, ModelProviderSettlement.completed);
        final body = jsonDecode(http.requests.single.body.toString()) as _Json;
        expect(body['model'], model);
        expect(body.containsKey('reasoning'), expected != null);
        expect(body['reasoning'], expected);
        expect(body['include'], ['reasoning.encrypted_content']);
      }
    },
  );

  test('unsupported explicit options fail without starting HTTP', () async {
    final http = SiwcProviderHttp([]);
    final client = provider(http);
    for (final request in [
      _request(maxTokens: 64),
      _request(options: {'previous_response_id': 'not-a-continuation'}),
      _request(nativeState: _envelope(_reasoning)),
      _request(effort: ModelReasoningEffort.none),
    ]) {
      final terminal = (await client.invoke(request).toList()).single.terminal!;
      expect(
        terminal.failure!.kind,
        ModelProviderFailureKind.unsupportedRequest,
      );
    }
    expect(http.urls, isEmpty);
  });

  test(
    'rejects ambiguous declarations and incompatible semantic or native replay before transport',
    () async {
      final http = SiwcProviderHttp([]);
      final client = provider(http);
      final proposal = ModelProviderToolProposal(
        callId: 'call',
        name: 'echo',
        arguments: {'text': 'actual'},
      );
      for (final request in [
        _request(tools: [_tools.first, _tools.first]),
        _request(
          tools: [
            ModelProviderTool(
              name: 'adele.echo',
              description: 'Ambiguous',
              argumentsSchema: _schema,
            ),
          ],
        ),
        for (final fields in <_Json>[
          {'namespace': 'another'},
          {'namespace': 4},
          {'phase': 'commentary'},
          {'namespace': 'adele', 'arguments': '{"text":"different"}'},
          {'namespace': 'adele', 'arguments': 'not JSON'},
        ])
          _request(
            input: [
              ModelProviderInput(
                kind: ModelProviderInputKind.toolProposal,
                message: null,
                toolProposal: proposal,
                toolOutcome: null,
                itemId: 'fc',
                nativeMetadata: ModelProviderNativeEnvelope(
                  kind: 'openai.responses.semantic-item.v1',
                  compatibility: {'version': 1, 'itemType': 'function_call'},
                  data: fields,
                ),
              ),
            ],
          ),
        for (final (item, id) in <(_Json, String?)>[
          ({..._reasoning, 'encrypted_content': true}, null),
          ({'type': 'compaction'}, null),
          (_reasoning, 'wrong-id'),
          ({..._reasoning, 'status': 'in_progress'}, null),
          ({..._reasoning, 'type': 'additional_tools'}, null),
        ])
          _request(
            input: [
              ModelProviderInput(
                kind: ModelProviderInputKind.nativeItem,
                message: null,
                toolProposal: null,
                toolOutcome: null,
                itemId: id,
                nativeMetadata: _envelope(item),
              ),
            ],
          ),
      ]) {
        final terminal =
            (await client.invoke(request).toList()).single.terminal!;
        expect(
          terminal.failure!.kind,
          anyOf(
            ModelProviderFailureKind.invalidRequest,
            ModelProviderFailureKind.unsupportedRequest,
          ),
        );
      }
      expect(http.urls, isEmpty);
    },
  );

  test(
    'never dequalifies, invents a namespace, or admits disabled or non-direct calls',
    () async {
      final call = _call('lookup', '1');
      for (final (item, choice) in <(_Json, ModelProviderToolChoice)>[
        for (final fields in <_Json>[
          {'namespace': null},
          {'namespace': ''},
          {
            'namespace': ['adele'],
          },
          {'namespace': 'foreign'},
          {'name': 'adele.lookup'},
          {'name': 'other'},
          {
            'caller': {'type': 'program', 'caller_id': 'elsewhere'},
          },
          {'async': true},
          {'arguments': '[]'},
          {'arguments': '{'},
          {'call_id': ' '},
        ])
          ({...call, ...fields}, ModelProviderToolChoice.auto),
        (Map.of(call)..remove('namespace'), ModelProviderToolChoice.auto),
        (call, ModelProviderToolChoice.none),
      ]) {
        final http = SiwcProviderHttp([
          SiwcProviderResponse()
            ..send(_done(item))
            ..complete(),
        ]);
        final result = (await provider(
          http,
        ).invoke(_request(choice: choice)).toList()).single;
        expect(result.output, isNull);
        expect(
          result.terminal!.failure!.kind,
          ModelProviderFailureKind.malformedResponse,
        );
        expect(http.requests, hasLength(1));
      }
    },
  );

  test(
    'duplicate call IDs do not become two independently executable proposals',
    () async {
      final http = SiwcProviderHttp([
        SiwcProviderResponse()
          ..send(_done(_call('echo', '1')))
          ..send(_done({..._call('lookup', '2'), 'call_id': 'call_1'}))
          ..complete(),
      ]);
      final events = await provider(http).invoke(_request()).toList();
      expect(events, hasLength(2));
      expect(events.first.output!.toolProposal!.name, 'echo');
      expect(events.last.terminal!.failure!.providerCode, 'duplicate_call_id');
    },
  );

  test(
    'rejects malformed native outputs without publishing replay state',
    () async {
      for (final item in <_Json>[
        {
          ..._reasoning,
          'encrypted_content': ['invalid'],
        },
        {'type': 'compaction'},
        {..._reasoning, 'id': 12},
        {'type': 'additional_tools', 'tools': []},
      ]) {
        final http = SiwcProviderHttp([
          SiwcProviderResponse()
            ..send(_done(item))
            ..complete(),
        ]);
        final result = (await provider(
          http,
        ).invoke(_request()).toList()).single;
        expect(
          result.terminal!.failure!.kind,
          ModelProviderFailureKind.malformedResponse,
        );
      }
    },
  );

  test(
    'a partial call can settle incomplete, never as an authoritative proposal',
    () async {
      final response = SiwcProviderResponse()
        ..send(
          _done({
            ..._call('echo', '1'),
            'status': 'incomplete',
            'arguments': '{',
          }),
        )
        ..send({
          'type': 'response.incomplete',
          'response': {
            'status': 'incomplete',
            'incomplete_details': {'reason': 'max_output_tokens'},
          },
        });
      final terminal = (await provider(
        SiwcProviderHttp([response]),
      ).invoke(_request()).toList()).single.terminal!;
      expect(terminal.settlement, ModelProviderSettlement.incomplete);
      expect(
        terminal.incompleteReason,
        ModelProviderIncompleteReason.outputLimit,
      );
    },
  );

  test(
    'completion requires completed items, not fragments or displaced terminal output',
    () async {
      for (final (prefix, response) in <(List<_Json>, _Json)>[
        (
          [
            {
              'type': 'response.output_text.delta',
              'delta': 'not authoritative',
            },
          ],
          {},
        ),
        (
          [
            _done({..._call('lookup', '1'), 'status': 'incomplete'}),
          ],
          {},
        ),
        (
          [],
          {
            'output': [_commentary],
          },
        ),
        ([_done(_commentary)], {'output': []}),
        (
          [_done(_commentary)],
          {
            'output': [
              {..._commentary, 'id': 'different'},
            ],
          },
        ),
        ([_done(_commentary)], {'status': 'incomplete'}),
        (
          [_done(_commentary)],
          {
            'error': {'code': 'failed'},
          },
        ),
        (
          [_done(_commentary)],
          {
            'incomplete_details': {'reason': 'max_output_tokens'},
          },
        ),
      ]) {
        final script = SiwcProviderResponse();
        prefix.forEach(script.send);
        script.send({'type': 'response.completed', 'response': response});
        final terminal = (await provider(
          SiwcProviderHttp([script]),
        ).invoke(_request()).last).terminal!;
        expect(
          terminal.failure!.kind,
          ModelProviderFailureKind.malformedResponse,
        );
      }
    },
  );
}

ModelProviderInput _messageInput(
  ModelProviderMessageRole role,
  String text, {
  String? id,
  ModelProviderNativeEnvelope? metadata,
}) => ModelProviderInput(
  kind: ModelProviderInputKind.message,
  message: ModelProviderMessage(
    role: role,
    content: [
      ModelProviderContent(kind: ModelProviderContentKind.text, text: text),
    ],
  ),
  toolProposal: null,
  toolOutcome: null,
  itemId: id,
  nativeMetadata: metadata,
);

ModelProviderInput _replay(ModelProviderOutput output) => switch (output.kind) {
  ModelProviderOutputKind.text => _messageInput(
    ModelProviderMessageRole.assistant,
    output.text!,
    id: output.itemId,
    metadata: output.nativeMetadata,
  ),
  ModelProviderOutputKind.nativeItem ||
  ModelProviderOutputKind.toolProposal => ModelProviderInput(
    kind: output.toolProposal == null
        ? ModelProviderInputKind.nativeItem
        : ModelProviderInputKind.toolProposal,
    message: null,
    toolOutcome: null,
    toolProposal: output.toolProposal,
    itemId: output.itemId,
    nativeMetadata: output.nativeMetadata,
  ),
};

ModelProviderInput _outcome(String id, String text) => ModelProviderInput(
  kind: ModelProviderInputKind.toolOutcome,
  message: null,
  toolProposal: null,
  toolOutcome: ModelProviderToolOutcome(
    callId: id,
    status: ModelProviderToolOutcomeStatus.success,
    content: text,
  ),
  itemId: null,
  nativeMetadata: null,
);

ModelProviderRequest _request({
  String instructions = _instructions,
  String model = 'gpt-6.2-sol',
  List<ModelProviderInput>? input,
  List<ModelProviderTool>? tools,
  ModelProviderToolChoice choice = ModelProviderToolChoice.auto,
  ModelReasoningEffort? effort = ModelReasoningEffort.medium,
  int? maxTokens,
  _Json options = const {},
  ModelProviderNativeEnvelope? nativeState,
}) => ModelProviderRequest(
  model: model,
  instructions: instructions,
  input: input ?? [_user],
  tools: tools ?? _tools,
  toolChoice: choice,
  reasoningEffort: effort,
  maxOutputTokens: maxTokens,
  providerOptions: options,
  nativeState: nativeState,
  affinity: null,
);

_Json _done(_Json item) => {'type': 'response.output_item.done', 'item': item};
_Json _call(String name, String id, {String arguments = '{}'}) => {
  'type': 'function_call',
  'status': 'completed',
  'namespace': 'adele',
  'name': name,
  'id': 'fc_$id',
  'call_id': 'call_$id',
  'arguments': arguments,
};
ModelProviderNativeEnvelope _envelope(_Json item) =>
    ModelProviderNativeEnvelope(
      kind: openAiResponsesItemKind,
      compatibility: {'version': openAiResponsesItemVersion},
      data: {'item': item},
    );
