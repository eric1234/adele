import 'dart:async';
import 'dart:collection' as collection;
import 'dart:convert' as convert;
import 'dart:typed_data' as typed_data;

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  test('helpers preserve every byte including NUL and malformed UTF-8', () {
    final bytes = List<int>.generate(256, (index) => index);
    final encoded = encodeEnvironmentProcessBytes(bytes, maximumBytes: 256);
    expect(encoded, convert.base64.encode(bytes));
    expect(decodeEnvironmentProcessBytes(encoded, maximumBytes: 256), bytes);
    for (final length in [0, 1, 2, 3, 4, 5, 6, 7]) {
      final input = bytes.take(length).toList();
      final encoded = encodeEnvironmentProcessBytes(
        input,
        maximumBytes: length,
      );
      expect(
        decodeEnvironmentProcessBytes(encoded, maximumBytes: length),
        input,
      );
    }
    expect(encodeEnvironmentProcessBytes([], maximumBytes: 0), '');
    expect(decodeEnvironmentProcessBytes('', maximumBytes: 0), isEmpty);
    expect(
      decodeEnvironmentProcessBytes('AA==', maximumBytes: 0x7fffffffffffffff),
      [0],
    );
  });

  test(
    'helpers reject invalid limits and bytes before encoding allocation',
    () {
      expect(
        () => encodeEnvironmentProcessBytes([], maximumBytes: -1),
        throwsArgumentError,
      );
      expect(
        () => decodeEnvironmentProcessBytes('', maximumBytes: -1),
        throwsArgumentError,
      );
      for (final byte in [-1, 256, 65536]) {
        expect(
          () => encodeEnvironmentProcessBytes([byte], maximumBytes: 1),
          throwsFormatException,
        );
      }
      expect(
        () =>
            encodeEnvironmentProcessBytes(_UnreadableBytes(), maximumBytes: 1),
        throwsFormatException,
      );
      for (final pair in [('AA==', 0), ('AAA=', 1), ('AAAA', 2)]) {
        expect(
          () => decodeEnvironmentProcessBytes(pair.$1, maximumBytes: pair.$2),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'canonical base64 rejects alphabet, padding and all padding-bit aliases',
    () {
      for (final encoded in _malformedBase64) {
        expect(
          () => decodeEnvironmentProcessBytes(encoded, maximumBytes: 100),
          throwsFormatException,
          reason: encoded,
        );
        expect(
          () => _request(stdinBase64: encoded),
          throwsFormatException,
          reason: encoded,
        );
        for (final stdout in [true, false]) {
          expect(
            () => EnvironmentBufferedProcessResult(
              exitCode: 0,
              stdoutBase64: stdout ? encoded : '',
              stderrBase64: stdout ? '' : encoded,
            ),
            throwsFormatException,
            reason: encoded,
          );
        }
      }
      const alphabet =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      for (int index = 0; index < alphabet.length; index++) {
        for (final padding in [1, 2]) {
          final encoded = padding == 1
              ? 'AA${alphabet[index]}='
              : 'A${alphabet[index]}==';
          if (index % (padding == 1 ? 4 : 16) == 0) {
            final decoded = decodeEnvironmentProcessBytes(
              encoded,
              maximumBytes: 2,
            );
            expect(
              encodeEnvironmentProcessBytes(decoded, maximumBytes: 2),
              encoded,
            );
          } else {
            expect(
              () => decodeEnvironmentProcessBytes(encoded, maximumBytes: 2),
              throwsFormatException,
              reason: encoded,
            );
          }
        }
      }
    },
  );

  test('all byte limits accept exact bounds and reject one byte more', () {
    expect(environmentBufferedProcessStdinLimit, 1024 * 1024);
    expect(environmentBufferedProcessStdoutLimit, 2 * 1024 * 1024);
    expect(environmentBufferedProcessStderrLimit, 256 * 1024);
    for (final limit in [
      environmentBufferedProcessStdinLimit,
      environmentBufferedProcessStdoutLimit,
      environmentBufferedProcessStderrLimit,
    ]) {
      final bytes = typed_data.Uint8List(limit);
      final encoded = encodeEnvironmentProcessBytes(bytes, maximumBytes: limit);
      expect(
        decodeEnvironmentProcessBytes(encoded, maximumBytes: limit).length,
        limit,
      );
      final overflow = typed_data.Uint8List(limit + 1);
      final oversized = convert.base64.encode(overflow);
      // All three limits can overflow within the same encoded-length bound.
      expect(oversized.length, encoded.length);
      expect(
        () => decodeEnvironmentProcessBytes(oversized, maximumBytes: limit),
        throwsFormatException,
      );
      expect(
        () => encodeEnvironmentProcessBytes(overflow, maximumBytes: limit),
        throwsFormatException,
      );
      if (limit == environmentBufferedProcessStdinLimit) {
        expect(_request(stdinBase64: encoded).stdinBase64, encoded);
        expect(() => _request(stdinBase64: oversized), throwsFormatException);
      } else {
        EnvironmentBufferedProcessResult result(String value) =>
            EnvironmentBufferedProcessResult(
              exitCode: 9,
              stdoutBase64: limit == environmentBufferedProcessStdoutLimit
                  ? value
                  : '',
              stderrBase64: limit == environmentBufferedProcessStderrLimit
                  ? value
                  : '',
            );
        expect(result(encoded).exitCode, 9);
        expect(() => result(oversized), throwsFormatException);
      }
    }
  });

  test(
    'request snapshots verbatim arguments and bounds metadata and timeout',
    () {
      final arguments = ['', 'a | b', 'line\nend', '\u{1f642}'];
      final request = _request(arguments: arguments);
      arguments.clear();
      expect(request.arguments, ['', 'a | b', 'line\nend', '\u{1f642}']);
      expect(() => request.arguments.add('extra'), throwsUnsupportedError);
      for (final invalid in ['bad\x00text', '\ud800', '\udc00']) {
        expect(() => _request(program: invalid), throwsFormatException);
        expect(() => _request(arguments: [invalid]), throwsFormatException);
        expect(
          () => _request(relativeWorkingDirectory: invalid),
          throwsFormatException,
        );
      }
      expect(() => _request(program: ''), throwsFormatException);
      for (final timeout in [0, -1, 601]) {
        expect(() => _request(timeoutSeconds: timeout), throwsFormatException);
      }
      for (final timeout in [1, 600]) {
        expect(_request(timeoutSeconds: timeout).timeoutSeconds, timeout);
      }
      expect(_request(arguments: List.filled(256, '')).arguments.length, 256);
      expect(
        () => _request(arguments: List.filled(257, '')),
        throwsFormatException,
      );
      expect(_request(program: 'p' * 65536).program.length, 65536);
      expect(() => _request(program: 'p' * 65537), throwsFormatException);
      expect(
        _request(
          program: 'p',
          arguments: ['a' * 65534],
          relativeWorkingDirectory: 'd',
        ).relativeWorkingDirectory,
        'd',
      );
      expect(
        () => _request(
          program: 'p',
          arguments: ['a' * 65535],
          relativeWorkingDirectory: 'd',
        ),
        throwsFormatException,
      );
      // Buffered-only metadata bounds must not tighten the existing foreground API.
      expect(
        EnvironmentForegroundProcessRequest(
          program: 'p' * 65537,
          arguments: List.filled(257, ''),
          relativeWorkingDirectory: '',
          timeoutSeconds: 1,
        ).arguments.length,
        257,
      );
    },
  );

  group('generated native buffered process transport', () {
    late _BufferedProvider provider;
    late EnvironmentProviderServiceDispatcher dispatcher;
    late _Channel channel;
    late EnvironmentProviderServiceClient client;
    late GeneratedEnvironmentProvider host;

    setUp(() {
      provider = _BufferedProvider();
      dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(provider),
      );
      channel = _Channel(dispatcher);
      client = EnvironmentProviderServiceClient(channel);
      host = GeneratedEnvironmentProvider(
        providerId: provider.providerId,
        service: client,
      );
    });
    tearDown(() => dispatcher.close());

    test(
      'roundtrip retains exact binary data, metadata, identity and nonzero exit',
      () async {
        final bytes = List<int>.generate(256, (index) => index);
        final input = encodeEnvironmentProcessBytes(bytes, maximumBytes: 256);
        final stderr = encodeEnvironmentProcessBytes(
          bytes.reversed.toList(),
          maximumBytes: 256,
        );
        final request = _request(
          program: 'tools/bin',
          arguments: ['', 'literal | argument', 'line\nend', '\u{1f642}'],
          relativeWorkingDirectory: 'nested dir',
          timeoutSeconds: 37,
          stdinBase64: input,
        );
        provider.result = EnvironmentBufferedProcessResult(
          exitCode: 17,
          stdoutBase64: input,
          stderrBase64: stderr,
        );
        final result = await host.runBufferedProcess(
          EnvironmentId('environment-one'),
          request,
        );
        expect(host, isA<EnvironmentBufferedProcessProvider>());
        expect(
          environmentProviderServiceRunBufferedProcessId,
          'environment.runBufferedProcess',
        );
        expect(channel.method, environmentProviderServiceRunBufferedProcessId);
        expect(channel.payload, {
          'environmentId': 'environment-one',
          'request': {
            'program': request.program,
            'arguments': request.arguments,
            'relativeWorkingDirectory': request.relativeWorkingDirectory,
            'timeoutSeconds': request.timeoutSeconds,
            'stdinBase64': input,
          },
        });
        expect(provider.calls, 1);
        expect(provider.environmentId, EnvironmentId('environment-one'));
        expect(provider.request, isNot(same(request)));
        expect(provider.request!.program, request.program);
        expect(provider.request!.arguments, request.arguments);
        expect(
          () => provider.request!.arguments.clear(),
          throwsUnsupportedError,
        );
        expect(provider.request!.relativeWorkingDirectory, 'nested dir');
        expect(provider.request!.timeoutSeconds, 37);
        expect(provider.request!.stdinBase64, input);
        expect(result, isNot(same(provider.result)));
        expect(result.exitCode, 17);
        expect(result.stdoutBase64, input);
        expect(result.stderrBase64, stderr);
        expect(
          decodeEnvironmentProcessBytes(result.stdoutBase64, maximumBytes: 256),
          bytes,
        );
        expect(
          decodeEnvironmentProcessBytes(result.stderrBase64, maximumBytes: 256),
          bytes.reversed,
        );
        expect(channel.response!['payload'], {
          'exitCode': 17,
          'stdoutBase64': input,
          'stderrBase64': stderr,
        });
      },
    );

    test(
      'empty streams and all exact byte bounds survive both codecs',
      () async {
        for (final full in [false, true]) {
          String encoded(int limit) => encodeEnvironmentProcessBytes(
            typed_data.Uint8List(full ? limit : 0),
            maximumBytes: limit,
          );
          final input = encoded(environmentBufferedProcessStdinLimit);
          provider.result = EnvironmentBufferedProcessResult(
            exitCode: 0,
            stdoutBase64: encoded(environmentBufferedProcessStdoutLimit),
            stderrBase64: encoded(environmentBufferedProcessStderrLimit),
          );
          final result = await client.runBufferedProcess(
            'environment-one',
            _request(stdinBase64: input),
          );
          expect(provider.request!.stdinBase64, input);
          expect(result.stdoutBase64, provider.result.stdoutBase64);
          expect(result.stderrBase64, provider.result.stderrBase64);
        }
      },
    );

    test(
      'dispatcher rejects malformed requests before invoking provider',
      () async {
        final valid = _encodedRequest();
        for (final request in <Object?>[
          null,
          [],
          for (final key in valid.keys) {...valid}..remove(key),
          for (final key in valid.keys) {...valid, key: null},
          {...valid, 'program': 1},
          {...valid, 'program': ''},
          {...valid, 'program': 'bad\x00program'},
          {...valid, 'arguments': 'not a list'},
          {
            ...valid,
            'arguments': [1],
          },
          {
            ...valid,
            'arguments': ['\ud800'],
          },
          {...valid, 'arguments': List.filled(257, '')},
          {...valid, 'program': 'p' * 65537},
          {...valid, 'relativeWorkingDirectory': '\udc00'},
          {...valid, 'timeoutSeconds': 1.5},
          {...valid, 'timeoutSeconds': 0},
          {...valid, 'timeoutSeconds': 601},
          {...valid, 'stdinBase64': <Object?>[]},
          for (final encoded in _malformedBase64)
            {...valid, 'stdinBase64': encoded},
          {
            ...valid,
            'stdinBase64': convert.base64.encode(
              typed_data.Uint8List(environmentBufferedProcessStdinLimit + 1),
            ),
          },
          {
            ...valid,
            'stdinBase64':
                'A' *
                (((environmentBufferedProcessStdinLimit + 2) ~/ 3) * 4 + 4),
          },
          {
            ...valid,
            'environment': {'PATH': 'forged'},
          },
          {...valid, 'extra': true},
        ]) {
          final response = await dispatcher.dispatch(
            _envelope({'environmentId': 'environment-one', 'request': request}),
          );
          expect((response['error']! as Map)['code'], 'invalid_request');
        }
        expect(provider.calls, 0);
      },
    );

    test(
      'dispatcher rejects missing fields and injected authority selectors',
      () async {
        for (final payload in <Map<String, Object?>>[
          {},
          {'request': _encodedRequest()},
          {'environmentId': 'environment-one'},
          {'environmentId': 1, 'request': _encodedRequest()},
          for (final selector in [
            'sessionId',
            'taskId',
            'runId',
            'providerId',
            'hostInvocationContext',
          ]) ...[
            {
              'environmentId': 'environment-one',
              'request': _encodedRequest(),
              selector: 'forged',
            },
            {
              'environmentId': 'environment-one',
              'request': {..._encodedRequest(), selector: 'forged'},
            },
          ],
        ]) {
          final response = await dispatcher.dispatch(_envelope(payload));
          expect((response['error']! as Map)['code'], 'invalid_request');
        }
        expect(provider.calls, 0);
        await expectLater(
          client.runBufferedProcess('', _request()),
          throwsA(
            isA<EnvironmentFailure>().having(
              (error) => error.code,
              'code',
              'invalid_environment_id',
            ),
          ),
        );
        expect(provider.calls, 0);
      },
    );

    test('client rejects malformed and oversized result payloads', () async {
      final valid = <String, Object?>{
        'exitCode': 0,
        'stdoutBase64': '',
        'stderrBase64': '',
      };
      for (final response in <Object?>[
        null,
        [],
        for (final key in valid.keys) {...valid}..remove(key),
        for (final key in valid.keys) {...valid, key: null},
        {...valid, 'exitCode': '0'},
        {...valid, 'exitCode': 1.5},
        {...valid, 'stdoutBase64': <Object?>[]},
        {...valid, 'stderrBase64': <Object?>[]},
        {...valid, 'extra': true},
        {...valid, 'stdoutTruncated': true},
        for (final field in ['stdoutBase64', 'stderrBase64']) ...[
          for (final encoded in _malformedBase64) {...valid, field: encoded},
          {
            ...valid,
            field: convert.base64.encode(
              typed_data.Uint8List(
                (field == 'stdoutBase64'
                        ? environmentBufferedProcessStdoutLimit
                        : environmentBufferedProcessStderrLimit) +
                    1,
              ),
            ),
          },
        ],
      ]) {
        await expectLater(
          EnvironmentProviderServiceClient(
            _ResponseChannel(response),
          ).runBufferedProcess('environment-one', _request()),
          throwsA(isA<AdeleProtocolException>()),
        );
      }
    });

    test(
      'declared failures reconstruct while unexpected errors remain opaque',
      () async {
        for (final code in [
          'process_start_failed',
          'process_timed_out',
          'process_output_overflow',
          'process_stdin_failed',
          'process_cleanup_failed',
        ]) {
          provider.failure = EnvironmentFailure(
            code: code,
            message: 'Buffered process failed.',
            details: const {'exitCode': 17, 'outputComplete': false},
          );
          await expectLater(
            client.runBufferedProcess('environment-one', _request()),
            throwsA(
              isA<EnvironmentFailure>()
                  .having((error) => error.code, 'code', code)
                  .having(
                    (error) => error.message,
                    'message',
                    'Buffered process failed.',
                  )
                  .having((error) => error.details, 'details', {
                    'exitCode': 17,
                    'outputComplete': false,
                  })
                  .having(
                    (error) => identical(error, provider.failure),
                    'reconstructed',
                    isFalse,
                  ),
            ),
          );
          expect(
            (channel.response!['error']! as Map)['declaredFailureType'],
            environmentFailureTypeId,
          );
        }
        provider.failure = StateError('private process detail');
        await expectLater(
          client.runBufferedProcess('environment-one', _request()),
          throwsA(
            isA<AdeleRemoteFailure>()
                .having((error) => error.code, 'code', 'internal_error')
                .having((error) => error.declaredFailureType, 'type', isNull)
                .having(
                  (error) => error.message,
                  'message',
                  isNot(contains('private')),
                ),
          ),
        );
      },
    );
  });

  group('generated system program observation', () {
    final id = EnvironmentId('environment-one');
    final request = EnvironmentSystemProgramRequest(
      program: 'tool',
      arguments: [],
    );
    final encoded = {'program': 'tool', 'arguments': <String>[]};
    final invalidIds = ['', ' ', 'a/b', 'x\n', '\u00e9', 'x' * 257];
    late _SystemProvider provider;
    late EnvironmentProviderServiceDispatcher dispatcher;
    late _Channel channel;
    late GeneratedEnvironmentProvider host;

    setUp(() {
      provider = _SystemProvider();
      dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(provider),
      );
      channel = _Channel(dispatcher);
      host = GeneratedEnvironmentProvider(
        providerId: provider.providerId,
        service: EnvironmentProviderServiceClient(channel),
      );
    });
    tearDown(() => dispatcher.close());

    test(
      'only basename and frozen literal argv cross with the exact ID',
      () async {
        const literal = [
          '',
          '../path',
          r'C:\path',
          r'$HOME | *',
          '\n\u{1f642}',
        ];
        final arguments = [...literal];
        final probe = EnvironmentSystemProgramRequest(
          program: 'tool-\u00e9',
          arguments: arguments,
        );
        arguments.clear();
        expect(probe.arguments, literal);
        expect(() => probe.arguments.clear(), throwsUnsupportedError);
        expect(host, isA<EnvironmentSystemProgramProvider>());
        final observation = await host.observeSystemProgram(id, probe);
        expect(channel.method, 'environment.observeSystemProgram');
        expect(channel.payload, {
          'environmentId': id.value,
          'request': {'program': probe.program, 'arguments': literal},
        });
        expect(provider.calls, 1);
        expect(provider.id, id);
        expect(provider.request, isNot(same(probe)));
        expect(provider.request.program, probe.program);
        expect(provider.request.arguments, literal);
        expect(
          () => provider.request.arguments.clear(),
          throwsUnsupportedError,
        );
        expect(observation, isNot(same(provider.observation)));
        expect(observation.observationId, 'test:v1.0_1-2');
        expect(observation.result, isNot(same(provider.observation.result)));
        expect(observation.result.exitCode, 37);
        expect(convert.base64.decode(observation.result.stdoutBase64), [
          0,
          255,
        ]);
        expect(convert.base64.decode(observation.result.stderrBase64), [
          128,
          0,
        ]);
        expect(channel.response!['payload'], {
          'observationId': observation.observationId,
          'result': {
            'exitCode': 37,
            'stdoutBase64': 'AP8=',
            'stderrBase64': 'gAA=',
          },
        });
      },
    );

    test(
      'both codecs accept the exact text, argument, ID and pipe limits',
      () async {
        expect(environmentSystemProgramPipeLimit, 8192);
        final full = convert.base64.encode(typed_data.Uint8List(8192));
        final probe = EnvironmentSystemProgramRequest(
          program: 'ab',
          arguments: ['\u{1f642}' * 32767, ...List.filled(255, '')],
        );
        provider.observation = EnvironmentSystemProgramObservation(
          observationId: 'x' * 256,
          result: EnvironmentBufferedProcessResult(
            exitCode: 0,
            stdoutBase64: full,
            stderrBase64: full,
          ),
        );
        final observation = await host.observeSystemProgram(id, probe);
        expect(provider.request.arguments, probe.arguments);
        expect(observation.observationId, 'x' * 256);
        expect(observation.result.stdoutBase64, full);
        expect(observation.result.stderrBase64, full);
      },
    );

    test('invalid requests fail before provider entry', () async {
      final payload = {'environmentId': id.value, 'request': encoded};
      final invalid = [
        for (final program in [
          '',
          '.',
          '..',
          './tool',
          '/bin/tool',
          r'bin\tool',
          'C:tool',
          'x\x00',
          '\ud800',
          '\udc00',
        ])
          (program, <String>[]),
        for (final argument in ['x\x00', '\ud800', '\udc00'])
          ('tool', [argument]),
        ('tool', List.filled(257, '')),
        ('abc', ['\u{1f642}' * 32767]),
      ];
      for (final (program, arguments) in invalid) {
        expect(
          () => EnvironmentSystemProgramRequest(
            program: program,
            arguments: arguments,
          ),
          throwsFormatException,
        );
      }
      for (final input in <Map<String, Object?>>[
        {'request': encoded},
        {'environmentId': id.value},
        {...payload, 'environmentId': 1},
        {...payload, 'providerId': 'forged'},
        for (final value in <Object?>[
          null,
          [],
          {'program': 'tool'},
          {'arguments': <String>[]},
          {...encoded, 'program': 1},
          {
            ...encoded,
            'arguments': [null],
          },
          for (final (program, arguments) in invalid)
            {'program': program, 'arguments': arguments},
          for (final key in [
            'relativeWorkingDirectory',
            'workingDirectory',
            'environment',
            'stdinBase64',
            'timeoutSeconds',
            'shell',
            'expectedObservationId',
            'sessionId',
            'hostInvocationContext',
          ])
            {...encoded, key: 'forged'},
        ])
          {...payload, 'request': value},
      ]) {
        final response = await dispatcher.dispatch({
          ..._envelope(input),
          'method': environmentProviderServiceObserveSystemProgramId,
        });
        expect((response['error']! as Map)['code'], 'invalid_request');
      }
      await expectLater(
        EnvironmentProviderServiceClient(
          channel,
        ).observeSystemProgram('', request),
        throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            'invalid_environment_id',
          ),
        ),
      );
      expect(provider.calls, 0);
      expect(provider.unexpectedCalls, 0);
    });

    test(
      'strict ID and smaller raw pipe limits apply on construction and decode',
      () async {
        final overflow = convert.base64.encode(typed_data.Uint8List(8193));
        for (final token in invalidIds) {
          expect(
            () => EnvironmentSystemProgramObservation(
              observationId: token,
              result: provider.observation.result,
            ),
            throwsFormatException,
          );
        }
        for (final stdout in [true, false]) {
          final result = EnvironmentBufferedProcessResult(
            exitCode: 0,
            stdoutBase64: stdout ? overflow : '',
            stderrBase64: stdout ? '' : overflow,
          );
          expect(
            () => EnvironmentSystemProgramObservation(
              observationId: 'id',
              result: result,
            ),
            throwsFormatException,
          );
        }
        final result = {'exitCode': 0, 'stdoutBase64': '', 'stderrBase64': ''};
        final valid = {'observationId': 'id', 'result': result};
        for (final response in <Object?>[
          null,
          {},
          {'result': result},
          {'observationId': 'id'},
          {...valid, 'executable': 'private'},
          for (final token in [null, 1, ...invalidIds])
            {...valid, 'observationId': token},
          for (final nested in <Object?>[
            null,
            [],
            {...result, 'exitCode': '0'},
            {...result, 'truncated': true},
            for (final key in ['stdoutBase64', 'stderrBase64']) ...[
              {...result}..remove(key),
              for (final value in [overflow, ..._malformedBase64])
                {...result, key: value},
            ],
          ])
            {...valid, 'result': nested},
        ]) {
          await expectLater(
            EnvironmentProviderServiceClient(
              _ResponseChannel(response),
            ).observeSystemProgram(id.value, request),
            throwsA(isA<AdeleProtocolException>()),
          );
        }
      },
    );

    test(
      'preserves declared failures, not unexpected provider errors',
      () async {
        for (final code in [
          'system_program_observation_unavailable',
          'system_program_unavailable',
          'system_program_inspection_failed',
          'system_program_launcher_unavailable',
          'system_program_changed',
          'process_timed_out',
          'process_output_overflow',
          'process_cleanup_failed',
          'environment_not_live',
        ]) {
          provider.failure = EnvironmentFailure(
            code: code,
            message: 'Probe failed.',
            details: const {'complete': false},
          );
          await expectLater(
            host.observeSystemProgram(id, request),
            throwsA(
              isA<EnvironmentFailure>()
                  .having((e) => e.code, 'code', code)
                  .having((e) => e.details, 'details', {'complete': false})
                  .having(
                    (e) => e,
                    'reconstructed',
                    isNot(same(provider.failure)),
                  ),
            ),
          );
        }
        provider.failure = StateError('private');
        await expectLater(
          host.observeSystemProgram(id, request),
          throwsA(
            isA<AdeleRemoteFailure>()
                .having((e) => e.code, 'code', 'internal_error')
                .having(
                  (e) => e.message,
                  'message',
                  isNot(contains('private')),
                ),
          ),
        );
      },
    );

    test(
      'base-only and buffered providers do not substitute execution',
      () async {
        for (final independent in [_Provider(), _BufferedProvider()]) {
          final service = EnvironmentProviderServiceDispatcher(
            EnvironmentProviderServiceAdapter(independent),
          );
          addTearDown(service.close);
          final client = EnvironmentProviderServiceClient(_Channel(service));
          await expectLater(
            client.observeSystemProgram(id.value, request),
            throwsA(
              isA<EnvironmentFailure>().having(
                (e) => e.code,
                'code',
                'system_program_observation_unavailable',
              ),
            ),
          );
          expect(independent.unexpectedCalls, 0);
          if (independent is _BufferedProvider) expect(independent.calls, 0);
        }
      },
    );
  });

  group('generated observed program execution', () {
    final id = EnvironmentId('environment-one');
    final probe = EnvironmentSystemProgramRequest(
      program: 'tool',
      arguments: ['version'],
    );
    EnvironmentSystemProgramExecutionRequest execute(
      List<String> arguments, {
      String expected = 'test:v1.0_1-2',
      EnvironmentDirectDirectory? workingDirectory,
    }) => EnvironmentSystemProgramExecutionRequest(
      probe: probe,
      expectedObservationId: expected,
      arguments: arguments,
      workingDirectory: workingDirectory,
    );
    final opened = EnvironmentSystemProgramEvent(
      kind: EnvironmentSystemProgramEventKind.opened,
      handle: 'opaque',
      stream: null,
      bytesBase64: null,
      exitCode: null,
      stop: null,
    );
    EnvironmentSystemProgramEvent bytes(
      EnvironmentProcessOutputStream pipe,
      String encoded,
    ) => EnvironmentSystemProgramEvent(
      kind: EnvironmentSystemProgramEventKind.bytes,
      handle: null,
      stream: pipe,
      bytesBase64: encoded,
      exitCode: null,
      stop: null,
    );
    EnvironmentSystemProgramEvent completed([
      EnvironmentSystemProgramStopEvidence? stop,
    ]) => EnvironmentSystemProgramEvent(
      kind: EnvironmentSystemProgramEventKind.completed,
      handle: null,
      stream: null,
      bytesBase64: null,
      exitCode: -15,
      stop: stop,
    );
    late _ExecutionProvider provider;
    late _Channel channel;
    late GeneratedEnvironmentProvider host;
    GeneratedEnvironmentProvider connect(_Provider backend) {
      final dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(backend),
      );
      addTearDown(dispatcher.close);
      channel = _Channel(dispatcher);
      return GeneratedEnvironmentProvider(
        providerId: backend.providerId,
        service: EnvironmentProviderServiceClient(channel),
      );
    }

    setUp(() {
      provider = _ExecutionProvider();
      host = connect(provider);
    });

    test(
      'one lazy stream binds reconstructed values, exact bytes and independent unary controls',
      () async {
        final data = typed_data.Uint8List(32768)
          ..setAll(0, [239, 187, 191, 0, 255, 128]);
        provider.events = [
          opened,
          bytes(
            EnvironmentProcessOutputStream.stdout,
            convert.base64.encode(data),
          ),
          bytes(EnvironmentProcessOutputStream.stderr, '/w=='),
          completed(),
        ];
        final args = ['', r'$HOME; | *', '\n\u{1f642}'];
        final request = execute(args);
        args.clear();
        expect(request.arguments, ['', r'$HOME; | *', '\n\u{1f642}']);
        expect(() => request.arguments.clear(), throwsUnsupportedError);
        final stream = host.streamSystemProgram(id, request);
        expect(channel.method, isNull);
        expect(provider.opens, 0);
        final events = await stream.toList();
        expect(() => stream.listen(null), throwsStateError);
        expect(provider.opens, 1);
        expect(channel.method, 'environment.streamSystemProgram');
        expect(provider.id, id);
        expect(provider.execution, isNot(same(request)));
        expect(provider.execution.probe, isNot(same(probe)));
        expect(provider.execution.probe.program, probe.program);
        expect(provider.execution.probe.arguments, probe.arguments);
        expect(
          provider.execution.expectedObservationId,
          request.expectedObservationId,
        );
        expect(provider.execution.arguments, request.arguments);
        expect(provider.execution.workingDirectory, isNull);
        expect(
          () => provider.execution.arguments.clear(),
          throwsUnsupportedError,
        );
        expect(events.first.handle, 'opaque');
        expect(events[1].stream, EnvironmentProcessOutputStream.stdout);
        expect(convert.base64.decode(events[1].bytesBase64!), data);
        expect(events[2].stream, EnvironmentProcessOutputStream.stderr);
        expect(convert.base64.decode(events[2].bytesBase64!), [255]);
        expect(events.last.exitCode, -15);
        expect(events.last.stop, isNull);
        for (final result in EnvironmentSystemProgramStop.values) {
          provider.ack = result;
          expect(
            await host.stopSystemProgram(id, events.first.handle!),
            result,
          );
          expect(channel.method, 'environment.stopSystemProgram');
          expect(provider.controls.last, (id, 'opaque'));
        }
      },
    );

    test(
      'direct payload directories survive both adapters literally',
      () async {
        provider.events = [opened, completed()];
        for (final origin in EnvironmentFileOrigin.values) {
          for (final path in ['', '~/x\\y', '\u00e9' * 4096]) {
            final directory = EnvironmentDirectDirectory(
              origin: origin,
              path: path,
              excludedComponent: path.isEmpty ? null : 'a' * 255,
            );
            await host
                .streamSystemProgram(
                  id,
                  execute([], workingDirectory: directory),
                )
                .drain<void>();
            final received = provider.execution.workingDirectory!;
            expect(received, isNot(same(directory)));
            expect(received.origin, origin);
            expect(received.path, path);
            expect(received.excludedComponent, directory.excludedComponent);
            expect(provider.execution.probe.arguments, probe.arguments);
          }
        }
      },
    );

    test(
      'root-only execution never retries an unsupported selection',
      () async {
        provider.rootOnly = true;
        provider.events = [opened, completed()];
        await host.streamSystemProgram(id, execute([])).drain<void>();
        expect(provider.opens, 1);
        final external = EnvironmentDirectDirectory(
          origin: EnvironmentFileOrigin.home,
          path: '',
          excludedComponent: null,
        );
        await expectLater(
          host.streamSystemProgram(id, execute([], workingDirectory: external)),
          emitsInOrder([
            emitsError(
              isA<EnvironmentFailure>().having(
                (e) => e.code,
                'code',
                'system_program_working_directory_unavailable',
              ),
            ),
            emitsDone,
          ]),
        );
        expect(provider.opens, 2);
        expect(provider.calls, 0);
        expect(provider.unexpectedCalls, 0);
      },
    );

    test(
      'exact argv limits and all initial/escalation evidence survive both codecs',
      () async {
        final args = ['\u00e9' * 63488, ...List.filled(4095, '')];
        for (final initial in [true, false]) {
          for (final escalation in [true, false, null]) {
            provider.events = [
              opened,
              completed(
                EnvironmentSystemProgramStopEvidence(
                  initialAccepted: initial,
                  escalationAccepted: escalation,
                ),
              ),
            ];
            final events = await host
                .streamSystemProgram(id, execute(args))
                .toList();
            expect(provider.execution.arguments, args);
            expect(events.last.stop!.initialAccepted, initial);
            expect(events.last.stop!.escalationAccepted, escalation);
          }
        }
      },
    );

    test(
      'malformed execution and control payloads fail before provider entry',
      () async {
        final valid = <String, Object?>{
          'probe': {'program': 'tool', 'arguments': <String>[]},
          'expectedObservationId': 'token',
          'arguments': <String>[],
          'workingDirectory': null,
        };
        const directory = <String, Object?>{
          'origin': 'home',
          'path': '',
          'excludedComponent': null,
        };
        final badPaths = [
          '/abs',
          '.',
          'a/..',
          'a//b',
          'a/',
          '\x00',
          '\ud800',
          '${'\u00e9' * 4096}x',
        ];
        final badExclusions = ['', '.', '..', 'a/b', '\udc00', '\u00e9' * 128];
        for (final (path, excluded) in [
          for (final path in badPaths) (path, null),
          for (final excluded in badExclusions) ('', excluded),
        ]) {
          expect(
            () => EnvironmentDirectDirectory(
              origin: EnvironmentFileOrigin.home,
              path: path,
              excludedComponent: excluded,
            ),
            throwsFormatException,
          );
        }
        final badIds = ['', ' ', 'a/b', 'x\n', '\ud800', 'x' * 257];
        final invalid = [
          for (final value in ['\ud800', '\udc00', '\x00', 'a' * 131072])
            [value],
          ['\u00e9' * 65535, 'a'],
          List.filled(4097, ''),
        ];
        for (final args in invalid) {
          expect(() => execute(args), throwsFormatException);
        }
        final client = EnvironmentProviderServiceClient(channel);
        for (final token in badIds) {
          expect(() => execute([], expected: token), throwsFormatException);
          await expectLater(
            client.stopSystemProgram(id.value, token),
            throwsA(
              isA<EnvironmentFailure>().having(
                (e) => e.code,
                'code',
                'invalid_system_program_handle',
              ),
            ),
          );
        }
        for (final request in [
          for (final key in valid.keys) {...valid}..remove(key),
          for (final key in [
            'program',
            'executable',
            'HOME',
            'handle',
            'runId',
            'relativeWorkingDirectory',
            'stdinBase64',
            'shell',
            'environment',
            'timeoutSeconds',
            'deadline',
          ])
            {...valid, key: 'forged'},
          for (final value in [
            '/native',
            for (final key in directory.keys) {...directory}..remove(key),
            {...directory, 'origin': 'native'},
            {...directory, 'path': null},
            {...directory, 'excludedComponent': 1},
            {...directory, 'HOME': '/native'},
            {...directory, 'nativePath': '/native'},
            for (final path in badPaths) {...directory, 'path': path},
            for (final excluded in badExclusions)
              {...directory, 'excludedComponent': excluded},
          ])
            {...valid, 'workingDirectory': value},
          {
            ...valid,
            'probe': {'program': '/tool', 'arguments': <String>[]},
          },
          for (final args in invalid) {...valid, 'arguments': args},
          for (final token in badIds)
            {...valid, 'expectedObservationId': token},
        ]) {
          await expectLater(
            channel.stream(environmentProviderServiceStreamSystemProgramId, {
              'environmentId': id.value,
              'request': request,
            }).toList(),
            throwsA(
              isA<AdeleRemoteFailure>().having(
                (e) => e.code,
                'code',
                'invalid_request',
              ),
            ),
          );
        }
        final invalidId = throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            'invalid_environment_id',
          ),
        );
        await expectLater(
          client.streamSystemProgram('', execute([])).toList(),
          invalidId,
        );
        await expectLater(client.stopSystemProgram('', 'opaque'), invalidId);
        expect(provider.opens, 0);
        expect(provider.controls, isEmpty);
      },
    );

    test(
      'rejects noncanonical or oversized bytes and mismatched wire tags',
      () async {
        final invalid = [
          '',
          ..._malformedBase64,
          convert.base64.encode(typed_data.Uint8List(32769)),
        ];
        for (final encoded in invalid) {
          expect(
            () => bytes(EnvironmentProcessOutputStream.stdout, encoded),
            throwsFormatException,
          );
        }
        provider.events = [
          opened,
          bytes(EnvironmentProcessOutputStream.stdout, 'AA=='),
          completed(),
        ];
        for (final changes in <Map<String, Object?>>[
          for (final value in invalid) {'bytesBase64': value},
          {'kind': 'unknown'},
          {'stream': 'both'},
          {'stream': null},
          {'exitCode': 0},
          {'handle': 'extra'},
          {
            'stop': {'initialAccepted': true, 'escalationAccepted': null},
          },
        ]) {
          channel.corruptBytes = changes;
          await expectLater(
            host.streamSystemProgram(id, execute([])).toList(),
            throwsA(isA<AdeleProtocolException>()),
          );
        }
      },
    );

    test(
      'requires one opening, ordered items, one completion and clean EOF',
      () async {
        final item = bytes(EnvironmentProcessOutputStream.stderr, 'AA==');
        final end = completed();
        for (final sequence in <List<EnvironmentSystemProgramEvent>>[
          [],
          [opened],
          [item, end],
          [end],
          [opened, opened, end],
          [opened, item],
          [opened, end, end],
          [opened, end, item],
          [opened, end, opened],
        ]) {
          provider.events = sequence;
          await expectLater(
            host.streamSystemProgram(id, execute([])).toList(),
            throwsA(isA<AdeleProtocolException>()),
          );
        }
        for (final prefix in <List<EnvironmentSystemProgramEvent>>[
          [],
          [opened, item],
          [opened, end],
        ]) {
          provider.events = prefix;
          provider.failure = const EnvironmentFailure(
            code: 'process_cleanup_failed',
            message: 'Failed.',
            details: {'complete': false},
          );
          await expectLater(
            host.streamSystemProgram(id, execute([])).toList(),
            throwsA(
              isA<EnvironmentFailure>()
                  .having((e) => e.code, 'code', 'process_cleanup_failed')
                  .having((e) => e.details, 'details', {'complete': false}),
            ),
          );
        }
      },
    );

    test(
      'base and observation-only providers never substitute other execution',
      () async {
        for (final backend in [_Provider(), _SystemProvider()]) {
          final proxy = connect(backend);
          expect(proxy, isA<EnvironmentSystemProgramExecutionProvider>());
          final unsupported = throwsA(
            isA<EnvironmentFailure>().having(
              (e) => e.code,
              'code',
              'system_program_execution_unavailable',
            ),
          );
          await expectLater(
            proxy.streamSystemProgram(id, execute([])).toList(),
            unsupported,
          );
          await expectLater(proxy.stopSystemProgram(id, 'opaque'), unsupported);
          expect(backend.unexpectedCalls, 0);
          if (backend is _SystemProvider) {
            expect(backend.calls, 0);
            expect(
              (await proxy.observeSystemProgram(id, probe)).result.exitCode,
              37,
            );
          }
        }
      },
    );
  });

  test(
    'missing optional facet reports declared unavailability without fallback',
    () async {
      final provider = _Provider();
      final adapter = EnvironmentProviderServiceAdapter(provider);
      final dispatcher = EnvironmentProviderServiceDispatcher(adapter);
      addTearDown(dispatcher.close);
      final channel = _Channel(dispatcher);
      final host = GeneratedEnvironmentProvider(
        providerId: provider.providerId,
        service: EnvironmentProviderServiceClient(channel),
      );
      expect(provider, isNot(isA<EnvironmentBufferedProcessProvider>()));
      expect(
        environmentBufferedProcessUnavailableCode,
        'buffered_process_unavailable',
      );
      for (final invoke
          in <Future<EnvironmentBufferedProcessResult> Function()>[
            () => adapter.runBufferedProcess('environment-one', _request()),
            () => host.runBufferedProcess(
              EnvironmentId('environment-one'),
              _request(),
            ),
          ]) {
        await expectLater(
          invoke(),
          throwsA(
            isA<EnvironmentFailure>()
                .having(
                  (error) => error.code,
                  'code',
                  environmentBufferedProcessUnavailableCode,
                )
                .having((error) => error.details, 'details', isEmpty),
          ),
        );
      }
      expect(
        (channel.response!['error']! as Map)['declaredFailureType'],
        environmentFailureTypeId,
      );
      expect(provider.unexpectedCalls, 0);
    },
  );
}

const _malformedBase64 = [
  'A',
  'AA',
  'AAA',
  'AAAAA',
  'AA=',
  'AAA==',
  '====',
  'A===',
  '=AAA',
  'AA=A',
  'AA==AAAA',
  'AA==\n',
  ' AA==',
  'AA== ',
  'AA-_',
  'AA__',
  'AA--',
  'AA%3D%3D',
  '\u00e9AAA',
  '\ud800AAA',
  'AB==',
  'A/==',
  'AAB=',
  'AA/=',
];

EnvironmentBufferedProcessRequest _request({
  String program = 'tool',
  List<String> arguments = const [],
  String relativeWorkingDirectory = '',
  int timeoutSeconds = 1,
  String stdinBase64 = '',
}) => EnvironmentBufferedProcessRequest(
  program: program,
  arguments: arguments,
  relativeWorkingDirectory: relativeWorkingDirectory,
  timeoutSeconds: timeoutSeconds,
  stdinBase64: stdinBase64,
);

Map<String, Object?> _encodedRequest() => {
  'program': 'tool',
  'arguments': <String>[],
  'relativeWorkingDirectory': '',
  'timeoutSeconds': 1,
  'stdinBase64': '',
};

Map<Object?, Object?> _envelope(Map<String, Object?> payload) => {
  'kind': 'request',
  'requestId': 1,
  'method': environmentProviderServiceRunBufferedProcessId,
  'payload': payload,
};

class _Provider implements EnvironmentProvider {
  int unexpectedCalls = 0;

  @override
  ProviderId get providerId => ProviderId('dev.adele.environment.fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls++;
    throw UnsupportedError('No other provider operations may be called.');
  }
}

final class _BufferedProvider extends _Provider
    implements EnvironmentBufferedProcessProvider {
  int calls = 0;
  EnvironmentId? environmentId;
  EnvironmentBufferedProcessRequest? request;
  Object? failure;
  EnvironmentBufferedProcessResult result = EnvironmentBufferedProcessResult(
    exitCode: 0,
    stdoutBase64: '',
    stderrBase64: '',
  );

  @override
  Future<EnvironmentBufferedProcessResult> runBufferedProcess(
    EnvironmentId environmentId,
    EnvironmentBufferedProcessRequest request,
  ) async {
    calls++;
    this.environmentId = environmentId;
    this.request = request;
    if (failure case final error?) throw error;
    return result;
  }
}

final class _SystemProvider extends _Provider
    implements EnvironmentSystemProgramProvider {
  int calls = 0;
  late EnvironmentId id;
  late EnvironmentSystemProgramRequest request;
  Object? failure;
  EnvironmentSystemProgramObservation observation =
      EnvironmentSystemProgramObservation(
        observationId: 'test:v1.0_1-2',
        result: EnvironmentBufferedProcessResult(
          exitCode: 37,
          stdoutBase64: 'AP8=',
          stderrBase64: 'gAA=',
        ),
      );

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    EnvironmentId environmentId,
    EnvironmentSystemProgramRequest request,
  ) async {
    calls++;
    id = environmentId;
    this.request = request;
    if (failure case final error?) throw error;
    return observation;
  }
}

final class _ExecutionProvider extends _SystemProvider
    implements EnvironmentSystemProgramExecutionProvider {
  int opens = 0;
  bool rootOnly = false;
  late EnvironmentSystemProgramExecutionRequest execution;
  List<EnvironmentSystemProgramEvent> events = [];
  final controls = <(EnvironmentId, String)>[];
  late EnvironmentSystemProgramStop ack;

  @override
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    EnvironmentId environmentId,
    EnvironmentSystemProgramExecutionRequest request,
  ) async* {
    opens++;
    id = environmentId;
    execution = request;
    if (rootOnly && request.workingDirectory != null) {
      throw const EnvironmentFailure(
        code: environmentSystemProgramWorkingDirectoryUnavailableCode,
        message: 'Only default execution is available.',
        details: {},
      );
    }
    yield* Stream.fromIterable(events);
    if (failure case final error?) throw error;
  }

  @override
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    EnvironmentId environmentId,
    String handle,
  ) async {
    controls.add((environmentId, handle));
    return ack;
  }
}

final class _Channel implements AdeleStreamChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  String? method;
  Map<String, Object?>? payload;
  Map<String, Object?>? response;
  Map<String, Object?>? corruptBytes;

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) async* {
    this.method = method;
    final frames = StreamController<Map<String, Object?>>();
    final reader = StreamIterator(frames.stream);
    Future<void> send(String kind) => dispatcher.handle({
      'kind': kind,
      'requestId': 1,
      if (kind == 'streamOpen') ...{'method': method, 'payload': payload},
      if (kind == 'streamCredit') 'credit': 1,
    }, frames.add);
    try {
      await send('streamOpen');
      while (true) {
        await send('streamCredit');
        if (!await reader.moveNext()) return;
        final frame = reader.current;
        if (frame['kind'] == 'streamDone') return;
        if (frame['error'] case final Map<Object?, Object?> error) {
          throw _RemoteFailure(error);
        }
        final event = frame['payload']! as Map<String, Object?>;
        yield event['kind'] == 'bytes' ? {...event, ...?corruptBytes} : event;
      }
    } finally {
      await send('streamCancel');
      await reader.cancel();
      await frames.close();
    }
  }

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    this.method = method;
    this.payload = payload;
    final response = await dispatcher.dispatch({
      ..._envelope(payload),
      'method': method,
    });
    this.response = response;
    if (response['ok'] != true) {
      throw _RemoteFailure(response['error']! as Map<Object?, Object?>);
    }
    return response['payload'];
  }
}

final class _ResponseChannel implements AdeleRequestChannel {
  _ResponseChannel(this.response);
  final Object? response;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async =>
      response;
}

final class _RemoteFailure implements AdeleRemoteFailure {
  _RemoteFailure(this.error);
  final Map<Object?, Object?> error;

  @override
  String? get declaredFailureType => error['declaredFailureType'] as String?;
  @override
  String get code => error['code']! as String;
  @override
  String get message => error['message']! as String;
  @override
  Map<String, Object?> get details =>
      Map<String, Object?>.from(error['details']! as Map);
}

/// A size rejection must not iterate bytes or invoke the encoder.
final class _UnreadableBytes extends collection.ListBase<int> {
  @override
  int get length => 2;
  @override
  set length(int value) => throw UnsupportedError('Unreachable');
  @override
  int operator [](int index) => throw StateError('Bytes must not be read.');
  @override
  void operator []=(int index, int value) =>
      throw UnsupportedError('Unreachable');
}
