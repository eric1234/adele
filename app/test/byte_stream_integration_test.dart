import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:adele_contract/adele_contract.dart';
import 'package:contract_codegen/contract_codegen.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import 'support/backend_test_sdk.dart';

const _service = 'test.bytes';
const _bound = Duration(seconds: 10);
const _itemLimit = 32 * 1024;
const _pendingLimit = 1024 * 1024;

void main() {
  test(
    'AOT backend pauses both child pipes with credit and delivers exact bytes',
    () async {
      final channel = await _startBackend();
      Future<Map<String, Object?>> status() async =>
          await channel.request('$_service.status', {}).timeout(_bound)
              as Map<String, Object?>;

      final out = _ExpectedPipe('stdout', 0x13570000, 4 * 1024 * 1024 + 37);
      final err = _ExpectedPipe('stderr', 0xace00000, 2 * 1024 * 1024 + 19);
      final clock = Stopwatch()..start();
      final events = StreamIterator(channel.stream('$_service.run', {}));
      addTearDown(() => events.cancel().timeout(_bound));

      Future<int?> next() async {
        try {
          if (!await events.moveNext().timeout(_bound)) {
            fail('EOF before completion.');
          }
        } on AdeleRemoteFailure catch (failure) {
          if (failure.code != 'pipe_admission_failed') rethrow;
          fail('${failure.code}: ${failure.details}');
        }
        final event = events.current as Map<String, Object?>;
        expect(event.length, 1);
        switch (event) {
          case {'stdout': final String chunk}:
            out.check(chunk);
          case {'stderr': final String chunk}:
            err.check(chunk);
          case {'exitCode': final int code}:
            return code;
          default:
            fail('Unknown byte stream item.');
        }

        return null;
      }

      // StreamIterator withholds replacement credit until moveNext. Wait for
      // evidence of both writers, then cross the ordinary unary lane twice.
      while (out.items == 0 || err.items == 0) {
        expect(await next(), isNull);
      }
      final paused = await status();
      expect(paused['launches'], 1);
      expect(paused['exitCode'], isNull);
      expect(paused['items'], out.items + err.items);
      expect(paused['pauses'], paused['items']);
      expect(paused['paused'], isTrue);
      var remaining = 0;
      for (final pipe in [out, err]) {
        expect(paused['${pipe.name}Paused'], isTrue);
        expect(paused['${pipe.name}Eof'], isFalse);
        final admitted = paused[pipe.name] as int;
        expect(admitted, inInclusiveRange(pipe.bytes, pipe.length ~/ 2));
        remaining += admitted - pipe.bytes;
      }
      expect(paused['remaining'], remaining);
      final pending = paused['pending'] as int;
      expect(pending, remaining == 0 ? equals(0) : greaterThan(remaining));
      expect(paused['peak'], inInclusiveRange(pending, _pendingLimit));
      expect(await status(), paused);

      // One more credit must drain from an admitted remainder, if any, without
      // reopening either pipe. Do not assume any particular native read size.
      if (remaining > 0) {
        expect(await next(), isNull);
        final resumed = await status();
        expect(resumed['stdout'], paused['stdout']);
        expect(resumed['stderr'], paused['stderr']);
        expect(resumed['remaining'], max(0, remaining - _itemLimit));
        expect(resumed['pending'], remaining > _itemLimit ? pending : 0);
      }

      int? exitCode;
      do {
        exitCode = await next();
      } while (exitCode == null);
      expect(exitCode, 23);
      final settled = await status();
      expect(settled['launches'], 1);
      expect(settled['exitCode'], exitCode);
      expect(settled['items'], out.items + err.items);
      for (final pipe in [out, err]) {
        expect(pipe.bytes, pipe.length);
        expect(settled[pipe.name], pipe.length);
        expect(settled['${pipe.name}Eof'], isTrue);
      }
      expect(settled['remaining'], 0);
      expect(settled['pending'], 0);
      expect(
        settled['peak'],
        inInclusiveRange(max(out.largest, err.largest), _pendingLimit),
      );
      expect(await events.moveNext().timeout(_bound), isFalse);
      clock.stop();
      print(
        '$out; $err; paused: $paused; peak=${settled['peak']}; '
        'exit=$exitCode; ${clock.elapsedMilliseconds} ms',
      );
    },
    skip: !Platform.isLinux,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

final class _ExpectedPipe {
  _ExpectedPipe(this.name, this.seed, this.length);
  final String name;
  final int seed;
  final int length;
  int bytes = 0;
  int items = 0;
  int largest = 0;

  void check(String encoded) {
    const prefix = [0xef, 0xbb, 0xbf, 0, 0xff, 0x80, 0xef, 0xbf, 0xbd];
    final List<int> chunk;
    try {
      chunk = base64Decode(encoded);
    } on FormatException {
      fail('Invalid $name base64 at byte $bytes.');
    }
    expect(chunk.length, inInclusiveRange(1, _itemLimit));
    expect(bytes + chunk.length, lessThanOrEqualTo(length));
    largest = max(largest, chunk.length);
    items++;
    // Absolute byte offsets, independent of write sizes and pipe interleaving.
    for (final byte in chunk) {
      final expected = bytes < prefix.length
          ? prefix[bytes]
          : ((seed + bytes ~/ 4) >> (24 - 8 * (bytes % 4))) & 0xff;
      if (byte != expected) fail('$name mismatch at byte $bytes.');
      bytes++;
    }
  }

  @override
  String toString() => '$name: $bytes bytes, $items items, max=$largest';
}

Future<AdeleStreamChannel> _startBackend() async {
  final sdk = backendTestSdk();
  final parent = await Directory('.dart_tool').absolute.create(recursive: true);
  final build = await parent.createTemp('byte-stream-');
  addTearDown(() => build.delete(recursive: true).timeout(_bound));
  final cwd = await Directory('${build.path}/child').create();
  for (final name in [
    'byte_stream_contract',
    'byte_stream_backend',
    'prepared_environment_capability_support',
  ]) {
    await File('test/fixtures/$name.dart.txt').copy('${build.path}/$name.dart');
  }
  await File(
    'test/fixtures/byte_stream_child.dart.txt',
  ).copy('${cwd.path}/byte_stream_child.dart');
  const compileBound = Duration(minutes: 1);
  await ContractGenerator(sdkPath: File(sdk.dart).parent.parent.path)
      .apply(File('${build.path}/byte_stream_contract.dart'), check: false)
      .timeout(compileBound);
  final hostArtifact = File('${build.path}/host.aot');
  final backend = File('${build.path}/backend.aot');
  for (final (entrypoint, artifact) in [
    ('packages/plugin_backend_host/bin/adele_backend_host.dart', hostArtifact),
    ('${build.path}/byte_stream_backend.dart', backend),
  ]) {
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: Directory.current.parent,
      entrypoint: entrypoint,
      artifact: artifact,
      stage: 'byte-stream-integration',
    ).timeout(compileBound);
  }

  final host = await PluginBackendHost.start(
    dartaotruntimeExecutable: sdk.aotRuntime,
    hostArtifactPath: hostArtifact.path,
  );
  addTearDown(() => host.close().timeout(_bound));
  final connection = await host
      .startPlugin(
        pluginId: 'test.byte-stream',
        artifactUri: backend.uri,
        arguments: [
          jsonEncode({
            'dart': sdk.dart,
            'cwd': cwd.path,
            'exposures': <Object>[],
          }),
        ],
      )
      .timeout(_bound);
  addTearDown(() => connection.close().timeout(_bound));
  return connection.channelFor(
    connection.defaultConfigurationContext,
    _service,
  );
}
