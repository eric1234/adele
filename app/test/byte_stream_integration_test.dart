@Timeout(Duration(minutes: 5))
library;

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

typedef _Start = Future<AdeleStreamChannel> Function(String scenario);
typedef _Consume = Future<_Status> Function(String outcome);
typedef _Status = Map<String, Object?>;

void main() {
  if (!Platform.isLinux) {
    test('AOT child byte streaming', () {}, skip: 'Requires Linux.');
    return;
  }
  late _Start start;
  late _Consume consume;
  setUpAll(() async {
    (start, consume) = await _prepare();
  });

  test(
    'AOT backend pauses both child pipes with credit and delivers exact bytes',
    () async {
      final out = _ExpectedPipe('stdout', 0x13570000, 4 * 1024 * 1024 + 37);
      final err = _ExpectedPipe('stderr', 0xace00000, 2 * 1024 * 1024 + 19);
      final run = _Run(await start('pressure'), out, err);

      // StreamIterator withholds replacement credit until moveNext. Wait for
      // evidence of both writers, then cross the ordinary unary lane twice.
      while (out.items == 0 || err.items == 0) {
        expect(await run.next(), isNull);
      }
      final paused = await run.checkPaused(pressure: true);
      await run.drain(paused, 23);
    },
  );

  final killed = -ProcessSignal.sigkill.signalNumber;
  for (final (scenario, code) in [('late', 47), ('resist', killed)]) {
    test('paused stop preserves suffix, stderr and exit: $scenario', () async {
      final run = _Run.small(
        await start(scenario),
        lateError: scenario == 'late',
      );
      final idle = await run.status();
      expect(idle['launches'], 0);
      expect(await run.stop(), 'inactive');
      expect(await run.status(), idle);

      final paused = await run.readExtra();
      final watch = Stopwatch()..start();
      expect(await run.stop(), 'accepted');
      final ack = watch.elapsedMicroseconds;
      expect(await run.stop(), 'duplicate');
      final stopping = {
        ...paused,
        'stopRequested': true,
        'termAttempts': 1,
        'deadlines': 1,
        'escalating': true,
      };
      // Only the resistant child is guaranteed to stay live during grace.
      if (scenario == 'resist') expect(await run.status(), stopping);

      // No moveNext: the only other changes allowed are supervision evidence.
      final exited = await run.status(waitForExit: true);
      expect(exited, {
        ...stopping,
        'escalating': false,
        'killAttempts': scenario == 'resist' ? 1 : 0,
        'exitCode': code,
      });
      print('stop ack=$ack us; paused exit=${watch.elapsedMicroseconds} us');
      final settled = await run.drain(exited, code);
      expect(await run.stop(), 'inactive');
      expect(await run.status(), settled);
    });
  }

  test('paused runtime cancellation reaps without publishing', () async {
    final run = _Run.small(await start('resist'));
    final paused = await run.readExtra();
    final watch = Stopwatch()..start();
    await run.events.cancel().timeout(_bound);
    final settled = await run.status();
    print('cancel and status=${watch.elapsedMicroseconds} us');
    expect(settled['stdout'], paused['stdout']);
    expect(settled['stderr'], paused['stderr']);
    run.checkSettlement(settled, killed, stopped: false, cancelled: true);
  });

  for (final outcome in ['continue', 'retire']) {
    test('AOT consumer holds reverse credit: $outcome', () async {
      final report = await consume(outcome);
      final checkpoint = report['checkpoint'] as _Status;
      final paused = report['paused'] as _Status;
      final delivered = checkpoint['stdout'] as int;
      final items = checkpoint['items'] as int;
      expect(checkpoint['records'], 3);
      expect(delivered, inInclusiveRange(1, 28));
      expect(checkpoint['stderr'], 0);
      expect(items, greaterThan(1));
      expect(report['pausedItems'], items);
      expect(report['pausedStops'], 0);
      expect(report['reversePause'], paused);
      _checkLive(paused, items);
      expect(paused['stderr'], 0);
      final admitted = paused['stdout'] as int;
      expect(admitted, inInclusiveRange(delivered, 29));
      _checkPending(paused, admitted - delivered);
      print('checkpoint: $checkpoint; forwarded=$items; paused: $paused');

      final retired = outcome == 'retire';
      final settled = report['settled'] as _Status;
      final consumed = retired ? checkpoint : report['summary'] as _Status;
      final largest = consumed['largest'] as int;
      expect(largest, inInclusiveRange(1, _itemLimit));
      // One credit bounds the relay to a current encoded payload, not a
      // measurement of process memory, transport copies or pipe buffers.
      expect(report['largestEncoded'], (largest + 2) ~/ 3 * 4);
      expect(report['items'], consumed['items']);
      expect(report['terminals'], retired ? 0 : 1);
      expect(report['reverseEof'], !retired);
      expect(report['stops'], retired ? 0 : 1);
      _checkSettlement(
        settled,
        retired ? killed : 47,
        stopped: !retired,
        cancelled: retired,
        items: consumed['items'] as int,
        largest: largest,
      );
      if (retired) {
        expect(report['stale'], isTrue);
        for (final key in ['stdout', 'stderr', 'pauses', 'peak']) {
          expect(settled[key], paused[key]);
        }
        print(
          'revoked=${report['revokeUs']} us; cleanup=${report['cleanupUs']} us',
        );
      } else {
        expect(consumed['ack'], 'accepted');
        expect(consumed['exitCode'], 47);
        expect(report['exited'], {
          ...paused,
          'stopRequested': true,
          'termAttempts': 1,
          'deadlines': 1,
          'exitCode': 47,
        });
        expect(consumed['stdout'], 29);
        expect(consumed['stderr'], 8);
        for (final pipe in ['stdout', 'stderr']) {
          expect(settled[pipe], consumed[pipe]);
          expect(settled['${pipe}Eof'], isTrue);
        }
        print('summary: $consumed; outer EOF=${report['eofUs']} us');
      }
      expect(report['connected'], isTrue);
      expect(report['lateEntries'], 0);
      expect(report['late'], {
        'code': 'host_invocation_unavailable',
        'stops': retired ? 0 : 1,
        // Only a continued stream requests the terminal and reverse EOF.
        'moves': (consumed['items'] as int) + (retired ? 0 : 2),
      });
      expect(report['after'], settled);
      print(
        'forwarded=${report['items']}, max encoded=${report['largestEncoded']}; '
        'settled: $settled; late: ${report['late']}',
      );
    });
  }
}

final class _Run {
  _Run(this.channel, this.out, this.err)
    : events = StreamIterator(channel.stream('$_service.run', {})) {
    addTearDown(() => events.cancel().timeout(_bound));
  }

  _Run.small(AdeleStreamChannel channel, {bool lateError = false})
    : this(
        channel,
        _ExpectedPipe.exact(
          'stdout',
          'one\ntwo\nthree\ntrailing suffix'.codeUnits,
        ),
        _ExpectedPipe.exact(
          'stderr',
          lateError ? [0xff, 0, 0x80, 84, 69, 82, 77, 10] : [],
        ),
      );

  final AdeleStreamChannel channel;
  final StreamIterator<Object?> events;
  final _ExpectedPipe out;
  final _ExpectedPipe err;
  final clock = Stopwatch()..start();

  Future<_Status> status({bool waitForExit = false}) async =>
      await channel
              .request('$_service.status', {'waitForExit': waitForExit})
              .timeout(_bound)
          as _Status;

  Future<Object?> stop() =>
      channel.request('$_service.stop', {}).timeout(_bound);

  Future<_Status?> next() async {
    try {
      if (!await events.moveNext().timeout(_bound)) {
        fail('EOF before completion.');
      }
    } on AdeleRemoteFailure catch (failure) {
      if (failure.code != 'pipe_admission_failed') rethrow;
      fail('${failure.code}: ${failure.details}');
    }
    final event = events.current as _Status;
    expect(event.length, 1);
    switch (event) {
      case {'stdout': final String chunk}:
        out.check(chunk);
      case {'stderr': final String chunk}:
        err.check(chunk);
      case {'terminal': final _Status terminal}:
        return terminal;
      default:
        fail('Unknown byte stream item.');
    }
    return null;
  }

  Future<_Status> readExtra() async {
    // The consumer alone decides to stop at the third complete record. Check
    // the entire item, including any suffix already delivered alongside it.
    while (out.records < 3) {
      expect(await next(), isNull);
    }
    expect(out.bytes, lessThan(out.length));
    final paused = await checkPaused(pressure: false);
    expect(paused['stderr'], 0);
    return paused;
  }

  Future<_Status> checkPaused({required bool pressure}) async {
    final paused = await status();
    _checkLive(paused, out.items + err.items);
    var remaining = 0;
    for (final pipe in [out, err]) {
      final admitted = paused[pipe.name] as int;
      final upper = pressure ? pipe.length ~/ 2 : pipe.length;
      expect(admitted, inInclusiveRange(pipe.bytes, upper));
      remaining += admitted - pipe.bytes;
    }
    _checkPending(paused, remaining);
    expect(await status(), paused);
    print(
      'paused: $out; $err; remaining=$remaining pending=${paused['pending']}',
    );
    return paused;
  }

  Future<_Status> drain(_Status paused, int code) async {
    // One more credit must drain from an admitted remainder, if any, without
    // reopening either pipe. Do not assume any particular native read size.
    final remaining = paused['remaining'] as int;
    final stopped = paused['stopRequested'] as bool;
    if (remaining > 0) {
      expect(await next(), isNull);
      final resumed = await status();
      expect(resumed['stdout'], paused['stdout']);
      expect(resumed['stderr'], paused['stderr']);
      final limit = stopped ? 4 : _itemLimit;
      expect(resumed['remaining'], max(0, remaining - limit));
      expect(resumed['pending'], remaining > limit ? paused['pending'] : 0);
    }

    _Status? terminal;
    do {
      terminal = await next();
    } while (terminal == null);
    for (final pipe in [out, err]) {
      expect(pipe.bytes, pipe.length);
      expect(terminal[pipe.name], pipe.length);
      expect(terminal['${pipe.name}Eof'], isTrue);
    }
    checkSettlement(terminal, code, stopped: stopped, cancelled: false);
    expect(await events.moveNext().timeout(_bound), isFalse);
    expect(await status(), terminal);
    return terminal;
  }

  void checkSettlement(
    _Status state,
    int code, {
    required bool stopped,
    required bool cancelled,
  }) {
    _checkSettlement(
      state,
      code,
      stopped: stopped,
      cancelled: cancelled,
      items: out.items + err.items,
      largest: max(out.largest, err.largest),
    );
    print('$out; $err; settled: $state; ${clock.elapsedMilliseconds} ms');
  }
}

void _checkLive(_Status paused, int items) {
  expect(paused['launches'], 1);
  expect(paused['exitCode'], isNull);
  expect(paused['stopRequested'], isFalse);
  expect(paused['termAttempts'], 0);
  expect(paused['killAttempts'], 0);
  expect(paused['deadlines'], 0);
  expect(paused['escalating'], isFalse);
  expect(paused['cancelled'], isFalse);
  expect(paused['cleaned'], isFalse);
  expect(paused['failed'], isFalse);
  expect(paused['subscriptions'], 2);
  expect(paused['terminals'], 0);
  expect(paused['items'], items);
  expect(paused['pauses'], items);
  expect(paused['paused'], isTrue);
  for (final pipe in ['stdout', 'stderr']) {
    expect(paused['${pipe}Paused'], isTrue);
    expect(paused['${pipe}Eof'], isFalse);
  }
}

void _checkPending(_Status paused, int remaining) {
  expect(paused['remaining'], remaining);
  final pending = paused['pending'] as int;
  expect(pending, remaining == 0 ? equals(0) : greaterThan(remaining));
  expect(paused['peak'], inInclusiveRange(pending, _pendingLimit));
}

void _checkSettlement(
  _Status state,
  int code, {
  required bool stopped,
  required bool cancelled,
  required int items,
  required int largest,
}) {
  expect(state['launches'], 1);
  expect(state['exitCode'], code);
  expect(state['stopRequested'], stopped);
  expect(state['termAttempts'], stopped ? 1 : 0);
  expect(
    state['killAttempts'],
    code == -ProcessSignal.sigkill.signalNumber ? 1 : 0,
  );
  expect(state['deadlines'], stopped ? 1 : 0);
  expect(state['escalating'], isFalse);
  expect(state['cancelled'], cancelled);
  expect(state['cleaned'], isTrue);
  expect(state['failed'], isFalse);
  expect(state['subscriptions'], 0);
  expect(state['terminals'], cancelled ? 0 : 1);
  expect(state['items'], items);
  expect(state['remaining'], 0);
  expect(state['pending'], 0);
  expect(state['peak'], inInclusiveRange(largest, _pendingLimit));
}

final class _ExpectedPipe {
  _ExpectedPipe(this.name, int seed, this.length)
    : expected = ((offset) {
        const prefix = [0xef, 0xbb, 0xbf, 0, 0xff, 0x80, 0xef, 0xbf, 0xbd];
        return offset < prefix.length
            ? prefix[offset]
            : ((seed + offset ~/ 4) >> (24 - 8 * (offset % 4))) & 0xff;
      });
  _ExpectedPipe.exact(this.name, List<int> sequence)
    : length = sequence.length,
      expected = sequence.elementAt;
  final String name;
  final int Function(int) expected;
  final int length;
  int bytes = 0;
  int items = 0;
  int largest = 0;
  int records = 0;

  void check(String encoded) {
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
      if (byte != expected(bytes)) fail('$name mismatch at byte $bytes.');
      if (byte == 10) records++;
      bytes++;
    }
  }

  @override
  String toString() => '$name: $bytes bytes, $items items, max=$largest';
}

Future<(_Start, _Consume)> _prepare() async {
  final sdk = backendTestSdk();
  final parent = await Directory('.dart_tool').absolute.create(recursive: true);
  final build = await parent.createTemp('byte-stream-');
  addTearDown(() => build.delete(recursive: true).timeout(_bound));
  final cwd = await Directory('${build.path}/child').create();
  for (final name in [
    'byte_stream_contract',
    'byte_stream_backend',
    'byte_stream_consumer',
    'byte_stream_driver',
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
    (
      '${build.path}/byte_stream_consumer.dart',
      File('${build.path}/consumer.aot'),
    ),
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
  String options(String scenario) => jsonEncode({
    'dart': sdk.dart,
    'cwd': cwd.path,
    'scenario': scenario,
    'exposures': <Object>[],
  });
  Future<AdeleStreamChannel> start(String scenario) async {
    final connection = await host
        .startPlugin(
          pluginId: 'test.byte-stream',
          artifactUri: backend.uri,
          arguments: [options(scenario)],
        )
        .timeout(_bound);
    addTearDown(() => connection.close().timeout(_bound));
    return connection.channelFor(
      connection.defaultConfigurationContext,
      _service,
    );
  }

  // The generated dispatcher doesn't exist when Flutter compiles this test.
  // Load it beside the temporary part using the same SDK and workspace.
  Future<_Status> consume(String outcome) async {
    final driver = await Process.start(sdk.dart, [
      '--packages=${Directory.current.parent.path}/.dart_tool/package_config.json',
      '${build.path}/byte_stream_driver.dart',
      sdk.aotRuntime,
      options('late'),
      outcome,
    ]).timeout(_bound);
    const limit = 16 * 1024;
    Future<List<int>> capture(Stream<List<int>> pipe) =>
        pipe.expand((chunk) => chunk).take(limit + 1).toList();
    final output = capture(driver.stdout);
    final errors = capture(driver.stderr);
    try {
      final code = await driver.exitCode.timeout(const Duration(minutes: 1));
      expect(code, 0, reason: utf8.decode(await errors.timeout(_bound)));
      final bytes = await output.timeout(_bound);
      expect(bytes.length, lessThanOrEqualTo(limit));
      return jsonDecode(utf8.decode(bytes)) as _Status;
    } on TimeoutException {
      driver.kill(ProcessSignal.sigkill);
      await driver.exitCode.timeout(_bound);
      rethrow;
    }
  }

  return (start, consume);
}
