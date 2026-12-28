part of 'foreground_process.dart';

/// One bounded observation of a provider-chosen program, never a user command.
/// Only the owning library can reuse the selection for a subsequent launch.
final class GitSystemProgramProbe {
  GitSystemProgramProbe({
    required GitBufferedProcessSupervisor supervisor,
    required EnvironmentId environmentId,
    required WorktreeEnvironment environment,
    required int Function() requireBinding,
    required String program,
    required List<String> arguments,
  }) : _owner = supervisor,
       _environmentId = environmentId,
       _environment = environment,
       _requireBinding = requireBinding,
       _request = EnvironmentBufferedProcessRequest(
         program: program,
         arguments: arguments,
         relativeWorkingDirectory: '',
         timeoutSeconds: 2,
         stdinBase64: '',
       ) {
    // The buffered request freezes argv and checks process text and length.
    // A system program must additionally be a single basename.
    if (program == '.' ||
        program == '..' ||
        program.contains(RegExp(r'[/\\]|^[A-Za-z]:'))) {
      throw const FormatException('A system program basename is required.');
    }
  }

  static const _pipeLimit = 8192;
  final GitBufferedProcessSupervisor _owner;
  final EnvironmentId _environmentId;
  final WorktreeEnvironment _environment;
  final int Function() _requireBinding;
  final EnvironmentBufferedProcessRequest _request;
  late final _BufferedProcessExecution _execution;
  late final String _executable;
  late final FileStat _stat;

  Future<EnvironmentBufferedProcessResult> observe() {
    _execution = _BufferedProcessExecution.system(this);
    return _owner._admit(_execution);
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
      code: 'system_program_unavailable',
      message: 'No supported system installation was found.',
      details: {},
    );
  }

  Future<void> _validate(String launcher) async {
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
        message: 'The system installation changed during observation.',
        details: {},
      );
    }
  }
}
