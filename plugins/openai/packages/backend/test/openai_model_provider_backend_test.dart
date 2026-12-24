import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_contract/openai_contract.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:test/test.dart';

void main() {
  group('OpenAiModelProvider', () {
    test('rejects unusable credentials at construction', () {
      expect(() => OpenAiModelProvider(apiKey: ''), throwsFormatException);
      expect(
        () => OpenAiModelProvider(apiKey: ' fake-key '),
        throwsFormatException,
      );
      expect(
        () => OpenAiModelProvider(apiKey: 'fake\nkey'),
        throwsFormatException,
      );
    });

    test(
      'invalid endpoint query fails through the lazy stream before HTTP',
      () async {
        final provider = OpenAiModelProvider(
          apiKey: 'sentinel-secret',
          endpoint: Uri.parse('https://example.test/responses?token=%FF'),
        );
        addTearDown(provider.close);
        final stream = provider.invoke(_request());
        final terminal = (await stream.toList()).single.terminal!;
        expect(terminal.settlement, ModelProviderSettlement.failed);
        expect(terminal.failure!.providerCode, 'invalid_endpoint_query');
        expect(terminal.failure!.providerDetails['httpAttemptCount'], 0);
        expect(
          terminal.failure!.providerDetails['transportStage'],
          'request_validation',
        );
        expect(
          terminal.failure!.providerMessage,
          'The OpenAI endpoint query is not valid UTF-8.',
        );
      },
    );

    group('API-key Responses', () {
      test(
        'disables strict normalization and preserves optional tool fields',
        () async {
          const Map<String, Object?> schema = <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'kind': <String, Object?>{'type': 'string'},
              'uri': <String, Object?>{'type': 'string'},
              'inlineText': <String, Object?>{'type': 'string'},
            },
            'required': <String>['kind'],
            'additionalProperties': false,
          };
          final ModelProviderTool tool = ModelProviderTool(
            name: 'inspect_resource',
            description: 'Inspect exactly one of uri or inlineText.',
            argumentsSchema: schema,
          );
          const List<Map<String, Object?>> arguments = <Map<String, Object?>>[
            <String, Object?>{
              'kind': 'text',
              'uri': 'file:///tmp/resource.txt',
            },
            <String, Object?>{
              'kind': 'text',
              'inlineText': 'Resource content.',
            },
          ];
          late Map<String, Object?> captured;
          final _FakeServer server = await _FakeServer.start((request) async {
            captured = await _jsonBody(request);
            for (var index = 0; index < arguments.length; index++) {
              _sse(
                request.response,
                _outputDone(<String, Object?>{
                  'type': 'function_call',
                  'id': 'fc_$index',
                  'call_id': 'call_$index',
                  'name': tool.name,
                  'arguments': jsonEncode(arguments[index]),
                }),
              );
            }
            _sse(request.response, _completed('resp_optional'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final List<ModelProviderEvent> events = await provider
              .invoke(_request(tools: <ModelProviderTool>[tool]))
              .toList();

          expect(captured['tools'], <Object?>[
            <String, Object?>{
              'type': 'function',
              'name': tool.name,
              'description': tool.description,
              'parameters': schema,
              'strict': false,
            },
          ]);
          expect(tool.argumentsSchema, schema);
          expect(
            events
                .map((event) => event.output?.toolProposal)
                .whereType<ModelProviderToolProposal>()
                .map((proposal) => proposal.arguments),
            arguments,
          );
          expect(
            events.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
        },
      );
      for (final ModelProviderSettlement settlement
          in <ModelProviderSettlement>[
            ModelProviderSettlement.completed,
            ModelProviderSettlement.incomplete,
            ModelProviderSettlement.refused,
            ModelProviderSettlement.failed,
          ]) {
        test('preserves nullable cache usage on $settlement', () async {
          final List<(Map<String, Object?>, int?, int?)> cases =
              <(Map<String, Object?>, int?, int?)>[
                for (final (Map<String, Object?> details, int? read, int? write)
                    in <(Map<String, Object?>, int?, int?)>[
                      (
                        <String, Object?>{
                          'cached_tokens': 12,
                          'cache_write_tokens': 7,
                        },
                        12,
                        7,
                      ),
                      (
                        <String, Object?>{
                          'cached_tokens': 0,
                          'cache_write_tokens': 0,
                        },
                        0,
                        0,
                      ),
                      (
                        <String, Object?>{
                          'cached_tokens': 12,
                          'cache_write_tokens': 0,
                        },
                        12,
                        0,
                      ),
                      (
                        <String, Object?>{
                          'cached_tokens': 0,
                          'cache_write_tokens': 7,
                        },
                        0,
                        7,
                      ),
                      (<String, Object?>{'cached_tokens': 12}, 12, null),
                      (<String, Object?>{'cache_write_tokens': 7}, null, 7),
                      (<String, Object?>{'cached_tokens': 0}, 0, null),
                      (<String, Object?>{'cache_write_tokens': 0}, null, 0),
                      (
                        <String, Object?>{
                          'cached_tokens': null,
                          'cache_write_tokens': 7,
                        },
                        null,
                        7,
                      ),
                      (
                        <String, Object?>{
                          'cached_tokens': 12,
                          'cache_write_tokens': null,
                        },
                        12,
                        null,
                      ),
                      (
                        <String, Object?>{
                          'cached_tokens': null,
                          'cache_write_tokens': null,
                        },
                        null,
                        null,
                      ),
                      (<String, Object?>{}, null, null),
                      for (final Object invalid in <Object>[-1, '7', 1.5])
                        (
                          <String, Object?>{
                            'cached_tokens': invalid,
                            'cache_write_tokens': invalid,
                          },
                          null,
                          null,
                        ),
                    ])
                  (
                    <String, Object?>{
                      'usage': <String, Object?>{
                        'input_tokens': 30,
                        'output_tokens': 5,
                        'input_tokens_details': details,
                      },
                    },
                    read,
                    write,
                  ),
                (
                  <String, Object?>{
                    'usage': <String, Object?>{'input_tokens_details': null},
                  },
                  null,
                  null,
                ),
                (<String, Object?>{'usage': <String, Object?>{}}, null, null),
                (<String, Object?>{'usage': null}, null, null),
                (<String, Object?>{}, null, null),
              ];
          int index = 0;
          final _FakeServer server = await _FakeServer.start((request) async {
            await request.drain<void>();
            if (settlement == ModelProviderSettlement.refused) {
              _sse(request.response, _outputDone(_refusal('msg_cache', 'No.')));
            }
            _sse(request.response, <String, Object?>{
              'type': switch (settlement) {
                ModelProviderSettlement.incomplete => 'response.incomplete',
                ModelProviderSettlement.failed => 'response.failed',
                _ => 'response.completed',
              },
              'response': <String, Object?>{
                'id': 'resp_cache',
                'incomplete_details': <String, Object?>{
                  'reason': 'max_output_tokens',
                },
                'error': <String, Object?>{
                  'code': 'test_failure',
                  'message': 'Test failure.',
                },
                ...cases[index++].$1,
              },
            });
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          for (final (Map<String, Object?> response, int? read, int? write)
              in cases) {
            final ModelProviderTerminal terminal =
                (await provider.invoke(_request()).toList()).last.terminal!;
            expect(terminal.settlement, settlement);
            expect(terminal.usage?.cacheReadTokens, read);
            expect(terminal.usage?.cacheWriteTokens, write);
            expect(terminal.usage == null, response['usage'] == null);
            expect(terminal.nativeState, isNull);
            expect(terminal.affinityState, isNull);
          }
          expect(index, cases.length);
        });
      }

      test(
        'custom API routes never send Session affinity or change ordered input',
        () async {
          final List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
          final _FakeServer server = await _FakeServer.start((request) async {
            expect(request.headers['session-id'] == null, isTrue);
            expect(request.headers['session_id'] == null, isTrue);
            expect(request.headers.value('x-codex-turn-state'), isNull);
            bodies.add(await _jsonBody(request));
            request.response.headers.set('x-codex-turn-state', 'ignored-token');
            _sse(request.response, _completed('resp_no_affinity'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final List<ModelProviderAffinity?> hints = <ModelProviderAffinity?>[
            null,
            ModelProviderAffinity(
              id: '1cc840af-65fb-44e5-ad89-b466182817e6',
              state: null,
            ),
            ModelProviderAffinity(
              id: 'unused-scope',
              state: ModelProviderNativeEnvelope(
                kind: 'uninterpreted',
                compatibility: <String, Object?>{},
                data: <String, Object?>{},
              ),
            ),
          ];
          for (final ModelProviderAffinity? hint in hints) {
            final ModelProviderTerminal terminal =
                (await provider.invoke(_request(affinity: hint)).toList())
                    .single
                    .terminal!;
            expect(terminal.settlement, ModelProviderSettlement.completed);
            expect(terminal.affinityState == null, hint == null);
            expect(terminal.nativeState, isNull);
            final details =
                terminal.usage!.providerDetails['openai.requestContinuity.v1']
                    as Map;
            final local = details['local'] as Map;
            expect(local['profile'], 'customOrUnknown');
            expect(local['sessionIdHeaderSent'], isFalse);
          }
          expect(bodies, everyElement(bodies.first));
          expect(bodies.first.containsKey('prompt_cache_key'), isFalse);
          expect(bodies.first.containsKey('previous_response_id'), isFalse);
          expect(bodies.first['store'], isFalse);
        },
      );
      for (final bool refused in <bool>[false, true]) {
        test(
          'ignores keepalive before and after ${refused ? 'refusal' : 'text'} output',
          () async {
            int requests = 0;
            final String text = refused ? 'No.' : 'Ready.';
            final _FakeServer server = await _FakeServer.start((request) async {
              requests++;
              await request.drain<void>();
              request.response.headers.set('x-request-id', 'req_keepalive');
              _sse(request.response, <String, Object?>{'type': 'keepalive'});
              _sse(
                request.response,
                _outputDone(
                  refused
                      ? _refusal('msg_keepalive', text)
                      : _message('msg_keepalive', text),
                ),
              );
              _sse(request.response, <String, Object?>{'type': 'keepalive'});
              _sse(request.response, _completed('resp_keepalive'));
              await request.response.close();
            });
            addTearDown(server.close);
            final OpenAiModelProvider provider = _testProvider(server);

            final List<ModelProviderEvent> events = await provider
                .invoke(_request())
                .toList();

            expect(requests, 1);
            expect(events.map((event) => event.kind), <ModelProviderEventKind>[
              ModelProviderEventKind.output,
              ModelProviderEventKind.terminal,
            ]);
            expect(
              events.map((event) => event.observation),
              everyElement(isNull),
            );
            expect(events.first.terminal, isNull);
            expect(events.last.output, isNull);
            final ModelProviderOutput output = events.first.output!;
            expect(output.kind, ModelProviderOutputKind.text);
            expect(output.text, text);
            expect(output.itemId, 'msg_keepalive');
            expect(output.toolProposal, isNull);
            expect(output.nativeMetadata, isNull);
            expect(output.nativePresentation, isNull);
            final ModelProviderTerminal terminal = events.last.terminal!;
            expect(
              terminal.settlement,
              refused
                  ? ModelProviderSettlement.refused
                  : ModelProviderSettlement.completed,
            );
            expect(
              terminal.providerStopReason,
              refused ? 'refusal' : 'completed',
            );
            expect(terminal.incompleteReason, isNull);
            expect(terminal.failure, isNull);
            expect(terminal.nativeState, isNull);
            expect(terminal.responseId, 'resp_keepalive');
            expect(terminal.requestId, 'req_keepalive');
            expect(terminal.effectiveModel, 'test-model-effective');
            expect(terminal.usage?.inputTokens, 11);
            expect(terminal.usage?.outputTokens, 7);
            expect(terminal.usage?.cacheReadTokens, 3);
            expect(terminal.usage?.cacheWriteTokens, isNull);
            expect(terminal.usage?.providerDetails, <String, Object?>{
              'totalTokens': 18,
              'reasoningTokens': 2,
              'openai.requestContinuity.v1': isA<Map<String, Object?>>(),
            });
          },
        );
      }

      for (final (String label, Map<String, Object?> fields)
          in <(String, Map<String, Object?>)>[
            ('absent', <String, Object?>{}),
            ('null', <String, Object?>{'safety_buffering': null}),
            ('false', <String, Object?>{'safety_buffering': false}),
            (
              'empty lists and absent retry',
              <String, Object?>{
                'safety_buffering': <String, Object?>{
                  'use_cases': <String>[],
                  'reasons': <String>[],
                },
              },
            ),
            (
              'null retry',
              <String, Object?>{
                'safety_buffering': <String, Object?>{
                  ..._safetyBuffering(),
                  'retry_model': null,
                },
              },
            ),
            (
              'active',
              <String, Object?>{'safety_buffering': _safetyBuffering()},
            ),
          ]) {
        test('safety $label preserves ordinary events', () async {
          var requests = 0;
          final _FakeServer server = await _FakeServer.start((request) async {
            requests++;
            await request.drain<void>();
            _sse(request.response, <String, Object?>{
              'type': 'response.created',
              ...fields,
            });
            _sse(request.response, <String, Object?>{
              'type': 'response.output_text.delta',
              'delta': 'Streaming.',
              ...fields,
            });
            _sse(request.response, <String, Object?>{
              ..._outputDone(_message('msg_safety', 'Authoritative.')),
              ...fields,
            });
            _sse(request.response, <String, Object?>{
              ..._completed('resp_safety'),
              ...fields,
            });
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final events = await provider.invoke(_request()).toList();
          expect(requests, 1);
          expect(events.map((event) => event.kind), <ModelProviderEventKind>[
            ModelProviderEventKind.observation,
            ModelProviderEventKind.output,
            ModelProviderEventKind.terminal,
          ]);
          expect(events.first.observation!.textDelta, 'Streaming.');
          expect(events[1].output!.text, 'Authoritative.');
          expect(
            events.last.terminal!.settlement,
            ModelProviderSettlement.completed,
          );
          expect(events.last.terminal!.responseId, 'resp_safety');
          expect(events.last.terminal!.failure, isNull);
        });
      }

      for (final bool withOutput in <bool>[false, true]) {
        for (final String ending in <String>[
          'completed',
          'failed',
          'incomplete',
          'error',
          'eof',
        ]) {
          test(
            'metadata and safety buffering with output=$withOutput preserves $ending',
            () async {
              final Map<String, Object?> message = _message(
                'msg_metadata',
                'Authoritative text.',
              );
              final Map<String, Object?> call = <String, Object?>{
                'type': 'function_call',
                'id': 'fc_metadata',
                'call_id': 'call_metadata',
                'name': 'inspect_resource',
                'arguments': '{"resource":"test"}',
                'status': 'completed',
              };
              final List<Map<String, Object?>> requests =
                  <Map<String, Object?>>[];
              final _FakeServer server = await _FakeServer.start((
                request,
              ) async {
                expect(
                  request.headers.value(HttpHeaders.authorizationHeader),
                  'Bearer fake-openai-key',
                );
                expect(request.headers.value('ChatGPT-Account-ID'), isNull);
                expect(request.headers.value('x-codex-turn-state'), isNull);
                requests.add(await _jsonBody(request));
                request.response.headers.set('x-request-id', 'req_metadata');
                if (requests.length > 1 && ending == 'completed') {
                  _sse(request.response, _completed('resp_replay'));
                  await request.response.close();
                  return;
                }
                _sse(request.response, <String, Object?>{
                  'type': 'response.metadata',
                });
                _sse(request.response, <String, Object?>{
                  'type': 'response.metadata',
                  'metadata': null,
                });
                for (final Object? moderation in <Object?>[
                  null,
                  'PRIVATE-METADATA',
                  <Object?>[],
                ]) {
                  _sse(request.response, <String, Object?>{
                    'type': 'response.metadata',
                    'metadata': <String, Object?>{
                      'openai_chatgpt_moderation_metadata': moderation,
                    },
                  });
                }
                _sse(request.response, _responseMetadata());
                // Both forms are sideband, even with inactive top-level markers.
                for (final Object? marker in <Object?>[
                  null,
                  false,
                  _safetyBuffering(),
                ]) {
                  _sse(request.response, <String, Object?>{
                    ..._responseMetadata(),
                    'safety_buffering': marker,
                    'metadata': <String, Object?>{
                      'type': 'safety_buffering',
                      ..._safetyBuffering(),
                      'retry_model': null,
                    },
                  });
                }
                _sse(request.response, <String, Object?>{
                  'type': 'response.metadata',
                  'metadata': <String, Object?>{
                    'type': 'safety_buffering',
                    'use_cases': <String>[],
                    'reasons': <String>[],
                  },
                });
                if (withOutput) {
                  _sse(request.response, <String, Object?>{
                    'type': 'response.output_text.delta',
                    'item_id': 'msg_metadata',
                    'delta': 'Streaming ',
                    'safety_buffering': _safetyBuffering(),
                  });
                  _sse(request.response, _responseMetadata());
                  _sse(request.response, <String, Object?>{
                    'type': 'response.output_text.delta',
                    'item_id': 'msg_metadata',
                    'delta': 'observation.',
                  });
                  _sse(request.response, <String, Object?>{
                    'type': 'response.metadata',
                    'metadata': <String, Object?>{
                      'type': 'safety_buffering',
                      ..._safetyBuffering(),
                    },
                  });
                  _sse(request.response, _outputDone(message));
                  _sse(request.response, _responseMetadata());
                  _sse(request.response, <String, Object?>{
                    ..._outputDone(call),
                    'safety_buffering': _safetyBuffering(),
                  });
                  _sse(request.response, _responseMetadata());
                }
                _sse(request.response, <String, Object?>{
                  ..._responseMetadata(),
                  'safety_buffering': _safetyBuffering(),
                });
                if (ending == 'error') {
                  _sse(request.response, <String, Object?>{
                    'type': 'error',
                    'code': 'test_failure',
                    'message': 'Test failure.',
                    'safety_buffering': _safetyBuffering(),
                  });
                } else if (ending != 'eof') {
                  _sse(request.response, <String, Object?>{
                    'type': 'response.$ending',
                    'safety_buffering': _safetyBuffering(),
                    'response': _response(
                      'resp_metadata',
                      extra: <String, Object?>{
                        'incomplete_details': <String, Object?>{
                          'reason': 'content_filter',
                        },
                        'error': <String, Object?>{
                          'code': 'test_failure',
                          'message': 'Test failure.',
                        },
                      },
                    ),
                  });
                }
                await request.response.close();
              });
              addTearDown(server.close);
              final OpenAiModelProvider provider = _testProvider(server);
              final List<ModelProviderEvent> events = await provider
                  .invoke(_request())
                  .toList();
              expect(
                events.map((event) => event.kind),
                <ModelProviderEventKind>[
                  if (withOutput) ...<ModelProviderEventKind>[
                    ModelProviderEventKind.observation,
                    ModelProviderEventKind.observation,
                    ModelProviderEventKind.output,
                    ModelProviderEventKind.output,
                  ],
                  ModelProviderEventKind.terminal,
                ],
              );
              final List<ModelProviderOutput> outputs = events
                  .map((event) => event.output)
                  .whereType<ModelProviderOutput>()
                  .toList();
              if (withOutput) {
                expect(
                  events.take(2).map((event) => event.observation!.textDelta),
                  <String>['Streaming ', 'observation.'],
                );
                expect(outputs.first.kind, ModelProviderOutputKind.text);
                expect(outputs.first.text, 'Authoritative text.');
                expect(outputs.last.kind, ModelProviderOutputKind.toolProposal);
                expect(outputs.last.toolProposal!.callId, 'call_metadata');
                expect(outputs.last.toolProposal!.name, 'inspect_resource');
                expect(outputs.last.toolProposal!.arguments, <String, Object?>{
                  'resource': 'test',
                });
              }
              expect(
                outputs.map((output) => output.nativeMetadata),
                everyElement(isNull),
              );
              expect(
                outputs.map((output) => output.nativePresentation),
                everyElement(isNull),
              );
              final ModelProviderTerminal terminal = events.last.terminal!;
              expect(terminal.settlement, switch (ending) {
                'completed' => ModelProviderSettlement.completed,
                'incomplete' => ModelProviderSettlement.incomplete,
                _ => ModelProviderSettlement.failed,
              });
              expect(terminal.requestId, 'req_metadata');
              expect(terminal.nativeState, isNull);
              expect(terminal.affinityState, isNull);
              expect(terminal.failure?.providerMessage, switch (ending) {
                'eof' =>
                  'The OpenAI response ended before a semantic terminal.',
                'failed' || 'error' => 'Test failure.',
                _ => null,
              });
              final bool retried = ending == 'eof' && !withOutput;
              expect(
                terminal.failure?.providerDetails,
                terminal.failure == null
                    ? isNull
                    : <String, Object?>{
                        'transportStage': 'sse',
                        'cause': ending == 'eof'
                            ? 'premature_eof'
                            : 'provider_terminal',
                        'httpAttemptCount': retried ? 2 : 1,
                        'transportRetryCount': retried ? 1 : 0,
                        'outputPublished': withOutput,
                      },
              );
              expect(terminal.failure?.providerCode, switch (ending) {
                'eof' => 'missing_terminal',
                'failed' || 'error' => 'test_failure',
                _ => null,
              });
              expect(terminal.failure?.kind, switch (ending) {
                'eof' => ModelProviderFailureKind.malformedResponse,
                'failed' || 'error' => ModelProviderFailureKind.providerFailure,
                _ => null,
              });
              if (ending == 'incomplete') {
                expect(
                  terminal.incompleteReason,
                  ModelProviderIncompleteReason.other,
                );
                expect(terminal.providerStopReason, 'content_filter');
              }
              if (ending != 'eof' && ending != 'error') {
                expect(terminal.responseId, 'resp_metadata');
                expect(terminal.effectiveModel, 'test-model-effective');
                expect(terminal.usage!.inputTokens, 11);
                expect(terminal.usage!.providerDetails, <String, Object?>{
                  'totalTokens': 18,
                  'reasoningTokens': 2,
                  'openai.requestContinuity.v1': isA<Map<String, Object?>>(),
                });
              }
              if (ending == 'completed') {
                await provider
                    .invoke(
                      _request(
                        input: <ModelProviderInput>[
                          _userInput(),
                          ...outputs.map(_replay),
                        ],
                      ),
                    )
                    .toList();
                expect(
                  (requests.last['input']! as List<Object?>).skip(1),
                  withOutput ? <Object?>[message, call] : isEmpty,
                );
              }
              expect(
                requests,
                hasLength(ending == 'completed' || retried ? 2 : 1),
              );
              expect(jsonEncode(requests), isNot(contains('PRIVATE-METADATA')));
              expect(
                requests.map((body) => body['model']),
                everyElement('test-model'),
              );
            },
          );
        }
      }

      for (final (String label, Map<String, Object?> event, String code)
          in <(String, Map<String, Object?>, String)>[
            for (final Object safety in <Object>[
              true,
              42,
              'PRIVATE-METADATA',
              <Object?>[],
              <String, Object?>{},
              <String, Object?>{'use_cases': <String>[]},
              <String, Object?>{'reasons': <String>[]},
              for (final String key in <String>['use_cases', 'reasons'])
                for (final Object? value in <Object?>[
                  null,
                  false,
                  'PRIVATE-METADATA',
                  <String, Object?>{},
                  <Object?>['PRIVATE-METADATA', 42],
                  <Object?>[null],
                ])
                  <String, Object?>{..._safetyBuffering(), key: value},
              for (final Object value in <Object>[
                true,
                42,
                <String>[],
                <String, Object?>{},
              ])
                <String, Object?>{..._safetyBuffering(), 'retry_model': value},
            ])
              for (final String type in <String>[
                'response.metadata',
                'response.output_text.delta',
                'response.completed',
              ])
                (
                  'malformed safety $safety on $type',
                  <String, Object?>{
                    'type': type,
                    'delta': 'Must not publish.',
                    'response': _response('resp_safety'),
                    'safety_buffering': safety,
                  },
                  'invalid_safety_metadata',
                ),
            for (final Map<String, Object?> safety in <Map<String, Object?>>[
              <String, Object?>{},
              <String, Object?>{'use_cases': <String>[]},
              <String, Object?>{'reasons': <String>[]},
              for (final String key in <String>[
                'use_cases',
                'reasons',
                'retry_model',
              ])
                <String, Object?>{..._safetyBuffering(), key: 42},
            ])
              for (final Object? marker in <Object?>[
                null,
                false,
                _safetyBuffering(),
              ])
                (
                  'malformed typed safety $safety with marker $marker',
                  <String, Object?>{
                    'type': 'response.metadata',
                    'safety_buffering': marker,
                    'metadata': <String, Object?>{
                      'type': 'safety_buffering',
                      ...safety,
                    },
                  },
                  'invalid_safety_metadata',
                ),
            for (final Object? type in <Object?>['PRIVATE-METADATA', null, 42])
              (
                'unknown metadata type $type',
                <String, Object?>{
                  'type': 'response.metadata',
                  'metadata': <String, Object?>{'type': type},
                },
                'unsupported_response_metadata',
              ),
            (
              'malformed metadata',
              <String, Object?>{
                'type': 'response.metadata',
                'metadata': 'PRIVATE-METADATA',
              },
              'invalid_response_metadata',
            ),
            for (final String type in <String>[
              'future_item',
              'web_search_call',
              'file_search_call',
              'computer_call',
              'code_interpreter_call',
              'custom_tool_call',
              'mcp_call',
            ])
              (
                'authoritative $type',
                _outputDone(<String, Object?>{'type': type}),
                type == 'future_item'
                    ? 'unsupported_output_item'
                    : 'provider_hosted_tool_output',
              ),
            (
              'malformed function call',
              _outputDone(<String, Object?>{'type': 'function_call'}),
              'missing_call_id',
            ),
          ]) {
        test('metadata preserves rejection of $label', () async {
          final _FakeServer server = await _FakeServer.start((request) async {
            await request.drain<void>();
            _sse(request.response, _responseMetadata());
            _sse(request.response, <String, Object?>{
              'safety_buffering': _safetyBuffering(),
              ...event,
            });
            _sse(
              request.response,
              _outputDone(_message('unreachable', 'Must not publish.')),
            );
            _sse(request.response, _completed('unreachable'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final ModelProviderEvent result =
              (await provider.invoke(_request()).toList()).single;
          expect(result.kind, ModelProviderEventKind.terminal);
          final ModelProviderTerminal terminal = result.terminal!;
          expect(terminal.settlement, ModelProviderSettlement.failed);
          expect(
            terminal.failure!.kind,
            ModelProviderFailureKind.malformedResponse,
          );
          expect(terminal.failure!.providerCode, code);
          if (code == 'invalid_safety_metadata') {
            expect(
              terminal.failure!.providerMessage,
              'OpenAI safety-buffering metadata has an invalid shape.',
            );
          }
          expect(
            terminal.failure!.providerMessage,
            isNot(contains('PRIVATE-METADATA')),
          );
          expect(terminal.failure!.providerDetails, <String, Object?>{
            'transportStage': 'sse',
            'cause': 'invalid_sse',
            'httpAttemptCount': 1,
            'transportRetryCount': 0,
            'outputPublished': false,
          });
          expect(terminal.nativeState, isNull);
          expect(terminal.affinityState, isNull);
        });
      }

      // Exact sideband recognition must not relax the strict default.
      for (final String type in <String>[
        'test.unknown-event',
        'keepalive.extra',
        'test.keepalive',
        'response.metadata.extra',
      ]) {
        test('rejects unknown top-level event $type', () async {
          int requests = 0;
          final _FakeServer server = await _FakeServer.start((request) async {
            requests++;
            await request.drain<void>();
            _sse(
              request.response,
              _outputDone(_message('msg_before', 'Ready.')),
            );
            _sse(request.response, <String, Object?>{
              'type': type,
              'safety_buffering': _safetyBuffering(),
            });
            _sse(request.response, _completed('resp_after'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);

          final List<ModelProviderEvent> events = await provider
              .invoke(_request())
              .toList();

          expect(requests, 1);
          expect(events.map((event) => event.kind), <ModelProviderEventKind>[
            ModelProviderEventKind.output,
            ModelProviderEventKind.terminal,
          ]);
          expect(events.first.output?.text, 'Ready.');
          final ModelProviderTerminal terminal = events.last.terminal!;
          expect(terminal.settlement, ModelProviderSettlement.failed);
          expect(
            terminal.failure?.kind,
            ModelProviderFailureKind.malformedResponse,
          );
          expect(terminal.failure?.providerCode, 'unsupported_event');
          expect(
            terminal.failure?.providerMessage,
            'Unsupported authoritative OpenAI event: $type.',
          );
        });
      }

      for (final (String model, bool supported) in <(String, bool)>[
        ('gpt-6-astra', true),
        ('gpt-5.6-sol', true),
        ('gpt-5.6-terra', true),
        ('gpt-5.6-luna', true),
        ('gpt-5.5', true),
        ('gpt-5.4', true),
        ('gpt-4.1', false),
        ('gpt-4.1-mini', false),
        ('gpt-4.1-2025-04-14', false),
        ('gpt-6-astra-unverified', false),
        ('gpt-5.4-mini', false),
        ('unknown-model', false),
      ]) {
        test('reasoning effort and summary policy for $model', () async {
          late Map<String, Object?> captured;
          int attempts = 0;
          final _FakeServer server = await _FakeServer.start((request) async {
            attempts++;
            expect(request.method, 'POST');
            expect(request.uri.path, '/v1/responses');
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer fake-openai-key',
            );
            expect(request.headers.value('ChatGPT-Account-ID'), isNull);
            expect(request.headers.value('session-id'), isNull);
            expect(request.headers.value('x-codex-turn-state'), isNull);
            captured = await _jsonBody(request);
            _sse(
              request.response,
              _outputDone(_message('msg_policy', 'Ready.')),
            );
            _sse(request.response, _completed('resp_policy'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          const efforts = <(ModelReasoningEffort?, String?)>[
            (null, null),
            (ModelReasoningEffort.none, 'none'),
            (ModelReasoningEffort.minimal, 'minimal'),
            (ModelReasoningEffort.low, 'low'),
            (ModelReasoningEffort.medium, 'medium'),
            (ModelReasoningEffort.high, 'high'),
            (ModelReasoningEffort.xhigh, 'xhigh'),
            (ModelReasoningEffort.max, 'max'),
          ];
          final Map<String, Object?> nativeItem = _reasoning(
            'rs_replay',
            'ENCRYPTED-REPLAY',
            summary: <String>['Prior summary.'],
          );
          for (final (ModelReasoningEffort? effort, String? wireEffort)
              in efforts) {
            final List<ModelProviderEvent> events = await provider
                .invoke(
                  _request(
                    model: model,
                    reasoningEffort: effort,
                    input: <ModelProviderInput>[
                      _userInput(),
                      ModelProviderInput(
                        kind: ModelProviderInputKind.nativeItem,
                        message: null,
                        toolProposal: null,
                        toolOutcome: null,
                        itemId: 'rs_replay',
                        nativeMetadata: ModelProviderNativeEnvelope(
                          kind: openAiResponsesItemKind,
                          compatibility: const <String, Object?>{
                            'version': openAiResponsesItemVersion,
                          },
                          data: <String, Object?>{'item': nativeItem},
                        ),
                      ),
                    ],
                    toolChoice: ModelProviderToolChoice.none,
                    maxOutputTokens: 42,
                  ),
                )
                .toList();

            expect(
              events.last.terminal?.settlement,
              ModelProviderSettlement.completed,
            );
            expect(captured, <String, Object?>{
              'model': model,
              'instructions': 'Follow test instructions.',
              'input': <Object?>[
                <String, Object?>{
                  'type': 'message',
                  'role': 'user',
                  'content': <Object?>[
                    <String, Object?>{
                      'type': 'input_text',
                      'text': 'Inspect this.',
                    },
                  ],
                },
                nativeItem,
              ],
              'tools': <Object?>[
                <String, Object?>{
                  'type': 'function',
                  'name': 'inspect_resource',
                  'description': 'Inspect a resource.',
                  'parameters': <String, Object?>{'type': 'object'},
                  'strict': false,
                },
              ],
              'tool_choice': 'none',
              'parallel_tool_calls': true,
              'max_output_tokens': 42,
              if (supported || wireEffort != null)
                'reasoning': <String, Object?>{
                  if (supported) 'summary': 'auto',
                  'effort': ?wireEffort,
                },
              'include': <String>['reasoning.encrypted_content'],
              'store': false,
              'stream': true,
            }, reason: 'reasoningEffort: $effort');
          }
          expect(attempts, efforts.length);
        });
      }

      for (final (
            String model,
            ModelReasoningEffort? effort,
            String parameter,
            Map<String, Object?> reasoning,
          )
          in <(String, ModelReasoningEffort?, String, Map<String, Object?>)>[
            (
              'gpt-6-astra',
              null,
              'reasoning.summary',
              <String, Object?>{'summary': 'auto'},
            ),
            (
              'gpt-6-astra',
              ModelReasoningEffort.none,
              'reasoning.effort',
              <String, Object?>{'summary': 'auto', 'effort': 'none'},
            ),
            (
              'unknown-model',
              ModelReasoningEffort.max,
              'reasoning.effort',
              <String, Object?>{'effort': 'max'},
            ),
          ]) {
        test('does not retry rejected $parameter for $model', () async {
          int attempts = 0;
          final _FakeServer server = await _FakeServer.start((request) async {
            attempts++;
            final body = await _jsonBody(request);
            expect(body['model'], model);
            expect(body['reasoning'], reasoning);
            request.response.statusCode = HttpStatus.badRequest;
            request.response.write(
              jsonEncode(<String, Object?>{
                'error': <String, Object?>{
                  'code': 'unsupported_parameter',
                  'message': '$parameter is not supported.',
                  'param': parameter,
                },
              }),
            );
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final List<ModelProviderEvent> events = await provider
              .invoke(_request(model: model, reasoningEffort: effort))
              .toList();

          expect(attempts, 1);
          expect(events, hasLength(1));
          expect(events.single.kind, ModelProviderEventKind.terminal);
          expect(
            events.single.terminal!.settlement,
            ModelProviderSettlement.failed,
          );
          expect(
            events.single.terminal?.failure?.kind,
            ModelProviderFailureKind.invalidRequest,
          );
          expect(
            events.single.terminal?.failure?.providerCode,
            'unsupported_parameter',
          );
          expect(
            events.single.terminal!.failure!.providerDetails,
            containsPair('httpAttemptCount', 1),
          );
          expect(
            events.single.terminal!.failure!.providerDetails,
            containsPair('transportRetryCount', 0),
          );
        });
      }

      test('effort does not enable provider options', () async {
        int attempts = 0;
        final _FakeServer server = await _FakeServer.start((request) async {
          attempts++;
          await request.drain<void>();
          _sse(request.response, _completed('resp_unexpected'));
          await request.response.close();
        });
        addTearDown(server.close);
        final provider = _testProvider(server);
        for (final ModelReasoningEffort? effort in <ModelReasoningEffort?>[
          null,
          ModelReasoningEffort.high,
        ]) {
          for (final options in <Map<String, Object?>>[
            <String, Object?>{'x': true},
            <String, Object?>{
              'reasoning': <String, Object?>{'effort': 'low'},
            },
          ]) {
            final event =
                (await provider
                        .invoke(
                          _request(
                            reasoningEffort: effort,
                            providerOptions: options,
                          ),
                        )
                        .toList())
                    .single;
            expect(event.kind, ModelProviderEventKind.terminal);
            expect(event.terminal!.settlement, ModelProviderSettlement.failed);
            final failure = event.terminal!.failure!;
            expect(failure.kind, ModelProviderFailureKind.unsupportedRequest);
            expect(failure.providerCode, 'unsupported_provider_options');
            expect(
              failure.providerMessage,
              'OpenAI provider options are not supported in this phase.',
            );
            expect(
              failure.providerDetails,
              containsPair('httpAttemptCount', 0),
            );
          }
        }
        expect(attempts, 0);
      });

      test(
        'preserves declined reasoning and compaction as native evidence',
        () async {
          final List<Map<String, Object?>> items = <Map<String, Object?>>[
            _reasoning('rs_empty', 'ENCRYPTED-EMPTY'),
            <String, Object?>{
              'type': 'reasoning',
              'id': 'rs_missing',
              'encrypted_content': 'ENCRYPTED-MISSING',
              'text': 'HIDDEN-TEXT',
              'content': <Object?>[
                <String, Object?>{'text': 'HIDDEN-CONTENT'},
              ],
            },
            for (final (String label, Object? summary) in <(String, Object?)>[
              ('null', null),
              ('string', 'HIDDEN-SUMMARY'),
              (
                'blank',
                <Object?>[
                  <String, Object?>{'type': 'summary_text', 'text': ' \n\t '},
                ],
              ),
              (
                'malformed',
                <Object?>[
                  <String, Object?>{'type': 'summary_text', 'text': 'Visible.'},
                  <String, Object?>{'type': 'summary_text', 'text': 42},
                ],
              ),
              (
                'unknown',
                <Object?>[
                  <String, Object?>{
                    'type': 'unknown',
                    'text': 'HIDDEN-SUMMARY',
                  },
                ],
              ),
              (
                'nested',
                <Object?>[
                  <String, Object?>{
                    'type': 'summary_text',
                    'text': <String, Object?>{'text': 'HIDDEN-SUMMARY'},
                  },
                ],
              ),
              (
                'over-budget',
                <Object?>[
                  <String, Object?>{
                    'type': 'summary_text',
                    'text': List<String>.filled(262145, ' ').join(),
                  },
                ],
              ),
            ])
              <String, Object?>{
                ..._reasoning('rs_$label', 'ENCRYPTED-$label'),
                'summary': summary,
                'unknown': <String, Object?>{
                  'private': <Object?>['PRIVATE-STATE', summary],
                },
              },
            <String, Object?>{
              'type': 'compaction',
              'id': 'compact_1',
              'encrypted_content': 'ENCRYPTED-COMPACTION',
              'unknown': <String, Object?>{'text': 'HIDDEN-COMPACTION'},
              'summary': <Object?>[
                <String, Object?>{
                  'type': 'summary_text',
                  'text': 'Compaction must not become a reasoning summary.',
                },
              ],
            },
          ];
          final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
          final _FakeServer server = await _FakeServer.start((request) async {
            requests.add(await _jsonBody(request));
            if (requests.length == 1) {
              for (final Map<String, Object?> item in items) {
                _sse(request.response, _outputDone(item));
              }
            } else {
              _sse(
                request.response,
                _outputDone(_message('msg_done', 'Done.')),
              );
            }
            _sse(request.response, _completed('resp_native'));
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = _testProvider(server);
          final List<ModelProviderEvent> first = await provider
              .invoke(_request(model: 'gpt-6-astra'))
              .toList();
          final List<ModelProviderOutput> outputs = first
              .map((event) => event.output)
              .whereType<ModelProviderOutput>()
              .toList();
          expect(first, hasLength(items.length + 1));
          expect(
            first.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
          expect(outputs, hasLength(items.length));
          for (int index = 0; index < outputs.length; index++) {
            expect(outputs[index].kind, ModelProviderOutputKind.nativeItem);
            expect(outputs[index].text, isNull);
            expect(outputs[index].nativePresentation, isNull);
            expect(
              outputs[index].nativeMetadata!.kind,
              openAiResponsesItemKind,
            );
            expect(
              outputs[index].nativeMetadata!.compatibility,
              <String, Object?>{'version': openAiResponsesItemVersion},
            );
            expect(outputs[index].nativeMetadata!.data, <String, Object?>{
              'item': items[index],
            });
            expect(
              () =>
                  (outputs[index].nativeMetadata!.data['item']!
                          as Map<String, Object?>)['encrypted_content'] =
                      'Changed.',
              throwsUnsupportedError,
            );
          }
          final List<ModelProviderEvent> second = await provider
              .invoke(
                _request(
                  model: 'gpt-6-astra',
                  input: <ModelProviderInput>[
                    _userInput(),
                    ...outputs.map(_replay),
                  ],
                ),
              )
              .toList();
          expect(
            second.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
          expect((requests[1]['input']! as List<Object?>).skip(1), items);
        },
      );
    });

    test('does not follow redirects from the configured endpoint', () async {
      var targetRequests = 0;
      final target = await _FakeServer.start((request) async {
        targetRequests++;
        await request.drain<void>();
        await request.response.close();
      });
      addTearDown(target.close);
      final server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.seeOther;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          target.responsesUri,
        );
        await request.response.close();
      });
      addTearDown(server.close);

      final events = await _testProvider(server).invoke(_request()).toList();
      final failure = events.single.terminal!.failure!;
      expect(failure.providerCode, 'http_303');
      expect(failure.providerDetails['httpAttemptCount'], 1);
      expect(targetRequests, 0);
    });

    test('allows HTTPS and loopback HTTP endpoints only', () {
      final List<OpenAiModelProvider> allowed = <OpenAiModelProvider>[
        OpenAiModelProvider(apiKey: 'fake-openai-key'),
        OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('https://example.test/v1/responses'),
        ),
        OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('http://localhost:8080/v1/responses'),
        ),
        OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('http://127.0.0.1:8080/v1/responses'),
        ),
        OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('http://[::1]:8080/v1/responses'),
        ),
      ];
      addTearDown(() {
        for (final OpenAiModelProvider provider in allowed) {
          provider.close();
        }
      });

      expect(
        () => OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('http://example.test/v1/responses'),
        ),
        throwsArgumentError,
      );
    });

    test('lowers request and preserves streamed/completed authority', () async {
      late Map<String, Object?> captured;
      final _FakeServer server = await _FakeServer.start((request) async {
        expect(request.uri.path, '/v1/responses');
        expect(request.method, 'POST');
        expect(
          request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer fake-openai-key',
        );
        captured = await _jsonBody(request);
        final HttpResponse response = request.response;
        response.statusCode = HttpStatus.ok;
        response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        response.headers.set('x-request-id', 'req_test');
        response.write(': comment\r\n');
        response.write('event: ignored\r\n');
        response.write('data: {"type":"response.output_text.delta",\r\n');
        response.write('data: "delta":" "}\r\n\r\n');
        _sse(response, _outputDone(_message('msg_1', 'authoritative')));
        _sse(response, _completed('resp_1'));
        await response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);
      final List<ModelProviderEvent> events = await provider
          .invoke(_request(maxOutputTokens: 42))
          .toList();

      expect(captured['model'], 'test-model');
      expect(captured['instructions'], 'Follow test instructions.');
      expect(captured['store'], isFalse);
      expect(captured['stream'], isTrue);
      expect(captured['max_output_tokens'], 42);
      expect(captured['tool_choice'], 'auto');
      expect(captured['parallel_tool_calls'], isTrue);
      expect(captured['include'], <Object?>['reasoning.encrypted_content']);
      expect(captured['tools'], <Object?>[
        <String, Object?>{
          'type': 'function',
          'name': 'inspect_resource',
          'description': 'Inspect a resource.',
          'parameters': <String, Object?>{'type': 'object'},
          'strict': false,
        },
      ]);
      expect(captured['input'], <Object?>[
        <String, Object?>{
          'type': 'message',
          'role': 'user',
          'content': <Object?>[
            <String, Object?>{'type': 'input_text', 'text': 'Inspect this.'},
          ],
        },
      ]);
      expect(events, hasLength(3));
      expect(events[0].observation?.textDelta, ' ');
      expect(events[1].output?.text, 'authoritative');
      expect(events[1].output?.itemId, 'msg_1');
      expect(events[1].output!.nativePresentation, isNull);
      expect(events[2].terminal?.settlement, ModelProviderSettlement.completed);
      expect(events[2].terminal?.responseId, 'resp_1');
      expect(events[2].terminal?.requestId, 'req_test');
      expect(events[2].terminal?.usage?.inputTokens, 11);
      expect(events[2].terminal?.usage?.outputTokens, 7);
      expect(events[2].terminal?.usage?.cacheReadTokens, 3);
      expect(events[2].terminal?.usage?.providerDetails['reasoningTokens'], 2);
    });

    for (final (String label, Map<String, Object?> reported, String? expected)
        in <(String, Map<String, Object?>, String?)>[
          (
            'matching',
            <String, Object?>{'model': 'gpt-6-astra'},
            'gpt-6-astra',
          ),
          ('different', <String, Object?>{'model': 'gpt-5.5'}, 'gpt-5.5'),
          ('omitted', <String, Object?>{}, null),
          ('null', <String, Object?>{'model': null}, null),
          ('empty', <String, Object?>{'model': ''}, null),
          ('blank', <String, Object?>{'model': ' \t '}, null),
          ('non-string', <String, Object?>{'model': 42}, null),
        ]) {
      test(
        'normalizes $label service-reported model without fallback',
        () async {
          final _FakeServer server = await _FakeServer.start((request) async {
            expect((await _jsonBody(request))['model'], 'gpt-6-astra');
            _sse(request.response, _outputDone(_message('msg_model', 'OK')));
            _sse(request.response, <String, Object?>{
              'type': 'response.completed',
              'response': <String, Object?>{'id': 'resp_model', ...reported},
            });
            await request.response.close();
          });
          addTearDown(server.close);
          final OpenAiModelProvider provider = OpenAiModelProvider(
            apiKey: 'fake-openai-key',
            endpoint: server.responsesUri,
          );
          addTearDown(provider.close);

          final List<ModelProviderEvent> events = await provider
              .invoke(_request(model: 'gpt-6-astra'))
              .toList();

          expect(events.first.output?.text, 'OK');
          expect(
            events.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
          expect(events.last.terminal!.effectiveModel, expected);
        },
      );
    }

    for (final phase in ['commentary', 'final_answer']) {
      test(
        'preserves Astra calls, $phase metadata, and ordered replay',
        () async {
          final List<Map<String, Object?>> items = <Map<String, Object?>>[
            <String, Object?>{
              ..._reasoning('rs_a', 'enc-a'),
              'summary': <Object?>[
                <String, Object?>{
                  'type': 'summary_text',
                  'text': '  Inspect the first resource.  ',
                  'unknown': <String, Object?>{
                    'encrypted_content': <String>['NESTED-SECRET'],
                  },
                },
                <String, Object?>{
                  'type': 'summary_text',
                  'text': 'Then compare the second resource.',
                },
              ],
              'content': <Object?>[
                <String, Object?>{
                  'type': 'reasoning_text',
                  'text': 'HIDDEN-REASONING',
                },
              ],
              'unknown': <String, Object?>{'value': 'OPAQUE-STATE'},
            },
            <String, Object?>{
              ..._message('msg_1', 'Inspecting.'),
              'phase': phase,
            },
            _reasoning('rs_b', 'enc-b'),
            <String, Object?>{
              'type': 'function_call',
              'id': 'fc_z',
              'call_id': 'call_z',
              'name': 'inspect_resource',
              'arguments': '{"uri":"file:///tmp/first.txt"}',
              'namespace': 'resources.first',
              'status': 'completed',
            },
            _reasoning(
              'rs_c',
              'enc-c',
              summary: <String>['Check the remaining resource.'],
            ),
            <String, Object?>{
              'type': 'function_call',
              'id': 'fc_a',
              'call_id': 'call_a',
              'name': 'inspect_resource',
              'arguments': '{"uri":"file:///tmp/second.txt"}',
              'namespace': 'resources.second',
              'status': 'completed',
            },
          ];
          final List<Map<String, Object?>> requests = <Map<String, Object?>>[];
          final _FakeServer server = await _FakeServer.start((request) async {
            expect(
              request.headers.value(HttpHeaders.authorizationHeader),
              'Bearer fake-openai-key',
            );
            expect(request.headers.value('ChatGPT-Account-ID'), isNull);
            requests.add(await _jsonBody(request));
            final HttpResponse response = request.response;
            response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            if (requests.length == 1) {
              for (final Map<String, Object?> event in <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'response.reasoning_summary_part.added',
                  'part': <String, Object?>{'type': 'summary_text', 'text': ''},
                },
                <String, Object?>{
                  'type': 'response.reasoning_summary_text.delta',
                  'delta': 'NONAUTHORITATIVE-SUMMARY',
                },
                <String, Object?>{
                  'type': 'response.reasoning_summary_text.done',
                  'text': 'NONAUTHORITATIVE-SUMMARY',
                },
                <String, Object?>{
                  'type': 'response.reasoning_summary_part.done',
                  'part': <String, Object?>{
                    'type': 'summary_text',
                    'text': 'NONAUTHORITATIVE-SUMMARY',
                  },
                },
              ]) {
                _sse(response, <String, Object?>{
                  'item_id': 'rs_a',
                  'output_index': 0,
                  'summary_index': 0,
                  ...event,
                });
              }
              // Argument fragments are not authoritative tool proposals.
              for (final String itemId in <String>['fc_z', 'fc_a']) {
                _sse(response, <String, Object?>{
                  'type': 'response.function_call_arguments.delta',
                  'item_id': itemId,
                  'delta': '{"uri":',
                });
              }
              for (var index = 0; index < items.length; index++) {
                if (items[index]['type'] == 'function_call') {
                  _sse(response, <String, Object?>{
                    'type': 'response.function_call_arguments.done',
                    'item_id': items[index]['id'],
                    'output_index': index,
                    'arguments': items[index]['arguments'],
                  });
                }
                _sse(response, <String, Object?>{
                  ..._outputDone(items[index]),
                  'output_index': index,
                });
              }
              _sse(response, <String, Object?>{
                'type': 'response.completed',
                'response': _response(
                  'resp_1',
                  extra: <String, Object?>{
                    'model': 'gpt-6-astra',
                    'output': items,
                  },
                ),
              });
            } else {
              _sse(
                response,
                _outputDone(<String, Object?>{
                  ..._message('msg_2', 'Finished.'),
                  'phase': 'final_answer',
                }),
              );
              _sse(response, <String, Object?>{
                'type': 'response.completed',
                'response': _response(
                  'resp_2',
                  extra: <String, Object?>{'model': 'gpt-6-astra'},
                ),
              });
            }
            await response.close();
          });
          addTearDown(server.close);
          final provider = _testProvider(server);
          final List<ModelProviderEvent> first = await provider
              .invoke(_request(model: 'gpt-6-astra'))
              .toList();
          expect(first.map((event) => event.kind), <ModelProviderEventKind>[
            for (final _ in items) ModelProviderEventKind.output,
            ModelProviderEventKind.terminal,
          ]);
          expect(
            first.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
          expect(first.last.terminal!.effectiveModel, 'gpt-6-astra');
          final List<ModelProviderOutput> output = first
              .map((event) => event.output)
              .whereType<ModelProviderOutput>()
              .toList();
          expect(output.map((item) => item.kind), <ModelProviderOutputKind>[
            ModelProviderOutputKind.nativeItem,
            ModelProviderOutputKind.text,
            ModelProviderOutputKind.nativeItem,
            ModelProviderOutputKind.toolProposal,
            ModelProviderOutputKind.nativeItem,
            ModelProviderOutputKind.toolProposal,
          ]);
          expect(
            output.map((item) => item.itemId),
            items.map((item) => item['id']),
          );
          for (final int index in <int>[0, 2, 4]) {
            expect(
              output[index].nativeMetadata!.kind,
              'openai.responses.item.v1',
            );
            expect(
              output[index].nativeMetadata!.compatibility,
              <String, Object?>{'version': 1},
            );
            expect(output[index].nativeMetadata!.data, <String, Object?>{
              'item': items[index],
            });
          }
          void checkSafe(Object? value) {
            if (value is Map<String, Object?>) {
              expect(
                value.keys,
                unorderedEquals(<String>['summaryParts', 'truncated']),
              );
              for (final MapEntry<String, Object?> entry in value.entries) {
                checkSafe(entry.key);
                checkSafe(entry.value);
              }
            } else if (value is List<Object?>) {
              for (final Object? element in value) {
                expect(element, isA<String>());
                checkSafe(element);
              }
            } else if (value is String) {
              for (final String secret in <String>[
                'rs_a',
                'rs_b',
                'rs_c',
                'enc-a',
                'enc-b',
                'enc-c',
                'HIDDEN-REASONING',
                'OPAQUE-STATE',
                'NESTED-SECRET',
                'NONAUTHORITATIVE-SUMMARY',
                'fake-openai-key',
              ]) {
                expect(value, isNot(contains(secret)));
              }
            } else {
              expect(value, isA<bool>());
            }
          }

          for (final int index in <int>[0, 4]) {
            final ModelProviderNativePresentation presentation =
                output[index].nativePresentation!;
            expect(presentation.kind, openAiReasoningSummaryPresentationKind);
            expect(
              presentation.compactText,
              index == 0
                  ? 'Inspect the first resource.'
                  : 'Check the remaining resource.',
            );
            expect(presentation.data, <String, Object?>{
              'summaryParts': index == 0
                  ? <String>[
                      'Inspect the first resource.',
                      'Then compare the second resource.',
                    ]
                  : <String>['Check the remaining resource.'],
              'truncated': false,
            });
            checkSafe(presentation.kind);
            checkSafe(presentation.compactText);
            checkSafe(presentation.data);
            expect(
              () =>
                  (presentation.data['summaryParts']! as List<Object?>).clear(),
              throwsUnsupportedError,
            );
          }
          for (final int index in <int>[1, 2, 3, 5]) {
            expect(output[index].nativePresentation, isNull);
          }
          final Map<String, Object?> rawItem =
              output[0].nativeMetadata!.data['item']! as Map<String, Object?>;
          final Map<String, Object?> rawPart =
              (rawItem['summary']! as List<Object?>).first!
                  as Map<String, Object?>;
          expect(() => rawPart['text'] = 'Changed.', throwsUnsupportedError);
          expect(
            () =>
                ((rawPart['unknown']!
                            as Map<String, Object?>)['encrypted_content']!
                        as List<Object?>)
                    .clear(),
            throwsUnsupportedError,
          );
          expect(output[1].text, 'Inspecting.');
          expect(output[1].nativeMetadata!.data, <String, Object?>{
            'phase': phase,
          });
          for (final int index in <int>[3, 5]) {
            final ModelProviderOutput proposal = output[index];
            expect(proposal.toolProposal!.callId, items[index]['call_id']);
            expect(proposal.toolProposal!.name, 'inspect_resource');
            expect(
              proposal.toolProposal!.arguments,
              jsonDecode(items[index]['arguments']! as String),
            );
            expect(
              proposal.nativeMetadata!.kind,
              'openai.responses.semantic-item.v1',
            );
            expect(proposal.nativeMetadata!.compatibility, <String, Object?>{
              'version': 1,
              'itemType': 'function_call',
            });
            expect(proposal.nativeMetadata!.data, <String, Object?>{
              'namespace': items[index]['namespace'],
            });
          }

          final List<ModelProviderInput> replay = <ModelProviderInput>[
            _userInput(),
            for (final ModelProviderOutput item in output) _replay(item),
            for (final String callId in <String>['call_z', 'call_a'])
              ModelProviderInput(
                kind: ModelProviderInputKind.toolOutcome,
                message: null,
                toolProposal: null,
                toolOutcome: ModelProviderToolOutcome(
                  callId: callId,
                  status: ModelProviderToolOutcomeStatus.success,
                  content: 'Local result for $callId.',
                ),
                itemId: null,
                nativeMetadata: null,
              ),
          ];
          final List<ModelProviderEvent> second = await provider
              .invoke(_request(model: 'gpt-6-astra', input: replay))
              .toList();
          expect(
            second.last.terminal?.settlement,
            ModelProviderSettlement.completed,
          );
          expect(second.last.terminal!.effectiveModel, 'gpt-6-astra');
          expect(second.first.output!.text, 'Finished.');
          expect(second.first.output!.itemId, 'msg_2');
          expect(second.first.output!.nativePresentation, isNull);
          expect(second.first.output!.nativeMetadata!.data, <String, Object?>{
            'phase': 'final_answer',
          });
          expect(requests, hasLength(2));
          for (final Map<String, Object?> request in requests) {
            expect(request['model'], 'gpt-6-astra');
            expect(request['store'], isFalse);
            expect(request['tools'], requests.first['tools']);
            expect(request['tool_choice'], 'auto');
            expect(
              request.keys,
              unorderedEquals(<String>[
                'model',
                'instructions',
                'input',
                'tools',
                'tool_choice',
                'parallel_tool_calls',
                'reasoning',
                'include',
                'store',
                'stream',
              ]),
            );
            expect(request['reasoning'], <String, Object?>{'summary': 'auto'});
          }
          expect(
            requests.map((request) => request['parallel_tool_calls']),
            everyElement(isTrue),
          );
          expect(requests[1]['input'], <Object?>[
            (requests[0]['input']! as List<Object?>).single,
            ...items,
            for (final String callId in <String>['call_z', 'call_a'])
              <String, Object?>{
                'type': 'function_call_output',
                'call_id': callId,
                'output': 'Local result for $callId.',
              },
          ]);
        },
      );
    }

    test('keeps consecutive native items distinct', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        _sse(request.response, _outputDone(_reasoning('rs_1', 'a')));
        _sse(request.response, _outputDone(_reasoning('rs_2', 'b')));
        _sse(request.response, _completed('resp_native'));
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);
      final List<ModelProviderEvent> events = await provider
          .invoke(_request())
          .toList();
      expect(
        events.map((event) => event.output?.itemId).whereType<String>(),
        <String>['rs_1', 'rs_2'],
      );
    });

    for (final (String arguments, bool valid) in <(String, bool)>[
      ('{"value":1}', true),
      ('{"value":', false),
      ('[1,2]', false),
    ]) {
      test('classifies function arguments $arguments', () async {
        final _FakeServer server = await _FakeServer.start((request) async {
          await request.drain<void>();
          _sse(
            request.response,
            _outputDone(<String, Object?>{
              'type': 'function_call',
              'id': 'fc_args',
              'call_id': 'call_args',
              'name': 'inspect_resource',
              'arguments': arguments,
            }),
          );
          if (valid) _sse(request.response, _completed('resp_args'));
          await request.response.close();
        });
        addTearDown(server.close);
        final OpenAiModelProvider provider = OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: server.responsesUri,
        );
        addTearDown(provider.close);
        final List<ModelProviderEvent> events = await provider
            .invoke(_request())
            .toList();
        if (valid) {
          expect(
            events.first.output?.toolProposal?.arguments,
            <String, Object?>{'value': 1},
          );
        } else {
          expect(
            events.last.terminal?.failure?.kind,
            ModelProviderFailureKind.malformedResponse,
          );
        }
      });
    }

    test('maps refusal and incomplete settlements', () async {
      var requestCount = 0;
      final _FakeServer server = await _FakeServer.start((request) async {
        requestCount++;
        await request.drain<void>();
        if (requestCount == 1) {
          _sse(request.response, _outputDone(_refusal('msg_refuse', 'No.')));
          _sse(request.response, _completed('resp_refuse'));
        } else {
          _sse(request.response, <String, Object?>{
            'type': 'response.incomplete',
            'response': _response(
              'resp_incomplete',
              extra: <String, Object?>{
                'incomplete_details': <String, Object?>{
                  'reason': requestCount == 2
                      ? 'max_output_tokens'
                      : 'content_filter',
                },
              },
            ),
          });
        }
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);
      final List<ModelProviderEvent> refusal = await provider
          .invoke(_request())
          .toList();
      expect(refusal.first.output?.text, 'No.');
      expect(
        refusal.last.terminal?.settlement,
        ModelProviderSettlement.refused,
      );
      final ModelProviderTerminal outputLimit =
          (await provider.invoke(_request()).toList()).single.terminal!;
      expect(
        outputLimit.incompleteReason,
        ModelProviderIncompleteReason.outputLimit,
      );
      final ModelProviderTerminal other =
          (await provider.invoke(_request()).toList()).single.terminal!;
      expect(other.incompleteReason, ModelProviderIncompleteReason.other);
      expect(other.providerStopReason, 'content_filter');
    });

    test('keeps refusal sticky across later assistant output', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        _sse(request.response, _outputDone(_refusal('msg_refuse', 'No.')));
        _sse(
          request.response,
          _outputDone(_message('msg_text', 'Explanation.')),
        );
        _sse(request.response, _completed('resp_refuse'));
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final List<ModelProviderEvent> events = await provider
          .invoke(_request())
          .toList();

      expect(
        events.map((event) => event.output?.text).whereType<String>(),
        <String>['No.', 'Explanation.'],
      );
      expect(events.last.terminal?.settlement, ModelProviderSettlement.refused);
    });

    test('classifies invalid UTF-8 as malformed response', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        request.response.add(<int>[0xc3, 0x28]);
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderTerminal terminal =
          (await provider.invoke(_request()).toList()).single.terminal!;

      expect(
        terminal.failure?.kind,
        ModelProviderFailureKind.malformedResponse,
      );
      expect(terminal.failure?.providerCode, 'invalid_utf8');
    });

    for (final (String name, Map<String, Object?> part, String code)
        in <(String, Map<String, Object?>, String)>[
          (
            'missing annotations',
            <String, Object?>{'type': 'output_text', 'text': 'Text.'},
            'invalid_output_text_annotations',
          ),
          (
            'malformed annotations',
            <String, Object?>{
              'type': 'output_text',
              'text': 'Text.',
              'annotations': 'invalid',
            },
            'invalid_output_text_annotations',
          ),
          (
            'nonempty annotations',
            <String, Object?>{
              'type': 'output_text',
              'text': 'Text.',
              'annotations': <Object?>[
                <String, Object?>{
                  'type': 'url_citation',
                  'url': 'https://example.test',
                },
              ],
            },
            'unsupported_output_text_annotations',
          ),
        ]) {
      test('rejects $name in completed output text', () async {
        final _FakeServer server = await _FakeServer.start((request) async {
          await request.drain<void>();
          _sse(
            request.response,
            _outputDone(<String, Object?>{
              'type': 'message',
              'id': 'msg_annotations',
              'role': 'assistant',
              'status': 'completed',
              'content': <Object?>[part],
            }),
          );
          await request.response.close();
        });
        addTearDown(server.close);
        final OpenAiModelProvider provider = OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: server.responsesUri,
        );
        addTearDown(provider.close);

        final ModelProviderTerminal terminal =
            (await provider.invoke(_request()).toList()).single.terminal!;

        expect(
          terminal.failure?.kind,
          ModelProviderFailureKind.malformedResponse,
        );
        expect(terminal.failure?.providerCode, code);
      });
    }

    for (final (int status, ModelProviderFailureKind kind)
        in <(int, ModelProviderFailureKind)>[
          (400, ModelProviderFailureKind.invalidRequest),
          (401, ModelProviderFailureKind.authentication),
          (403, ModelProviderFailureKind.permission),
          (429, ModelProviderFailureKind.rateLimited),
          (503, ModelProviderFailureKind.unavailable),
        ]) {
      test('maps HTTP $status without leaking headers', () async {
        final _FakeServer server = await _FakeServer.start((request) async {
          await request.drain<void>();
          request.response.statusCode = status;
          request.response.headers.set('x-request-id', 'req_failure');
          request.response.headers.set(HttpHeaders.retryAfterHeader, '3');
          request.response.write(
            jsonEncode(<String, Object?>{
              'error': <String, Object?>{
                'code': 'safe_code',
                'message': 'Safe provider message.',
              },
            }),
          );
          await request.response.close();
        });
        addTearDown(server.close);
        final OpenAiModelProvider provider = OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: server.responsesUri,
        );
        addTearDown(provider.close);
        final ModelProviderTerminal terminal =
            (await provider.invoke(_request()).toList()).single.terminal!;
        expect(terminal.failure?.kind, kind);
        expect(terminal.failure?.providerCode, 'safe_code');
        expect(terminal.failure?.providerMessage, 'Safe provider message.');
        expect(terminal.failure?.providerDetails, <String, Object?>{
          'transportStage': 'error_body',
          'cause': 'provider_terminal',
          'httpAttemptCount': 1,
          'transportRetryCount': 0,
          'outputPublished': false,
          'status': status,
          'requestId': 'req_failure',
          'retryAfter': '3',
        });
        expect(terminal.failure.toString(), isNot(contains('fake-openai-key')));
      });
    }

    test('preserves top-level error detail and alternate request ID', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.badRequest;
        request.response.headers.set('x-request-id', '   ');
        request.response.headers.set('x-oai-request-id', 'req_alternate');
        request.response.write(
          jsonEncode(<String, Object?>{
            'detail': 'The requested model is no longer available.',
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderTerminal terminal =
          (await provider.invoke(_request()).toList()).single.terminal!;

      expect(terminal.failure?.kind, ModelProviderFailureKind.invalidRequest);
      expect(terminal.failure?.providerCode, 'http_400');
      expect(
        terminal.failure?.providerMessage,
        'The requested model is no longer available.',
      );
      expect(terminal.failure?.providerDetails, <String, Object?>{
        'transportStage': 'error_body',
        'cause': 'provider_terminal',
        'httpAttemptCount': 1,
        'transportRetryCount': 0,
        'outputPublished': false,
        'status': HttpStatus.badRequest,
        'requestId': 'req_alternate',
      });
      expect(terminal.requestId, 'req_alternate');
    });

    for (final httpFailure in [true, false]) {
      test(
        '${httpFailure ? 'HTTP' : 'SSE'} redacts overlapping key and endpoint secrets longest first',
        () async {
          const apiKey = 'TEST-KEY';
          const querySecret = 'prefix-TEST-KEY-suffix';
          const reflected = 'reported $querySecret and $apiKey';
          const redacted = 'reported [REDACTED] and [REDACTED]';
          final server = await _FakeServer.start((request) async {
            await request.drain<void>();
            request.response.headers.set('x-request-id', reflected);
            const error = {'code': reflected, 'message': reflected};
            if (httpFailure) {
              request.response.statusCode = HttpStatus.badRequest;
              request.response.headers.set(
                HttpHeaders.retryAfterHeader,
                reflected,
              );
              request.response.write(jsonEncode({'error': error}));
            } else {
              _sse(request.response, {
                'type': 'response.failed',
                'response': {
                  'id': reflected,
                  'model': reflected,
                  'error': error,
                },
              });
            }
            await request.response.close();
          });
          addTearDown(server.close);
          final provider = OpenAiModelProvider(
            apiKey: apiKey,
            endpoint: server.responsesUri.replace(
              queryParameters: {'token': querySecret},
            ),
          );
          addTearDown(provider.close);

          final terminal =
              (await provider.invoke(_request()).toList()).single.terminal!;
          final failure = terminal.failure!;
          expect([
            failure.providerCode,
            failure.providerMessage,
            terminal.requestId,
            if (httpFailure) ...[
              failure.providerDetails['requestId'],
              failure.providerDetails['retryAfter'],
            ] else ...[
              terminal.responseId,
              terminal.effectiveModel,
            ],
          ], everyElement(redacted));
        },
      );
    }

    test('redacts request credentials from provider failure text', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.badRequest;
        request.response.headers.set('x-request-id', 'req_fake-openai-key');
        request.response.headers.set(
          HttpHeaders.retryAfterHeader,
          'retry_fake-openai-key',
        );
        request.response.write(
          jsonEncode(<String, Object?>{
            'code': 'rejected_fake-openai-key',
            'detail': 'Rejected Authorization: Bearer fake-openai-key.',
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderTerminal terminal =
          (await provider.invoke(_request()).toList()).single.terminal!;
      final ModelProviderFailure failure = terminal.failure!;

      expect(failure.providerCode, 'rejected_[REDACTED]');
      expect(
        failure.providerMessage,
        'Rejected Authorization: Bearer [REDACTED].',
      );
      expect(failure.providerDetails, <String, Object?>{
        'transportStage': 'error_body',
        'cause': 'provider_terminal',
        'httpAttemptCount': 1,
        'transportRetryCount': 0,
        'outputPublished': false,
        'status': HttpStatus.badRequest,
        'requestId': 'req_[REDACTED]',
        'retryAfter': 'retry_[REDACTED]',
      });
      expect(
        <Object?>[
          failure.providerCode,
          failure.providerMessage,
          failure.providerDetails,
        ].join(' '),
        isNot(contains('fake-openai-key')),
      );
      expect(terminal.requestId, 'req_[REDACTED]');
    });

    test('ignores blank top-level detail in favor of message', () async {
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write(
          jsonEncode(<String, Object?>{
            'detail': '   ',
            'message': 'Useful provider message.',
          }),
        );
        await request.response.close();
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderFailure failure =
          (await provider.invoke(_request()).toList())
              .single
              .terminal!
              .failure!;

      expect(failure.kind, ModelProviderFailureKind.invalidRequest);
      expect(failure.providerMessage, 'Useful provider message.');
    });

    test('settles exactly capped HTTP error without waiting for EOF', () async {
      final _OpenErrorServer fixture = await _OpenErrorServer.start(
        initialBytes: 16 * 1024,
      );
      addTearDown(fixture.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: fixture.server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderTerminal terminal =
          (await provider
                  .invoke(_request())
                  .toList()
                  .timeout(const Duration(seconds: 2)))
              .single
              .terminal!;

      expect(terminal.failure?.kind, ModelProviderFailureKind.unavailable);
      expect(
        terminal.failure?.providerDetails['responseBodyTruncated'],
        isTrue,
      );
      expect(fixture.writes, lessThan(40));
    });

    test('settles oversized HTTP error without waiting for EOF', () async {
      var serverWrites = 0;
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        request.response.statusCode = HttpStatus.internalServerError;
        request.response.write('x' * (17 * 1024));
        await request.response.flush();
        try {
          while (true) {
            request.response.write('x' * 1024);
            await request.response.flush();
            serverWrites++;
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        } on Object {
          // Cancellation is the expected server-side settlement.
        }
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);

      final ModelProviderTerminal terminal =
          (await provider
                  .invoke(_request())
                  .toList()
                  .timeout(const Duration(seconds: 2)))
              .single
              .terminal!;

      expect(terminal.failure?.kind, ModelProviderFailureKind.unavailable);
      expect(
        terminal.failure?.providerDetails['responseBodyTruncated'],
        isTrue,
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final int writesAfterSettlement = serverWrites;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(serverWrites, writesAfterSettlement);
    });

    test('consumer cancellation stops an open non-2xx body reader', () async {
      final _OpenErrorServer fixture = await _OpenErrorServer.start(
        initialBytes: 1024,
      );
      addTearDown(fixture.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: fixture.server.responsesUri,
      );
      addTearDown(provider.close);
      final StreamSubscription<ModelProviderEvent> subscription = provider
          .invoke(_request())
          .listen((_) {});
      await fixture.started.future.timeout(const Duration(seconds: 2));

      await subscription.cancel().timeout(const Duration(seconds: 2));

      await fixture.expectConsumptionStopped();
    });

    for (final (String name, Future<void> Function(HttpRequest) serve)
        in <(String, Future<void> Function(HttpRequest))>[
          (
            'malformed JSON',
            (request) async {
              request.response.write('data: {nope}\n\n');
              await request.response.close();
            },
          ),
          (
            'unterminated SSE',
            (request) async {
              request.response.write('data: {"type":"response.created"}\n');
              await request.response.close();
            },
          ),
          (
            'invalid output shape',
            (request) async {
              _sse(request.response, <String, Object?>{
                'type': 'response.output_item.done',
                'item': <String, Object?>{'type': 'function_call'},
              });
              await request.response.close();
            },
          ),
          (
            'EOF before terminal',
            (request) async {
              _sse(request.response, <String, Object?>{
                'type': 'response.created',
                'response': _response('resp_eof'),
              });
              await request.response.close();
            },
          ),
        ]) {
      test('$name is malformed response failure', () async {
        final _FakeServer server = await _FakeServer.start((request) async {
          await request.drain<void>();
          await serve(request);
        });
        addTearDown(server.close);
        final OpenAiModelProvider provider = OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: server.responsesUri,
        );
        addTearDown(provider.close);
        final List<ModelProviderEvent> events = await provider
            .invoke(_request())
            .toList();
        expect(
          events.last.terminal?.settlement,
          ModelProviderSettlement.failed,
        );
        expect(
          events.last.terminal?.failure?.kind,
          ModelProviderFailureKind.malformedResponse,
        );
      });
    }

    test('cancellation releases an open outbound response', () async {
      final Completer<void> connected = Completer<void>();
      var serverWrites = 0;
      final _FakeServer server = await _FakeServer.start((request) async {
        await request.drain<void>();
        final Socket socket = await request.response.detachSocket();
        socket.add(
          utf8.encode(
            'HTTP/1.1 200 OK\r\n'
            'Content-Type: text/event-stream\r\n'
            'Connection: close\r\n\r\n'
            'data: {"type":"response.in_progress","response":{"id":"resp_open"}}\n\n',
          ),
        );
        await socket.flush();
        connected.complete();
        try {
          while (true) {
            serverWrites++;
            socket.add(utf8.encode(': keepalive\n\n'));
            await socket.flush();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        } on Object {
          await socket.close();
        }
      });
      addTearDown(server.close);
      final OpenAiModelProvider provider = OpenAiModelProvider(
        apiKey: 'fake-openai-key',
        endpoint: server.responsesUri,
      );
      addTearDown(provider.close);
      final StreamSubscription<ModelProviderEvent> subscription = provider
          .invoke(_request())
          .listen((_) {});
      await connected.future.timeout(const Duration(seconds: 2));
      await subscription.cancel().timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final int afterCancellation = serverWrites;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(serverWrites, afterCancellation);
    });

    test(
      'rejects provider options and incompatible native replay semantically',
      () async {
        final OpenAiModelProvider provider = OpenAiModelProvider(
          apiKey: 'fake-openai-key',
          endpoint: Uri.parse('http://127.0.0.1:1/v1/responses'),
        );
        addTearDown(provider.close);
        final ModelProviderTerminal options =
            (await provider
                    .invoke(
                      _request(providerOptions: <String, Object?>{'x': true}),
                    )
                    .toList())
                .single
                .terminal!;
        expect(
          options.failure?.kind,
          ModelProviderFailureKind.unsupportedRequest,
        );
        final ModelProviderTerminal native =
            (await provider
                    .invoke(
                      _request(
                        input: <ModelProviderInput>[
                          _userInput(),
                          ModelProviderInput(
                            kind: ModelProviderInputKind.nativeItem,
                            message: null,
                            toolProposal: null,
                            toolOutcome: null,
                            itemId: 'rs_bad',
                            nativeMetadata: ModelProviderNativeEnvelope(
                              kind: 'someone.else',
                              compatibility: const <String, Object?>{},
                              data: const <String, Object?>{},
                            ),
                          ),
                        ],
                      ),
                    )
                    .toList())
                .single
                .terminal!;
        expect(native.failure?.kind, ModelProviderFailureKind.invalidRequest);
      },
    );
  });
}

ModelProviderRequest _request({
  String model = 'test-model',
  List<ModelProviderInput>? input,
  List<ModelProviderTool>? tools,
  int? maxOutputTokens,
  ModelReasoningEffort? reasoningEffort,
  Map<String, Object?> providerOptions = const <String, Object?>{},
  ModelProviderToolChoice toolChoice = ModelProviderToolChoice.auto,
  ModelProviderAffinity? affinity,
}) => ModelProviderRequest(
  historicalReplay: const [],
  model: model,
  instructions: 'Follow test instructions.',
  input: input ?? <ModelProviderInput>[_userInput()],
  tools:
      tools ??
      <ModelProviderTool>[
        ModelProviderTool(
          name: 'inspect_resource',
          description: 'Inspect a resource.',
          argumentsSchema: const <String, Object?>{'type': 'object'},
        ),
      ],
  toolChoice: toolChoice,
  maxOutputTokens: maxOutputTokens,
  reasoningEffort: reasoningEffort,
  providerOptions: providerOptions,
  nativeState: null,
  affinity: affinity,
);

ModelProviderInput _userInput() => ModelProviderInput(
  kind: ModelProviderInputKind.message,
  message: ModelProviderMessage(
    role: ModelProviderMessageRole.user,
    content: <ModelProviderContent>[
      ModelProviderContent(
        kind: ModelProviderContentKind.text,
        text: 'Inspect this.',
      ),
    ],
  ),
  toolProposal: null,
  toolOutcome: null,
  itemId: null,
  nativeMetadata: null,
);

ModelProviderInput _replay(ModelProviderOutput output) => switch (output.kind) {
  ModelProviderOutputKind.nativeItem => ModelProviderInput(
    kind: ModelProviderInputKind.nativeItem,
    message: null,
    toolProposal: null,
    toolOutcome: null,
    itemId: output.itemId,
    nativeMetadata: output.nativeMetadata,
  ),
  ModelProviderOutputKind.text => ModelProviderInput(
    kind: ModelProviderInputKind.message,
    message: ModelProviderMessage(
      role: ModelProviderMessageRole.assistant,
      content: <ModelProviderContent>[
        ModelProviderContent(
          kind: ModelProviderContentKind.text,
          text: output.text!,
        ),
      ],
    ),
    toolProposal: null,
    toolOutcome: null,
    itemId: output.itemId,
    nativeMetadata: output.nativeMetadata,
  ),
  ModelProviderOutputKind.toolProposal => ModelProviderInput(
    kind: ModelProviderInputKind.toolProposal,
    message: null,
    toolProposal: output.toolProposal,
    toolOutcome: null,
    itemId: output.itemId,
    nativeMetadata: output.nativeMetadata,
  ),
};

Map<String, Object?> _outputDone(Map<String, Object?> item) =>
    <String, Object?>{
      'type': 'response.output_item.done',
      'output_index': 0,
      'item': item,
    };

Map<String, Object?> _message(String id, String text) => <String, Object?>{
  'type': 'message',
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'content': <Object?>[
    <String, Object?>{
      'type': 'output_text',
      'text': text,
      'annotations': <Object?>[],
    },
  ],
};

Map<String, Object?> _refusal(String id, String text) => <String, Object?>{
  'type': 'message',
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'content': <Object?>[
    <String, Object?>{'type': 'refusal', 'refusal': text},
  ],
};

Map<String, Object?> _reasoning(
  String id,
  String encrypted, {
  List<String> summary = const <String>[],
}) => <String, Object?>{
  'type': 'reasoning',
  'id': id,
  'summary': <Object?>[
    for (final String text in summary)
      <String, Object?>{'type': 'summary_text', 'text': text},
  ],
  'encrypted_content': encrypted,
};

Map<String, Object?> _safetyBuffering() => <String, Object?>{
  'use_cases': <String>['PRIVATE-METADATA-use-case'],
  'reasons': <String>['PRIVATE-METADATA-reason'],
  'retry_model': 'PRIVATE-METADATA-model',
  // Informational extensions need not match an exact object-key allowlist.
  'account_id': 'PRIVATE-METADATA-account',
  'headers': <String, Object?>{
    'x-codex-turn-state': 'PRIVATE-METADATA-token',
    'Authorization': 'Bearer PRIVATE-METADATA-credential',
  },
};

Map<String, Object?> _responseMetadata() => <String, Object?>{
  'type': 'response.metadata',
  'sequence_number': 1,
  'response_id': 'PRIVATE-METADATA-response',
  'headers': <String, Object?>{
    'OpenAI-Model': <String>['PRIVATE-METADATA-model'],
    'X-Codex-Turn-State': 'PRIVATE-METADATA-token',
    'ChatGPT-Account-ID': 'PRIVATE-METADATA-account',
    'Authorization': 'Bearer PRIVATE-METADATA-credential',
  },
  'response': <String, Object?>{
    'id': 'PRIVATE-METADATA-response',
    'model': 'PRIVATE-METADATA-model',
    'usage': <String, Object?>{'input_tokens': 999},
    'output': <Object?>[_message('PRIVATE-METADATA-item', 'Must not publish.')],
  },
  'metadata': <String, Object?>{
    'openai_verification_recommendation': <String>['trusted_access_for_cyber'],
    'openai_chatgpt_moderation_metadata': <String, Object?>{
      'presentation': 'inline',
    },
    'unknown': 'PRIVATE-METADATA',
  },
};

Map<String, Object?> _completed(String id) => <String, Object?>{
  'type': 'response.completed',
  'response': _response(id),
};

Map<String, Object?> _response(
  String id, {
  Map<String, Object?> extra = const <String, Object?>{},
}) => <String, Object?>{
  'id': id,
  'model': 'test-model-effective',
  'usage': <String, Object?>{
    'input_tokens': 11,
    'output_tokens': 7,
    'total_tokens': 18,
    'input_tokens_details': <String, Object?>{'cached_tokens': 3},
    'output_tokens_details': <String, Object?>{'reasoning_tokens': 2},
  },
  ...extra,
};

void _sse(HttpResponse response, Map<String, Object?> event) {
  response.write('data: ${jsonEncode(event)}\n\n');
}

Future<Map<String, Object?>> _jsonBody(HttpRequest request) async {
  final Object? value = jsonDecode(await utf8.decoder.bind(request).join());
  return value! as Map<String, Object?>;
}

OpenAiModelProvider _testProvider(_FakeServer server) {
  final provider = OpenAiModelProvider(
    apiKey: 'fake-openai-key',
    endpoint: server.responsesUri,
  );
  addTearDown(provider.close);
  return provider;
}

final class _FakeServer {
  _FakeServer._(this.server, this._subscription);

  final HttpServer server;
  final StreamSubscription<HttpRequest> _subscription;

  Uri get responsesUri =>
      Uri.parse('http://${server.address.address}:${server.port}/v1/responses');

  static Future<_FakeServer> start(
    Future<void> Function(HttpRequest request) handler,
  ) async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    late final StreamSubscription<HttpRequest> subscription;
    subscription = server.listen((HttpRequest request) {
      unawaited(handler(request));
    });
    return _FakeServer._(server, subscription);
  }

  Future<void> close() async {
    await _subscription.cancel();
    await server.close(force: true);
  }
}

final class _OpenErrorServer {
  _OpenErrorServer._(this.server, this.started, this._writes);

  final _FakeServer server;
  final Completer<void> started;
  final int Function() _writes;

  int get writes => _writes();

  static Future<_OpenErrorServer> start({required int initialBytes}) async {
    final Completer<void> started = Completer<void>();
    var writes = 0;
    final _FakeServer server = await _FakeServer.start((request) async {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.internalServerError;
      request.response.write('x' * initialBytes);
      await request.response.flush();
      started.complete();
      try {
        while (true) {
          request.response.write('x' * 256);
          await request.response.flush();
          writes++;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      } on Object {
        // Reader cancellation is the expected server-side settlement.
      }
    });
    return _OpenErrorServer._(server, started, () => writes);
  }

  Future<void> expectConsumptionStopped() async {
    await Future<void>.delayed(const Duration(seconds: 1));
    final int writesAfterCleanup = _writes();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(_writes(), writesAfterCleanup);
  }

  Future<void> close() => server.close();
}
