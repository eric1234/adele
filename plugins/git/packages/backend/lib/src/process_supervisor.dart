part of 'foreground_process.dart';

/// Internal startup seam for testing ownership of late native starts.
typedef GitProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      required String workingDirectory,
      required Map<String, String> environment,
    });

Future<Process> _startNativeProcess(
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

final class GitProcessSupervisor {
  GitProcessSupervisor({
    GitProcessStarter? startProcess,
    Map<String, String>? shellEnvironment,
    this.maximumPendingOutputCharacters = _maximumPendingOutputCharacters,
    this.maximumEventCharacters = environmentProcessTextLimit,
    this.drainClock,
    List<String>? searchInstallationDirectories,
    this.searchDeadline = const Duration(seconds: 30),
    this.streamDeadline = const Duration(seconds: 30),
    this.maximumPendingBytes = _maximumPendingBytes,
    this.maximumChunkBytes = environmentSystemProgramChunkLimit,
  }) : _startProcess = startProcess ?? _startNativeProcess,
       _shellEnvironment = Map.unmodifiable(
         shellEnvironment ?? Platform.environment,
       ),
       _systemDirectories = List.unmodifiable(
         searchInstallationDirectories ?? const ['/usr/bin', '/usr/local/bin'],
       ) {
    if (maximumPendingOutputCharacters < 1 ||
        maximumPendingOutputCharacters > _maximumPendingOutputCharacters) {
      throw ArgumentError.value(maximumPendingOutputCharacters);
    }
    if (maximumEventCharacters < 2 ||
        maximumEventCharacters > environmentProcessTextLimit) {
      throw ArgumentError.value(maximumEventCharacters);
    }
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

  final GitProcessStarter _startProcess;
  final Map<String, String> _shellEnvironment;
  final int maximumPendingOutputCharacters;
  final int maximumEventCharacters;
  final GitForegroundProcessDrainClock? drainClock;
  final List<String> _systemDirectories;
  final Duration searchDeadline;
  final Duration streamDeadline;
  final int maximumPendingBytes;
  final int maximumChunkBytes;
  late final String _shellGeneration = _newProfileGeneration();
  late final String _systemGeneration = _newProfileGeneration();
  final _shellDiscoveries = <Future<void>>{};
  final _foreground = <_ForegroundProcessExecution>{};
  final _buffered = <_BufferedProcessExecution>{};
  bool _closing = false;
  Future<void>? _closeFuture;

  /// Includes pending starts and cleanup, even after their caller has failed.
  int get activeExecutionCount => _foreground.length + _buffered.length;

  /// Full decoded Strings retained across active executions, including prefixes.
  int get pendingOutputCharacters => _foreground.fold(
    0,
    (total, execution) => total + execution._pendingCharacters,
  );

  int get retainedOutputBytes => _buffered.fold(
    0,
    (total, execution) =>
        total +
        execution._buffered.retainedBytes +
        (execution.invocation?.retainedBytes ?? 0),
  );

  Stream<EnvironmentProcessEvent> runForeground({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required EnvironmentForegroundProcessRequest request,
  }) => _ForegroundProcessExecution(
    this,
    environmentId,
    environment,
    request: request,
  ).stream;

  Future<EnvironmentShellProfile> describeShell({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
  }) async {
    _requireOpen();
    final settled = Completer<void>();
    _shellDiscoveries.add(settled.future);
    try {
      final root = await environment.resolveProcessWorkingDirectory('');
      _requireOpen();
      final shell = await _resolveShell(
        environmentId,
        root,
        _shellEnvironment,
        _shellGeneration,
      );
      _requireOpen();
      return shell.profile;
    } finally {
      _shellDiscoveries.remove(settled.future);
      settled.complete();
    }
  }

  Stream<EnvironmentProcessEvent> runShell({
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required EnvironmentShellCommandRequest request,
  }) => _ForegroundProcessExecution(
    this,
    environmentId,
    environment,
    shellRequest: request,
  ).stream;

  Future<EnvironmentBufferedProcessResult> runBuffered({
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
    for (final execution in _buffered) {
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
          await _admitBuffered(execution);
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
        if (_buffered.contains(execution)) await execution.close();
      },
    );
    return controller.stream;
  }

  Future<EnvironmentBufferedProcessResult> _buffer(
    _BufferedProcessExecution execution,
  ) async => (await _admitBuffered(execution))!;

  Future<EnvironmentBufferedProcessResult?> _admitBuffered(
    _BufferedProcessExecution execution,
  ) async {
    _requireOpen();
    _buffered.add(execution);
    return execution.run();
  }

  void _requireOpen([EnvironmentId? environmentId]) {
    if (_closing) {
      throw EnvironmentFailure(
        code: 'process_provider_closed',
        message: 'The Environment provider is shutting down.',
        details: {
          if (environmentId != null) 'environmentId': environmentId.value,
        },
      );
    }
  }

  Future<_ProcessGroup> _launch({
    required String launcher,
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    required Map<String, String> environment,
  }) async {
    final process = await _startProcess(
      launcher,
      ['--', executable, ...arguments],
      workingDirectory: workingDirectory,
      environment: environment,
    );
    // Adopt even a late start before the caller checks cancellation again.
    return _ProcessGroup(process);
  }

  Future<void> close() {
    _closing = true;
    return _closeFuture ??= Future.wait<void>([
      ..._shellDiscoveries,
      for (final run in _foreground.toList()) run.cancel(closeStream: true),
      for (final run in _buffered.toList()) run.close(),
    ]);
  }
}

typedef _TerminationSignals = ({bool termSent, bool? killSent});

/// One setsid launch. Leader exit, explicit stop and abort all join termination.
final class _ProcessGroup {
  _ProcessGroup(this.process) {
    exitCode = process.exitCode.then((code) {
      leaderExited = true;
      return code;
    });
  }

  final Process process;
  late final Future<int> exitCode;
  bool leaderExited = false;
  Future<_TerminationSignals>? _termination;

  Future<_TerminationSignals> terminate() => _termination ??= _terminate();

  Future<_TerminationSignals> _terminate() async {
    final pid = process.pid;
    final leaderWasRunning = !leaderExited;
    final groupFound = _signal(-pid, ProcessSignal.sigterm);
    final termSent =
        groupFound || (leaderWasRunning && _signal(pid, ProcessSignal.sigterm));
    bool? killSent;
    if (leaderWasRunning || groupFound) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      // setsid may have created the group after the initial TERM attempt.
      final killedGroup = _signal(-pid, ProcessSignal.sigkill);
      if (!leaderExited) {
        final killedLeader = _signal(pid, ProcessSignal.sigkill);
        killSent = killedGroup || killedLeader;
      }
    }
    await exitCode;
    return (termSent: termSent, killSent: killSent);
  }

  static bool _signal(int pid, ProcessSignal signal) {
    try {
      return Process.killPid(pid, signal);
    } on Object {
      return false;
    }
  }
}
