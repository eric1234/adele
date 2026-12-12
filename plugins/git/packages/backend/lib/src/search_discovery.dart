part of 'foreground_process.dart';

const _searchUnavailable = EnvironmentFailure(
  code: environmentSearchUnavailableCode,
  message: 'This Environment has no supported search installation.',
  details: {},
);

/// One observation. Neither a path nor a negative result survives discovery.
final class _SearchProbe {
  _SearchProbe(this.directories, this.environment, this.requireBinding);

  static const pipeLimit = 8192;
  static final request = EnvironmentBufferedProcessRequest(
    program: 'rg',
    arguments: const ['--no-config', '--version'],
    relativeWorkingDirectory: '',
    timeoutSeconds: 2,
    stdinBase64: '',
  );
  static final _banner = RegExp(
    r'^ripgrep ([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?)(?: \(rev [0-9a-f]+\))?\r?$',
  );

  final List<String> directories;
  final WorktreeEnvironment environment;
  final void Function() requireBinding;
  late final String _executable;
  late final FileStat _stat;

  bool _projectPath(String path) {
    for (final root in [
      environment.root,
      ?environment.gitCheckout?.root,
      ?environment.projectRepositoryRoot,
    ]) {
      if (root.path == '/' ||
          path == root.path ||
          path.startsWith('${root.path}/')) {
        return true;
      }
    }
    return false;
  }

  Future<String> resolve() async {
    // Even an absolute PATH entry can be Project-controlled. Use only direct
    // installations in provider-owned locations, never PATH or a Task alias.
    for (final directory in directories) {
      if (!directory.startsWith('/')) continue;
      final path = '$directory/rg';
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
          code: 'search_inspection_failed',
          message: 'The search installation could not be inspected.',
          details: {},
        );
      }
    }
    throw _searchUnavailable;
  }

  Future<void> validate(String launcher) async {
    if (_projectPath(launcher) ||
        await File(launcher).resolveSymbolicLinks() != launcher) {
      throw const EnvironmentFailure(
        code: 'process_launcher_unavailable',
        message: 'Search discovery requires a direct system launcher.',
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
        code: 'search_installation_changed',
        message: 'The search installation changed during discovery.',
        details: {},
      );
    }
  }

  EnvironmentSearchProfile profile(
    EnvironmentBufferedProcessResult result,
    EnvironmentId environmentId,
    String generation,
  ) {
    if (result.exitCode != 0) {
      // rg uses 2 for argument errors. Do not mistake a signal, crash or
      // setsid handoff failure (including 126/127) for incompatibility.
      final diagnostic = utf8.decode(
        base64.decode(result.stderrBase64),
        allowMalformed: true,
      );
      if (result.exitCode == 2 &&
          diagnostic.startsWith('rg: unrecognized flag --no-config\n')) {
        throw _searchUnavailable;
      }
      throw EnvironmentFailure(
        code: 'search_probe_failed',
        message: 'The search version probe failed.',
        details: {'exitCode': result.exitCode},
      );
    }
    final output = utf8.decode(
      base64.decode(result.stdoutBase64),
      allowMalformed: true,
    );
    final version = _banner.firstMatch(output.split('\n').first)?.group(1);
    if (version == null || version.length > 64) throw _searchUnavailable;
    final identity = sha256.convert(
      utf8.encode(
        jsonEncode([
          'git-search-v1',
          generation,
          environmentId.value,
          environment.root.path,
          _executable,
          version,
          _stat.mode,
          _stat.size,
          _stat.modified.microsecondsSinceEpoch,
          _stat.changed.microsecondsSinceEpoch,
        ]),
      ),
    );
    return EnvironmentSearchProfile(
      profileId: 'git-search-v1:$identity',
      engine: 'ripgrep',
      version: version,
    );
  }
}
