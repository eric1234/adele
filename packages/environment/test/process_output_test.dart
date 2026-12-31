import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_environment/process_output.dart';
import 'package:test/test.dart';

void main() {
  test('raw reads preserve the view and stop without EOF on abort', () async {
    final source = StreamController<List<int>>(sync: true);
    final view = Uint8List.sublistView(Uint8List(128), 7, 9);
    final reads = <List<int>>[];
    var aborted = false;
    final subscription = listenToProcessPipe(
      source.stream,
      isAborted: () => aborted,
      onData: reads.add,
      onDone: () => fail('Cancellation is not EOF'),
      onFailure: (error) => fail('$error'),
    );
    subscription.pause();
    expect(source.isPaused, isTrue);
    subscription.resume();
    source.add(view);
    expect(reads.single, same(view));
    aborted = true;
    source.add(view);
    await subscription.cancel();
    await source.close();
    expect(reads, hasLength(1));
  });

  test(
    'exact fits own the visible bytes before the source reuses them',
    () async {
      final stdout = StreamController<List<int>>(sync: true);
      final stderr = StreamController<List<int>>(sync: true);
      final output = BoundedProcessOutput();
      final done = output.collect(
        stdout: stdout.stream,
        stderr: stderr.stream,
        stdoutLimit: 3,
        stderrLimit: 1,
        onSubscription: (subscription) => addTearDown(subscription.cancel),
      );
      final backing = Uint8List(128)..setAll(7, [0, 255]);
      stdout.add(Uint8List.sublistView(backing, 7, 9));
      backing.fillRange(0, backing.length, 42);
      stderr.add([128]);
      stdout.add([13]);
      expect(output.retainedBytes, 4);
      await stdout.close();
      expect(() => output.takeResult(0), throwsStateError);
      await stderr.close();
      await done;
      final result = output.takeResult(23);
      expect(result.exitCode, 23);
      expect(base64Decode(result.stdoutBase64), [0, 255, 13]);
      expect(base64Decode(result.stderrBase64), [128]);
      expect(output.retainedBytes, 0);
    },
  );

  test('separately consumed stdout cannot yield a buffered result', () async {
    final output = BoundedProcessOutput();
    await output.collect(
      stdout: null,
      stderr: Stream.value([255]),
      onSubscription: (subscription) => addTearDown(subscription.cancel),
    );
    expect(() => output.takeResult(0), throwsStateError);
    expect(output.takeStderr(), [255]);
    expect(output.retainedBytes, 0);
  });

  for (final overflow in [true, false]) {
    final code = overflow ? 'process_output_overflow' : 'process_output_failed';
    test('$code fails before sibling EOF or owner cancellation', () async {
      final stdout = StreamController<List<int>>(sync: true);
      final stderr = StreamController<List<int>>(sync: true);
      final subscriptions = <StreamSubscription<List<int>>>[];
      final output = BoundedProcessOutput();
      final done = output.collect(
        stdout: stdout.stream,
        stderr: stderr.stream,
        stderrLimit: 1,
        onSubscription: subscriptions.add,
      );
      final waiting = Future.wait<void>([
        done,
        Completer<void>().future,
      ], eagerError: true);
      stdout.add([1]);
      stderr.add([2]);
      expect(output.retainedBytes, 2);
      if (overflow) {
        stderr.add([3]);
      } else {
        stderr.addError(StateError('native error at /private/path'));
      }
      stdout.add([4]);
      await expectLater(
        waiting.timeout(Duration.zero),
        throwsA(
          isA<EnvironmentFailure>()
              .having((e) => e.code, 'code', code)
              .having((e) => e.message, 'message', isNot(contains('/private')))
              .having(
                (e) => e.details,
                'details',
                overflow
                    ? {'stream': 'stderr', 'maximumBytes': 1}
                    : <String, Object?>{},
              ),
        ),
      );
      expect(output.retainedBytes, 0);
      expect(() => output.takeResult(0), throwsStateError);
      expect(stdout.hasListener && stderr.hasListener, isTrue);
      await Future.wait(subscriptions.map((s) => s.cancel()));
      expect(stdout.hasListener || stderr.hasListener, isFalse);
      await stdout.close();
      await stderr.close();
    });
  }
}
