part of 'foreground_process.dart';

/// One bounded execution of a provider-selected installation.
/// Only the owning library can reuse the selection for a subsequent launch.
final class GitSystemProgramProbe {
  GitSystemProgramProbe({
    required GitBufferedProcessSupervisor supervisor,
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required EnvironmentSystemProgramRequest request,
  }) : _owner = supervisor,
       _environmentId = environmentId,
       _environment = environment,
       _requireBinding = requireBinding,
       _request = request;

  final GitBufferedProcessSupervisor _owner;
  final EnvironmentId _environmentId;
  final WorktreeEnvironment _environment;
  final int Function() _requireBinding;
  final EnvironmentSystemProgramRequest _request;
  late final _BufferedProcessExecution _execution;
  late final String _executable;
  late final FileStat _stat;
  String? _launcher;

  static void _requireObservationPlatform() {
    if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
      throw const EnvironmentFailure(
        code: environmentSystemProgramObservationUnavailableCode,
        message: 'System program observation requires Linux x64.',
        details: {},
      );
    }
  }

  static void _requireExecutionPlatform() {
    if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
      throw const EnvironmentFailure(
        code: environmentSystemProgramExecutionUnavailableCode,
        message: 'System program execution requires Linux x64.',
        details: {},
      );
    }
  }

  Future<EnvironmentSystemProgramObservation> observe() async {
    _requireObservationPlatform();
    final result = await _run();
    return EnvironmentSystemProgramObservation(
      observationId: _identity('git-system-program-v1', [
        _request.program,
        _request.arguments,
        result.exitCode,
        result.stdoutBase64,
        result.stderrBase64,
      ]),
      result: result,
    );
  }

  Future<EnvironmentBufferedProcessResult> _run() {
    _execution = _BufferedProcessExecution.system(this);
    return _owner._buffer(_execution);
  }

  // Keep the installation and binding private. The domain determines the
  // evidence between the executable path and stat fields (including for v5 search).
  String _identity(String domain, List<Object> evidence) {
    final identity = sha256.convert(
      utf8.encode(
        jsonEncode([
          domain,
          _owner._generation,
          _requireBinding(),
          _environmentId.value,
          _environment.root.path,
          _executable,
          ...evidence,
          _stat.mode,
          _stat.size,
          _stat.modified.microsecondsSinceEpoch,
          _stat.changed.microsecondsSinceEpoch,
        ]),
      ),
    );
    return '$domain:$identity';
  }

  bool _projectPath(String path) {
    for (final root in [
      _environment.root,
      ?_environment.gitCheckout?.root,
      ?_environment.projectRepositoryRoot,
    ]) {
      if (root.path == '/' ||
          path == root.path ||
          path.startsWith('${root.path}/')) {
        return true;
      }
    }
    return false;
  }

  Future<String> _resolve() async {
    // Even an absolute PATH entry can be Project-controlled. Use only direct
    // installations in provider-owned locations, never PATH or a Task alias.
    for (final directory in _owner._systemDirectories) {
      if (!directory.startsWith('/')) continue;
      final path = '$directory/${_request.program}';
      if (_projectPath(path)) continue;
      try {
        if (await File(path).resolveSymbolicLinks() != path ||
            !await _isExecutableFile(path)) {
          continue;
        }
        await _requireNativeExecutableFormat(path);
        _stat = await FileStat.stat(path);
        return _executable = path;
      } on FormatException {
        // Not a native Linux x64 executable with a usable loader.
        continue;
      } on FileSystemException catch (error) {
        // Linux ENOENT, ENOTDIR, ELOOP. Other inspection failures aren't absence.
        if (const {2, 20, 40}.contains(error.osError?.errorCode)) continue;
        throw const EnvironmentFailure(
          code: 'system_program_inspection_failed',
          message: 'The system installation could not be inspected.',
          details: {},
        );
      }
    }
    throw const EnvironmentFailure(
      code: environmentSystemProgramUnavailableCode,
      message: 'No supported system installation was found.',
      details: {},
    );
  }

  Future<void> _validate(String launcher) async {
    _launcher = launcher;
    if (_projectPath(launcher) ||
        await File(launcher).resolveSymbolicLinks() != launcher) {
      throw const EnvironmentFailure(
        code: 'system_program_launcher_unavailable',
        message: 'A direct system launcher is required.',
        details: {},
      );
    }
    final stat = await FileStat.stat(_executable);
    if (stat.type != FileSystemEntityType.file ||
        stat.mode != _stat.mode ||
        stat.size != _stat.size ||
        stat.modified != _stat.modified ||
        stat.changed != _stat.changed ||
        await File(_executable).resolveSymbolicLinks() != _executable) {
      throw const EnvironmentFailure(
        code: 'system_program_changed',
        message: 'The system installation changed.',
        details: {},
      );
    }
  }
}
