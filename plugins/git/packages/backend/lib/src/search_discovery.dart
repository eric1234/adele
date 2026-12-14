part of 'foreground_process.dart';

const _searchUnavailable = EnvironmentFailure(
  code: environmentSearchUnavailableCode,
  message: 'This Environment has no supported search installation.',
  details: {},
);

/// One observation. Neither a path nor a negative result survives discovery.
final class _SearchProbe {
  _SearchProbe(this.owner, this.environment, this.requireBinding);

  static const pipeLimit = 8192;
  static final request = EnvironmentBufferedProcessRequest(
    program: 'rg',
    arguments: const [],
    relativeWorkingDirectory: '',
    timeoutSeconds: 2,
    stdinBase64: '',
  );
  static final _banner = RegExp(
    r'^ripgrep ([0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.+-]+)?)(?: \(rev [0-9a-f]+\))?\r?$',
  );

  final GitBufferedProcessSupervisor owner;
  final WorktreeEnvironment environment;
  final int Function() requireBinding;
  late final String _executable;
  late final FileStat _stat;
  late final FileStat _helperStat;
  String get helper => owner.searchHelper!;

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
    if (!Platform.isLinux ||
        Abi.current() != Abi.linuxX64 ||
        owner.searchHelper == null ||
        !helper.startsWith('/') ||
        _projectPath(helper)) {
      throw _searchUnavailable;
    }
    try {
      if (!await _isExecutableFile(helper) ||
          await File(helper).resolveSymbolicLinks() != helper) {
        throw _searchUnavailable;
      }
      await _requireNativeExecutableFormat(helper);
      _helperStat = await FileStat.stat(helper);
      final digest = owner.searchHelperSha256;
      if (digest != null &&
          (await sha256.bind(File(helper).openRead()).single).toString() !=
              digest) {
        throw _searchUnavailable;
      }
    } on FormatException {
      throw _searchUnavailable;
    } on FileSystemException {
      throw _searchUnavailable;
    }
    // Even an absolute PATH entry can be Project-controlled. Use only direct
    // installations in provider-owned locations, never PATH or a Task alias.
    for (final directory in owner._searchDirectories) {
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
    for (final (path, observed) in [
      (_executable, _stat),
      (helper, _helperStat),
    ]) {
      final stat = await FileStat.stat(path);
      if (stat.type != FileSystemEntityType.file ||
          stat.mode != observed.mode ||
          stat.size != observed.size ||
          stat.modified != observed.modified ||
          stat.changed != observed.changed ||
          await File(path).resolveSymbolicLinks() != path) {
        throw const EnvironmentFailure(
          code: 'search_installation_changed',
          message: 'The search installation changed during discovery.',
          details: {},
        );
      }
    }
  }

  EnvironmentSearchProfile profile(
    EnvironmentBufferedProcessResult result,
    EnvironmentId environmentId,
  ) {
    if (result.exitCode != 0) {
      // rg uses 2 for argument errors. Do not mistake a signal, crash or
      // setsid handoff failure (including 126/127) for incompatibility.
      final diagnostic = utf8.decode(
        base64.decode(result.stderrBase64),
        allowMalformed: true,
      );
      // A helper without the scoped search probe rejects the mode (64).
      if (result.exitCode == 64 ||
          result.exitCode == 120 ||
          (result.exitCode == 2 &&
              diagnostic.startsWith('rg: unrecognized flag '))) {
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
    if (version == null ||
        version.length > 64 ||
        result.stderrBase64.isNotEmpty) {
      throw _searchUnavailable;
    }
    final identity = sha256.convert(
      utf8.encode(
        jsonEncode([
          'git-search-v4',
          owner._searchGeneration,
          requireBinding(),
          environmentId.value,
          environment.root.path,
          helper,
          _helperStat.mode,
          _helperStat.size,
          _helperStat.modified.microsecondsSinceEpoch,
          _helperStat.changed.microsecondsSinceEpoch,
          _executable,
          result.stdoutBase64,
          _stat.mode,
          _stat.size,
          _stat.modified.microsecondsSinceEpoch,
          _stat.changed.microsecondsSinceEpoch,
        ]),
      ),
    );
    return EnvironmentSearchProfile(
      profileId: 'git-search-v4:$identity',
      engine: 'ripgrep',
      version: version,
    );
  }
}
