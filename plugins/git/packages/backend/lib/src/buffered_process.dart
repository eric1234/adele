part of 'foreground_process.dart';

const Duration _bufferedCleanupDeadline = Duration(seconds: 1);

final class _BufferedProcessExecution {
  _BufferedProcessExecution(
    this.owner,
    this.environmentId,
    this.environment,
    this.direct,
  ) : probe = null,
      invocation = null,
      output = null;

  _BufferedProcessExecution.system(
    GitSystemProgramProbe program, {
    this.output,
    this.invocation,
  }) : probe = program,
       owner = program._owner,
       environmentId = program._environmentId,
       environment = program._environment,
       direct = null;

  final GitProcessSupervisor owner;
  final EnvironmentId environmentId;
  final WorktreeEnvironment environment;
  final EnvironmentBufferedProcessRequest? direct;
  final GitSystemProgramProbe? probe;
  final _SearchOutput<Object>? output;
  final GitSystemProgramInvocation? invocation;
  GitSystemProgramProbe? _reprobe;
  Duration get _timeout {
    if (invocation != null) return owner.streamDeadline;
    if (output != null) return owner.searchDeadline;
    return Duration(seconds: direct?.timeoutSeconds ?? 2);
  }

  final _result = Completer<EnvironmentBufferedProcessResult?>();
  final Completer<void> _interrupted = Completer<void>();
  final Completer<bool> _finished = Completer<bool>();
  final Stopwatch _watch = Stopwatch();
  final _buffered = BoundedProcessOutput();
  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _deadline;
  EnvironmentFailure? _failure;
  _ProcessGroup? _child;
  Future<void>? _stdinDone;
  Future<void>? _cleanup;
  bool _starting = false;

  Future<EnvironmentBufferedProcessResult?> run() {
    _watch.start();
    _deadline = Timer(_timeout, _timeOut);
    unawaited(_execute());
    return _result.future;
  }

  void _timeOut() => _abort(
    _error('process_timed_out', 'The buffered process deadline expired.'),
  );

  void _requireLive() {
    // Async callbacks and synchronous encoding can outrun the timer event.
    if (_watch.elapsed >= _timeout) _timeOut();
    if (_failure case final failure?) throw failure;
  }

  Future<void> close() async {
    _abort(
      _error(
        'process_provider_closed',
        'The Environment provider is shutting down.',
      ),
    );
    try {
      if (await _finished.future.timeout(_bufferedCleanupDeadline)) return;
    } on TimeoutException {
      // Do not release a pending start: _execute still owns its late result.
    }
    throw _error(
      'process_cleanup_failed',
      'Buffered process startup or cleanup did not settle during shutdown.',
    );
  }

  Future<void> _execute() async {
    try {
      if (invocation != null) {
        GitSystemProgramProbe._requireExecutionPlatform();
      } else {
        _requireSupportedPlatform();
      }
      _requireLive();
      final program = probe;
      final discovery = output;
      final stream = invocation;
      final cwd = direct?.relativeWorkingDirectory ?? '';
      var arguments = program?._request.arguments ?? direct!.arguments;
      if (discovery != null || stream != null) {
        await environment.validateGitCheckout();
        program!._requireBinding();
        _requireLive();
        if (stream != null && stream._request.workingDirectory != null) {
          await stream._validateDirectory();
          _requireLive();
        }
        // Reconstruct the private observation once. The outer deadline and
        // cancellation own this probe, including a pending native start.
        _reprobe = program;
        if (stream != null) {
          final observed = await program.observe();
          if (observed.observationId != stream._request.expectedObservationId) {
            throw _error(
              'system_program_observation_changed',
              'The system program observation changed.',
            );
          }
          arguments = stream._request.arguments;
        } else {
          final observed = await _searchProfile(program);
          if (observed.profileId != discovery!.records.expectedProfileId) {
            throw _error(
              environmentSearchProfileChangedCode,
              'The search profile changed.',
            );
          }
        }
        _reprobe = null;
        _requireLive();
      }
      if (discovery != null) {
        final directory = await discovery.records.validateScope(
          environment,
          _requireLive,
        );
        arguments = await discovery.records.arguments(
          directChildNames(directory, _requireLive),
        );
        _requireLive();
        await discovery.prepare();
        _requireLive();
      }
      final workingDirectory = await environment.resolveProcessWorkingDirectory(
        cwd,
      );
      _requireLive();
      final childEnvironment = program == null
          ? _childEnvironment(workingDirectory)
          : const {'LC_ALL': 'C'};
      final executable = program == null
          ? await _resolveExecutable(
              direct!.program,
              workingDirectory,
              childEnvironment['PATH']!,
            )
          : discovery == null && stream == null
          ? await program._resolve()
          : program._executable;
      _requireLive();
      final launcher = await _resolveSetSid();
      _requireLive();
      final revalidated = await environment.resolveProcessWorkingDirectory(cwd);
      if (revalidated.path != workingDirectory.path) {
        throw _error(
          'process_working_directory_changed',
          'The process working directory changed while it was being resolved.',
        );
      }
      final input = direct == null
          ? const <int>[]
          : decodeEnvironmentProcessBytes(
              direct!.stdinBase64,
              maximumBytes: environmentBufferedProcessStdinLimit,
            );
      var childDirectory = revalidated.path;
      if (program != null) {
        if (revalidated.path != environment.root.path) {
          throw _error(
            'system_program_root_changed',
            'The Environment root changed.',
          );
        }
        await environment.validateGitCheckout();
        await program._validate(launcher);
        if (discovery != null) {
          childDirectory = await discovery.records.validateScope(
            environment,
            _requireLive,
          );
        } else if (stream == null) {
          childDirectory = '/';
        } else if (stream._request.workingDirectory != null) {
          childDirectory = await stream._validateDirectory();
        }
        program._requireBinding();
      }
      _requireLive();
      final _ProcessGroup child;
      _starting = true;
      try {
        child = await owner._launch(
          launcher: launcher,
          executable: executable,
          arguments: arguments,
          workingDirectory: childDirectory,
          environment: childEnvironment,
        );
      } on ProcessException {
        throw _error(
          'process_start_failed',
          'The buffered process could not be started.',
        );
      } finally {
        _starting = false;
      }
      _child = child;
      final process = child.process;
      final exited = _observe(
        child.exitCode.then((_) => child.terminate()),
        'process_execution_failed',
      );
      final pipes = <Future<void>>[
        if (discovery != null) _consumeSearch(process.stdout, discovery),
        if (stream == null)
          _buffered
              .collect(
                stdout: discovery == null ? process.stdout : null,
                stderr: process.stderr,
                stdoutLimit: program == null
                    ? environmentBufferedProcessStdoutLimit
                    : environmentSystemProgramPipeLimit,
                stderrLimit: program == null
                    ? environmentBufferedProcessStderrLimit
                    : environmentSystemProgramPipeLimit,
                onSubscription: _subscriptions.add,
              )
              .onError<EnvironmentFailure>((error, _) => _outputFailed(error)),
      ];
      // Observe sink errors immediately, not only after awaiting flush/close.
      _stdinDone = _observe(process.stdin.done, 'process_stdin_failed');
      final inputDone = _observe(
        _writeInput(process, _failure == null ? input : const []),
        'process_stdin_failed',
      );
      // Opening can synchronously trigger cancellation: own stdin first.
      if (stream != null) pipes.add(stream._drain(process));
      await Future.any<void>([
        Future.wait<void>([exited, ...pipes, inputDone], eagerError: true),
        _interrupted.future,
      ]);
      _requireLive();
      if (discovery != null) {
        await discovery.seal(await child.exitCode, _buffered.takeStderr());
        _requireLive();
      }
      await Future.any<void>([_cleanUp(), _interrupted.future]);
      _requireLive();
      if (stream != null) {
        await stream._complete(await child.exitCode);
        return;
      }
      if (discovery != null) {
        for (final path in discovery.paths) {
          _requireLive();
          await environment.validateDiscoveredFile(
            path,
            discovery.records.scope,
          );
        }
        // The hit proving truncation must also be a confined regular file.
        // Keep its identity out of both the result and failure details.
        if (discovery.extraPath case final path?) {
          _requireLive();
          try {
            await environment.validateDiscoveredFile(
              path,
              discovery.records.scope,
            );
          } on EnvironmentFailure {
            throw _error('search_invalid_output', 'Invalid search output.');
          }
        }
        await discovery.records.validateScope(environment, _requireLive);
      }
      if (program != null) {
        await environment.validateGitCheckout();
        await program._validate(launcher);
        program._requireBinding();
      }
      final result = discovery == null
          ? _buffered.takeResult(await child.exitCode)
          : null;
      _requireLive();
      _deadline?.cancel();
      _result.complete(result);
    } on Object catch (error) {
      _abort(
        error is EnvironmentFailure
            ? error
            : _error(
                'process_execution_failed',
                'The buffered process execution failed.',
              ),
      );
    } finally {
      _deadline?.cancel();
      var cleaned = false;
      try {
        // This continuation deliberately outlives bounded caller settlement.
        // An unresolved start or native cleanup remains in the owner's set.
        await _cleanUp();
        _subscriptions.clear();
        cleaned = true;
        owner._buffered.remove(this);
      } on Object {
        _abort(_error('process_cleanup_failed', 'Process cleanup failed.'));
      }
      _finished.complete(cleaned);
    }
  }

  Future<void> _writeInput(Process process, List<int> input) async {
    var consumed = input.isEmpty;
    Stream<List<int>> bytes() async* {
      if (input.isNotEmpty) yield input;
      consumed = true;
    }

    // Dart destroys the stdin socket on process exit, which can resolve a
    // pending addStream/flush without a write error. Its paused source is then
    // cancelled: resumption past yield, not flush alone, proves full admission.
    try {
      await process.stdin.addStream(bytes());
      if (!consumed) {
        throw _error(
          'process_stdin_failed',
          'The process did not accept all input.',
        );
      }
      await process.stdin.flush();
    } finally {
      await process.stdin.close();
    }
    await _stdinDone;
  }

  Future<void> _observe(Future<dynamic> future, String code) async {
    try {
      await future;
    } on Object {
      _abort(_error(code, 'Buffered process I/O did not complete.'));
    }
  }

  void _outputFailed(EnvironmentFailure failure) =>
      _abort(_error(failure.code, failure.message, details: failure.details));

  Future<void> _consumeSearch(
    Stream<List<int>> source,
    _SearchOutput<Object> discovery,
  ) async {
    final done = Completer<void>();
    // asyncMap pauses the native pipe until the worker acknowledges each
    // chunk. Neither side queues arbitrary output while matching.
    _subscriptions.add(
      source
          .asyncMap(discovery.consume)
          .listen(
            (stop) {
              if (stop && !_child!.leaderExited) {
                discovery.stopping = true;
                unawaited(
                  _observe(_child!.terminate(), 'process_cleanup_failed'),
                );
              }
            },
            onDone: done.complete,
            onError: done.completeError,
            cancelOnError: true,
          ),
    );
    try {
      await done.future;
    } on Object catch (error) {
      _abort(
        error is EnvironmentFailure
            ? error
            : _error(
                'process_output_failed',
                'The process output read failed.',
              ),
      );
    }
  }

  void _abort(EnvironmentFailure failure) {
    if (_failure != null || _result.isCompleted) return;
    _failure = failure;
    _deadline?.cancel();
    _buffered.discard();
    invocation?._discard();
    _interrupted.complete();
    unawaited(_failAfterCleanup());
  }

  Future<void> _failAfterCleanup() async {
    var cleanupIncomplete = _starting;
    var failure = _failure!;
    try {
      var cleanup = _cleanUp();
      if (invocation case final stream?) {
        cleanup = cleanup.whenComplete(() async {
          try {
            await stream._validate();
          } on EnvironmentFailure catch (error) {
            failure = error;
          }
        });
      }
      await cleanup.timeout(_bufferedCleanupDeadline);
    } on Object {
      cleanupIncomplete = true;
    }
    if (_result.isCompleted) return;
    _result.completeError(
      cleanupIncomplete
          ? _error(
              failure.code,
              failure.message,
              details: {...failure.details, 'cleanupIncomplete': true},
            )
          : failure,
    );
  }

  Future<void> _cleanUp() {
    if (_reprobe case final probe?) {
      // The caller's wait is bounded separately. Keep joining a late probe
      // until its own native cleanup settles, not just until close times out.
      probe._execution._abort(_failure!);
      return Future.wait([
        probe._execution._finished.future.then((cleaned) {
          if (!cleaned) {
            throw _error('process_cleanup_failed', 'Probe cleanup failed.');
          }
        }),
        if (output != null) output!.close(),
      ]);
    }
    final child = _child;
    // Never memoize absence: Process.start may still return an owned resource.
    if (child == null) return output?.close() ?? Future<void>.value();
    return _cleanup ??= Future.wait<void>([
      child.terminate(),
      if (output != null) output!.close(),
      for (final subscription in _subscriptions) subscription.cancel(),
      () async {
        try {
          await child.process.stdin.close();
        } on Object {
          // Input failure already prevents success; still join sink settlement.
        }
        await _stdinDone;
      }(),
    ]);
  }

  EnvironmentFailure _error(
    String code,
    String message, {
    Map<String, Object?> details = const {},
  }) => EnvironmentFailure(
    code: code,
    message: message,
    details: {'environmentId': environmentId.value, ...details},
  );
}
