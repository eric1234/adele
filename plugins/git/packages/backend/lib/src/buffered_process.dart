part of 'foreground_process.dart';

const Duration _bufferedCleanupDeadline = Duration(seconds: 1);

/// Internal startup seam for testing ownership of late native starts.
typedef GitBufferedProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      required String workingDirectory,
      required Map<String, String> environment,
    });

Future<Process> _startBufferedProcess(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
}) => Process.start(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  environment: environment,
  includeParentEnvironment: false,
  runInShell: false,
  mode: ProcessStartMode.normal,
);

final class GitBufferedProcessSupervisor {
  GitBufferedProcessSupervisor({
    GitBufferedProcessStarter? startProcess,
    List<String>? searchInstallationDirectories,
    this.searchDeadline = const Duration(seconds: 30),
    this.streamDeadline = const Duration(seconds: 30),
    this.maximumPendingBytes = _maximumPendingBytes,
    this.maximumChunkBytes = environmentSystemProgramChunkLimit,
  }) : _startProcess = startProcess ?? _startBufferedProcess,
       _systemDirectories = List.unmodifiable(
         searchInstallationDirectories ?? const ['/usr/bin', '/usr/local/bin'],
       ) {
    RangeError.checkValueInInterval(
      maximumPendingBytes,
      1,
      _maximumPendingBytes,
    );
    RangeError.checkValueInInterval(
      maximumChunkBytes,
      1,
      environmentSystemProgramChunkLimit,
    );
    if (streamDeadline <= Duration.zero ||
        streamDeadline > const Duration(seconds: 30)) {
      throw ArgumentError.value(streamDeadline);
    }
  }

  final GitBufferedProcessStarter _startProcess;
  final List<String> _systemDirectories;
  final Duration searchDeadline;
  final Duration streamDeadline;
  final int maximumPendingBytes;
  final int maximumChunkBytes;
  late final String _generation = _newProfileGeneration();
  final Set<_BufferedProcessExecution> _active = <_BufferedProcessExecution>{};
  bool _closing = false;
  Future<void>? _closeFuture;

  /// Includes pending starts and cleanup, even after their caller has failed.
  int get activeExecutionCount => _active.length;

  int get retainedOutputBytes => _active.fold(
    0,
    (total, execution) =>
        total +
        execution._stdout.length +
        execution._stderr.length +
        (execution.invocation?.retainedBytes ?? 0),
  );

  Future<EnvironmentBufferedProcessResult> run({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required EnvironmentBufferedProcessRequest request,
  }) => _buffer(
    _BufferedProcessExecution(this, environmentId, environment, request),
  );

  GitSystemProgramInvocation streamSystemProgram({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required EnvironmentSystemProgramExecutionRequest request,
  }) => GitSystemProgramInvocation._(
    GitSystemProgramProbe(
      supervisor: this,
      environmentId: environmentId,
      environment: environment,
      requireBinding: requireBinding,
      request: request.probe,
    ),
    request,
  );

  EnvironmentSystemProgramStop stopSystemProgram(
    EnvironmentId id,
    String handle,
  ) {
    GitSystemProgramProbe._requireExecutionPlatform();
    validateEnvironmentSystemProgramHandle(handle);
    for (final execution in _active) {
      final run = execution.invocation;
      if (execution.environmentId == id &&
          run != null &&
          run._handle == handle) {
        return run.stop();
      }
    }
    return EnvironmentSystemProgramStop.inactive;
  }

  Future<EnvironmentSearchProfile> describeSearch({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
  }) async {
    if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
      throw _searchUnavailable;
    }
    final probe = _searchProbe(
      this,
      environmentId,
      environment,
      requireBinding,
    );
    try {
      return await _searchProfile(probe);
    } on EnvironmentFailure catch (failure) {
      throw _searchFailure(failure);
    }
  }

  Stream<EnvironmentFileDiscoveryResult> discoverFiles({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required EnvironmentFileDiscoveryRequest request,
    EnvironmentSearchScope? scope,
  }) => _search(
    environmentId,
    environment,
    requireBinding,
    _PathRecords(request, scope),
  );

  Stream<EnvironmentContentSearchResult> searchContent({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required EnvironmentContentSearchRequest request,
  }) => _search(
    environmentId,
    environment,
    requireBinding,
    _ContentRecords(request),
  );

  Stream<EnvironmentExternalContentSearchResult> searchExternalContent({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required EnvironmentExternalContentSearchRequest request,
  }) =>
      _search(
        environmentId,
        environment,
        requireBinding,
        _ContentRecords.external(request),
      ).map(
        (content) => EnvironmentExternalContentSearchResult(
          scope: request.scope,
          content: content,
        ),
      );

  Stream<T> _search<T extends Object>(
    EnvironmentId environmentId,
    WorktreeEnvironment environment,
    int Function() requireBinding,
    _SearchRecords<T> records,
  ) {
    final output = _SearchOutput(records);
    final probe = _searchProbe(
      this,
      environmentId,
      environment,
      requireBinding,
    );
    final execution = _BufferedProcessExecution.system(probe, output: output);
    late final StreamController<T> controller;
    controller = StreamController(
      onListen: () async {
        try {
          await _admit(execution);
          requireBinding();
          controller.add(output.result);
        } on EnvironmentFailure catch (failure, stack) {
          controller.addError(_searchFailure(failure), stack);
        } on Object catch (error, stack) {
          controller.addError(error, stack);
        } finally {
          unawaited(controller.close());
        }
      },
      onCancel: () async {
        if (_active.contains(execution)) await execution.close();
      },
    );
    return controller.stream;
  }

  Future<EnvironmentBufferedProcessResult> _buffer(
    _BufferedProcessExecution execution,
  ) async => (await _admit(execution))!;

  Future<EnvironmentBufferedProcessResult?> _admit(
    _BufferedProcessExecution execution,
  ) {
    if (_closing) {
      return Future<EnvironmentBufferedProcessResult?>.error(
        const EnvironmentFailure(
          code: 'process_provider_closed',
          message: 'The Environment provider is shutting down.',
          details: <String, Object?>{},
        ),
      );
    }
    _active.add(execution);
    return execution.run();
  }

  Future<void> close() {
    _closing = true;
    return _closeFuture ??= Future.wait<void>(
      _active.toList(growable: false).map((execution) => execution.close()),
    );
  }
}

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

  final GitBufferedProcessSupervisor owner;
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
  final BytesBuilder _stdout = BytesBuilder();
  final BytesBuilder _stderr = BytesBuilder();
  final List<StreamSubscription<Object?>> _subscriptions = [];
  Timer? _deadline;
  EnvironmentFailure? _failure;
  Process? _process;
  Future<void>? _stdinDone;
  Future<int>? _exitCode;
  Future<void>? _termination;
  Future<void>? _cleanup;
  bool _leaderExited = false;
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
      final Process process;
      _starting = true;
      try {
        process = await owner._startProcess(
          launcher,
          ['--', executable, ...arguments],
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
      // A timeout/shutdown can win Process.start. Attach ownership before any
      // liveness check so its eventual resource is always drained and killed.
      _process = process;
      _exitCode = process.exitCode.then((code) {
        _leaderExited = true;
        return code;
      });
      final exited = _observe(
        _exitCode!.then((_) => _terminateProcessGroup()),
        'process_execution_failed',
      );
      final pipes = <Future<void>>[
        if (stream == null) ...[
          _collect(
            process.stdout,
            _stdout,
            program == null
                ? environmentBufferedProcessStdoutLimit
                : environmentSystemProgramPipeLimit,
            'stdout',
          ),
          _collect(
            process.stderr,
            _stderr,
            program == null
                ? environmentBufferedProcessStderrLimit
                : environmentSystemProgramPipeLimit,
            'stderr',
          ),
        ],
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
        await discovery.seal(await _exitCode!, _stderr.toBytes());
        _requireLive();
      }
      await Future.any<void>([_cleanUp(), _interrupted.future]);
      _requireLive();
      if (stream != null) {
        await stream._complete(await _exitCode!);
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
      final result = EnvironmentBufferedProcessResult(
        exitCode: await _exitCode!,
        stdoutBase64: encodeEnvironmentProcessBytes(
          _stdout.takeBytes(),
          maximumBytes: environmentBufferedProcessStdoutLimit,
        ),
        stderrBase64: encodeEnvironmentProcessBytes(
          _stderr.takeBytes(),
          maximumBytes: environmentBufferedProcessStderrLimit,
        ),
      );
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
        owner._active.remove(this);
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

  void _listenToPipe(
    Stream<List<int>> source, {
    required void Function(List<int> bytes) onData,
    required void Function() onDone,
  }) {
    _subscriptions.add(
      source.listen(
        (bytes) {
          if (_failure == null) onData(bytes);
        },
        // Only EOF notifies the consumer. On cancellation _abort wakes the
        // drain loop and interrupts the execution wait without needing onDone.
        onDone: onDone,
        onError: (Object _, StackTrace _) => _abort(
          _error('process_output_failed', 'The process output read failed.'),
        ),
        cancelOnError: true,
      ),
    );
  }

  Future<void> _collect(
    Stream<List<int>> source,
    BytesBuilder buffer,
    int limit,
    String pipe,
  ) {
    final done = Completer<void>();
    final discovery = output;
    if (discovery != null && pipe == 'stdout') {
      // asyncMap pauses the native pipe until the worker acknowledges each
      // chunk. Neither side queues arbitrary output while matching.
      _subscriptions.add(
        source
            .asyncMap(discovery.consume)
            .listen(
              (stop) {
                if (stop && !_leaderExited) {
                  discovery.stopping = true;
                  unawaited(
                    _observe(
                      _terminateProcessGroup(),
                      'process_cleanup_failed',
                    ),
                  );
                }
              },
              onDone: done.complete,
              onError: done.completeError,
              cancelOnError: true,
            ),
      );
      return () async {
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
      }();
    }
    _listenToPipe(
      source,
      onData: (bytes) {
        // BytesBuilder copies only the visible bytes, not their backing store.
        if (bytes.length > limit - buffer.length) {
          _abort(
            _error(
              'process_output_overflow',
              'The buffered process output exceeded its byte limit.',
              details: {'stream': pipe, 'maximumBytes': limit},
            ),
          );
          return;
        }
        buffer.add(bytes);
      },
      onDone: done.complete,
    );
    return done.future;
  }

  void _abort(EnvironmentFailure failure) {
    if (_failure != null || _result.isCompleted) return;
    _failure = failure;
    _deadline?.cancel();
    _stdout.clear();
    _stderr.clear();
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
    final child = _reprobe;
    if (child != null) {
      // The caller's wait is bounded separately. Keep joining a late probe
      // until its own native cleanup settles, not just until close times out.
      child._execution._abort(_failure!);
      return Future.wait([
        child._execution._finished.future.then((cleaned) {
          if (!cleaned) {
            throw _error('process_cleanup_failed', 'Probe cleanup failed.');
          }
        }),
        if (output != null) output!.close(),
      ]);
    }
    final process = _process;
    // Never memoize absence: Process.start may still return an owned resource.
    if (process == null) return output?.close() ?? Future<void>.value();
    return _cleanup ??= Future.wait<void>([
      _terminateProcessGroup(),
      if (output != null) output!.close(),
      for (final subscription in _subscriptions) subscription.cancel(),
      () async {
        try {
          await process.stdin.close();
        } on Object {
          // Input failure already prevents success; still join sink settlement.
        }
        await _stdinDone;
      }(),
    ]);
  }

  Future<void> _terminateProcessGroup({GitSystemProgramInvocation? stop}) {
    final process = _process!;
    return _termination ??= () async {
      final leaderWasRunning = !_leaderExited;
      final groupFound = _killProcessGroup(process.pid, ProcessSignal.sigterm);
      final termSent =
          groupFound ||
          (!_leaderExited && _killProcess(process.pid, ProcessSignal.sigterm));
      stop?._termSent = termSent;
      if (leaderWasRunning || groupFound) {
        await Future<void>.delayed(_processTerminationGrace);
        final killedGroup = _killProcessGroup(
          process.pid,
          ProcessSignal.sigkill,
        );
        if (!_leaderExited) {
          final killedLeader = _killProcess(process.pid, ProcessSignal.sigkill);
          stop?._killSent = killedGroup || killedLeader;
        }
      }
      await _exitCode;
    }();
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
