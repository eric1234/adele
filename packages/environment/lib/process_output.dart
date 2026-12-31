import 'dart:async';
import 'dart:typed_data';

import 'adele_environment.dart';

/// Delivers the original byte views directly on the source subscription.
/// The caller owns flow control and cancellation, including after [onFailure].
StreamSubscription<List<int>> listenToProcessPipe(
  Stream<List<int>> source, {
  required bool Function() isAborted,
  required void Function(List<int>) onData,
  required void Function() onDone,
  required void Function(EnvironmentFailure) onFailure,
}) {
  var failed = false;
  return source.listen(
    (bytes) {
      if (!failed && !isAborted()) onData(bytes);
    },
    onDone: () {
      if (!failed && !isAborted()) onDone();
    },
    // Report before cancellation: native cleanup can itself be asynchronous.
    onError: (Object _) {
      if (failed || isAborted()) return;
      failed = true;
      onFailure(
        const EnvironmentFailure(
          code: 'process_output_failed',
          message: 'The process output read failed.',
          details: {},
        ),
      );
    },
  );
}

/// One child's bounded output. The caller joins [collect] with input and exit,
/// calls [discard] on abort and cancels the subscriptions it receives.
final class BoundedProcessOutput {
  BytesBuilder? _stdout;
  final _stderr = BytesBuilder();
  Completer<void>? _done;
  bool _discarded = false;

  int get retainedBytes => (_stdout?.length ?? 0) + _stderr.length;

  /// Attach once, passing null for [stdout] if it has a separate consumer.
  /// Fails on the first error, without waiting for EOF on either pipe.
  Future<void> collect({
    required Stream<List<int>>? stdout,
    required Stream<List<int>> stderr,
    required void Function(StreamSubscription<List<int>>) onSubscription,
    int stdoutLimit = environmentBufferedProcessStdoutLimit,
    int stderrLimit = environmentBufferedProcessStderrLimit,
  }) {
    if (_done != null) throw StateError('Process output already attached.');
    RangeError.checkValueInInterval(
      stdoutLimit,
      0,
      environmentBufferedProcessStdoutLimit,
    );
    RangeError.checkValueInInterval(
      stderrLimit,
      0,
      environmentBufferedProcessStderrLimit,
    );
    final done = _done = Completer<void>();
    final pipes = [
      if (stdout != null)
        ('stdout', stdout, _stdout = BytesBuilder(), stdoutLimit),
      ('stderr', stderr, _stderr, stderrLimit),
    ];
    var remaining = pipes.length;

    void fail(EnvironmentFailure failure) {
      discard();
      done.completeError(failure);
    }

    for (final (pipe, source, buffer, limit) in pipes) {
      onSubscription(
        listenToProcessPipe(
          source,
          isAborted: () => _discarded,
          onData: (bytes) {
            if (bytes.length > limit - buffer.length) {
              fail(
                EnvironmentFailure(
                  code: 'process_output_overflow',
                  message:
                      'The buffered process output exceeded its byte limit.',
                  details: {'stream': pipe, 'maximumBytes': limit},
                ),
              );
              return;
            }
            // BytesBuilder copies only the visible bytes, not their backing.
            buffer.add(bytes);
          },
          onDone: () {
            if (--remaining == 0) done.complete();
          },
          onFailure: fail,
        ),
      );
    }
    return done.future;
  }

  void discard() {
    _discarded = true;
    _stdout?.clear();
    _stderr.clear();
  }

  void _requireComplete() {
    if (_discarded || _done?.isCompleted != true) {
      throw StateError('Process output is not available.');
    }
  }

  /// Take diagnostics when stdout has a separate consumer.
  Uint8List takeStderr() {
    _requireComplete();
    if (_stdout != null) throw StateError('Use takeResult for both pipes.');
    _discarded = true;
    return _stderr.takeBytes();
  }

  EnvironmentBufferedProcessResult takeResult(int exitCode) {
    _requireComplete();
    final stdout = _stdout;
    if (stdout == null) throw StateError('Only stderr was collected.');
    _discarded = true;
    return EnvironmentBufferedProcessResult(
      exitCode: exitCode,
      stdoutBase64: encodeEnvironmentProcessBytes(
        stdout.takeBytes(),
        maximumBytes: environmentBufferedProcessStdoutLimit,
      ),
      stderrBase64: encodeEnvironmentProcessBytes(
        _stderr.takeBytes(),
        maximumBytes: environmentBufferedProcessStderrLimit,
      ),
    );
  }
}
