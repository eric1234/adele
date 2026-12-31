part of 'foreground_process.dart';

// Process can aggregate 4 MiB plus one read on the pinned SDK. Charge the
// entire backing store, even while delivering the last byte of a subview.
const _maximumPendingBytes = 8 * 1024 * 1024;

sealed class GitSystemProgramEvent {}

final class GitSystemProgramOpened extends GitSystemProgramEvent {
  GitSystemProgramOpened._(this.handle);

  final String handle;
}

final class GitSystemProgramBytes extends GitSystemProgramEvent {
  GitSystemProgramBytes._(this.pipe, this.bytes);

  final EnvironmentProcessOutputStream pipe;
  final Uint8List bytes;
}

final class GitSystemProgramCompleted extends GitSystemProgramEvent {
  GitSystemProgramCompleted._(this.exitCode, this.stop);

  final int exitCode;

  /// Null without an accepted request. Each attempt reports OS acceptance,
  /// not causation; killSent is null if the leader exited before escalation.
  final ({bool termSent, bool? killSent})? stop;
}

/// One lazy run. Bytes are provisional until completion AND clean stream EOF.
final class GitSystemProgramInvocation {
  GitSystemProgramInvocation._(this._probe, this._request) {
    _execution = _BufferedProcessExecution.system(_probe, invocation: this);
    _controller = StreamController(
      sync: true,
      onListen: () => _settled = _run(),
      onPause: _pauseReads,
      onResume: () {
        _resumed = true;
        _wake();
      },
      onCancel: _cancel,
    );
  }

  final GitSystemProgramProbe _probe;
  final EnvironmentSystemProgramExecutionRequest _request;
  ({String path, int device, int inode})? _directory;
  String? _handle;
  late final _BufferedProcessExecution _execution;
  late final StreamController<GitSystemProgramEvent> _controller;
  late final Future<void> _settled;
  bool _cancelled = false;
  bool _resumed = false;
  bool? _termSent;
  bool? _killSent;
  Completer<void>? _waiting;
  Timer? _turn;
  Uint8List? _pending;
  int _offset = 0;
  EnvironmentProcessOutputStream? _lastPipe;
  int _closedPipes = 0;

  Stream<GitSystemProgramEvent> get events => _controller.stream;
  int get retainedBytes => _pending?.buffer.lengthInBytes ?? 0;

  EnvironmentSystemProgramStop stop() {
    if (_handle == null ||
        _execution._leaderExited ||
        _execution._failure != null ||
        _execution._result.isCompleted) {
      return EnvironmentSystemProgramStop.inactive;
    }
    // Control must not depend on when the next stream credit arrives.
    try {
      _probe._requireBinding();
      _execution._requireLive();
    } on EnvironmentFailure catch (failure) {
      if (failure.code != 'environment_not_live' &&
          failure.code != 'process_timed_out') {
        rethrow;
      }
      return EnvironmentSystemProgramStop.inactive;
    }
    if (_termSent != null) return EnvironmentSystemProgramStop.duplicate;
    unawaited(
      _execution._observe(
        _execution._terminateProcessGroup(stop: this),
        'process_cleanup_failed',
      ),
    );
    return EnvironmentSystemProgramStop.accepted;
  }

  Future<void> _run() async {
    try {
      await _probe._owner._admit(_execution);
    } on EnvironmentFailure catch (failure, stack) {
      if (!_cancelled) _controller.addError(failure, stack);
    } finally {
      unawaited(_controller.close());
    }
  }

  Future<void>? _cancel() {
    if (_controller.isClosed) return null;
    _cancelled = true;
    _execution._abort(
      _execution._error('process_cancelled', 'Execution cancelled.'),
    );
    return _settled;
  }

  Future<void> _complete(int code) async {
    // Demand can change even while validating an empty run. Never enqueue a
    // stale completion behind a pause or retire its deadline early.
    do {
      while (_controller.isPaused) {
        _execution._requireLive();
        await _wait();
      }
      _resumed = false;
      await _validate();
      _execution._requireLive();
    } while (_controller.isPaused || _resumed);
    _probe._requireBinding();
    _execution._deadline?.cancel();
    _execution._result.complete();
    final sent = _termSent;
    _controller.add(
      GitSystemProgramCompleted._(
        code,
        sent == null ? null : (termSent: sent, killSent: _killSent),
      ),
    );
  }

  Future<void> _validate() async {
    try {
      await _probe._environment.validateGitCheckout();
      if (_probe._launcher case final launcher?) {
        await _probe._validate(launcher);
      }
      if (_directory != null && _execution._failure == null) {
        await _validateDirectory();
      }
    } finally {
      _probe._requireBinding();
    }
  }

  // Establish before the re-probe; compare again at launch, resume and EOF.
  Future<String> _validateDirectory() async {
    void requireLive() {
      _probe._requireBinding();
      _execution._requireLive();
    }

    try {
      final current = await GitPathInspector.inspectWorkingDirectory(
        _probe._environment,
        _request.workingDirectory!,
        requireLive,
      );
      _directory ??= current;
      if (current != _directory) {
        throw _execution._error(
          'process_working_directory_changed',
          'The process working directory changed.',
        );
      }
      return current.path;
    } on EnvironmentFailure catch (failure) {
      // Direct workspace failures may carry path details.
      throw _execution._error(failure.code, failure.message);
    } on FileSystemException {
      throw _execution._error(
        'unreadable',
        'The working directory could not be inspected.',
      );
    } finally {
      _probe._requireBinding();
    }
  }

  void _pauseReads() {
    for (final subscription in _execution._subscriptions) {
      if (!subscription.isPaused) subscription.pause();
    }
  }

  void _admit(EnvironmentProcessOutputStream pipe, List<int> bytes) {
    if (_execution._failure != null || bytes.isEmpty) return;
    _pauseReads();
    final size = bytes is Uint8List ? bytes.buffer.lengthInBytes : bytes.length;
    if (_pending != null || size > _probe._owner.maximumPendingBytes) {
      _execution._abort(
        _execution._error(
          'process_output_overflow',
          'The pending process output limit was exceeded.',
        ),
      );
      return;
    }
    _pending = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    _offset = 0;
    _lastPipe = pipe;
    _wake();
  }

  Future<void> _wait() => (_waiting = Completer<void>()).future;

  void _wake() {
    _turn?.cancel();
    _turn = null;
    _waiting?.complete();
    _waiting = null;
  }

  void _discard() {
    _pending = null;
    _wake();
  }

  Future<void> _drain(Process process) async {
    final subscriptions = _execution._subscriptions;
    for (final (pipe, source) in [
      (EnvironmentProcessOutputStream.stdout, process.stdout),
      (EnvironmentProcessOutputStream.stderr, process.stderr),
    ]) {
      subscriptions.add(
        source.listen(
          (bytes) => _admit(pipe, bytes),
          onDone: () {
            _closedPipes++;
            _wake();
          },
          onError: (Object _, StackTrace _) => _execution._abort(
            _execution._error(
              'process_output_failed',
              'The process output read failed.',
            ),
          ),
          cancelOnError: true,
        ),
      );
    }
    if (_controller.isPaused) _pauseReads();
    while (true) {
      _execution._requireLive();
      if (_controller.isPaused) {
        await _wait();
        continue;
      }
      if (_resumed) {
        _resumed = false;
        await _validate();
        continue;
      }
      if (_handle == null) {
        // The supervisor owns the process, exit watcher and both pipes. No
        // bytes (or even an empty run's completion) may precede this event.
        _probe._requireBinding();
        final handle = _newProfileGeneration();
        _handle = handle;
        _controller.add(GitSystemProgramOpened._(handle));
        continue;
      }
      if (_pending == null) {
        if (_closedPipes == 2) return;
        // Give the other pipe first opportunity. Neither reads again until
        // the single admitted allocation has been delivered in full.
        final next = _wait();
        final order = _lastPipe == EnvironmentProcessOutputStream.stdout
            ? subscriptions.reversed
            : subscriptions;
        for (final subscription in order) {
          if (subscription.isPaused) subscription.resume();
        }
        await next;
        continue;
      }
      _deliver();
      if (_execution._failure != null || _controller.isPaused) continue;
      // Yield even under continuous pressure so deadlines and exit progress.
      _turn = Timer(Duration.zero, _wake);
      await _wait();
    }
  }

  void _deliver() {
    _probe._requireBinding();
    final bytes = _pending!;
    final end = min(bytes.length, _offset + _probe._owner.maximumChunkBytes);
    final chunk = bytes.sublist(_offset, end);
    _offset = end;
    if (end == bytes.length) _pending = null;
    _controller.add(GitSystemProgramBytes._(_lastPipe!, chunk));
  }
}
