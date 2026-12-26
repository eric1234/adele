part of 'foreground_process.dart';

void _validateSearchPath(String path) {
  validateEnvironmentDiscoveryPath(path);
  if (path.split('/').any((part) => part.toLowerCase() == '.git')) {
    throw const FormatException('Unexpected Git metadata.');
  }
}

sealed class _SearchRecords<T extends Object> {
  _SearchRecords(this.scope);

  final EnvironmentSearchScope? scope;
  FileStat? _observed;
  bool get _isFile => _observed!.type == FileSystemEntityType.file;
  late final String _addedPrefix;

  String get expectedProfileId;
  bool get includeIgnored;
  String? extraPath;
  bool get capped => extraPath != null;
  bool sawHit = false;
  void prepare() {}
  bool consume(List<int> bytes);
  T finish();

  Future<List<String>> arguments(
    WorktreeEnvironment environment,
    void Function() requireLive,
  ) async {
    final directory = await validateScope(environment, requireLive);
    final target = scope;
    // Split the origin-relative scope at the traversal root. Only the part
    // below it needs exclusions; only the part above it is missing from rg.
    final String restriction;
    if (target == null || target.origin == EnvironmentFileOrigin.workspace) {
      _addedPrefix = '';
      restriction = target?.path ?? '';
    } else if (_isFile) {
      final start = target.path.lastIndexOf('/') + 1;
      _addedPrefix = target.path.substring(0, start);
      restriction = target.path.substring(start);
    } else {
      _addedPrefix = target.path.isEmpty ? '' : '${target.path}/';
      restriction = '';
    }
    return [
      ..._searchFlags,
      if (includeIgnored) '--no-ignore',
      if (this is _PathRecords) ..._fileFlags else ..._contentFlags,
      if (this case _ContentRecords(:final context) when context > 0) ...[
        '--context',
        '$context',
      ],
      if (restriction.isNotEmpty)
        ...await _exclusions(Directory(directory), restriction, requireLive),
      if (this case final _ContentRecords content) ...[
        '-e',
        content.pattern,
        '--',
        '.',
      ],
    ];
  }

  /// Only external searches change the native cwd. Never send the resolved
  /// directory to the matcher or use it to construct returned filenames.
  Future<String> validateScope(
    WorktreeEnvironment environment,
    void Function() requireLive,
  ) async {
    final target = scope;
    if (target == null) return environment.root.path;
    final (:path, :stat) = await environment.inspectSearchScope(
      target,
      requireLive,
    );
    final observed = _observed;
    if (observed != null &&
        (stat.type != observed.type || stat.changed != observed.changed)) {
      throw const EnvironmentFailure(
        code: 'search_scope_changed',
        message: 'The search scope changed during search.',
        details: {},
      );
    }
    if (this is _PathRecords && stat.type != FileSystemEntityType.directory) {
      throw const EnvironmentFailure(
        code: 'search_invalid_scope',
        message: 'File discovery requires a directory.',
        details: {},
      );
    }
    _observed = stat;
    if (target.origin == EnvironmentFileOrigin.workspace) {
      return environment.root.path;
    }
    return _isFile ? p.dirname(path) : path;
  }
}

/// Keep both backtracking glob matching and potentially expensive JSON decoding
/// off the supervisor isolate. Admit only one native read at a time.
final class _SearchOutput<T extends Object> {
  _SearchOutput(this.records);
  final _SearchRecords<T> records;
  late final _port = ReceivePort();
  late final _replies = StreamIterator<Object?>(_port);
  late final SendPort _input;
  Future<Isolate>? _worker;
  Future<void>? _closing;
  late final T result;
  late final String? extraPath;
  bool stopping = false;

  Iterable<String> get paths => switch (result) {
    EnvironmentFileDiscoveryResult(:final paths) => paths,
    EnvironmentContentSearchResult(:final matches) =>
      matches.map((m) => m.path).toSet(),
    _ => throw StateError('Unexpected search result.'),
  };

  static void _walk((SendPort, _SearchRecords<Object>) args) {
    final (reply, records) = args;
    try {
      records.prepare();
    } on EnvironmentFailure catch (error) {
      Isolate.exit(reply, error);
    }
    final input = ReceivePort();
    reply.send(input.sendPort);
    input.listen((bytes) {
      try {
        if (bytes == null) {
          Isolate.exit(reply, (
            records.finish(),
            records.sawHit,
            records.extraPath,
          ));
        }
        reply.send(records.consume(bytes as List<int>));
      } on EnvironmentFailure catch (error) {
        Isolate.exit(reply, error);
      } on Object {
        Isolate.exit(
          reply,
          const EnvironmentFailure(
            code: 'search_invalid_output',
            message: 'Invalid search output.',
            details: {},
          ),
        );
      }
    });
  }

  Future<R> _receive<R>() async {
    if (await _replies.moveNext()) {
      final value = _replies.current;
      if (value is EnvironmentFailure) throw value;
      if (value is R) return value;
    }
    throw const EnvironmentFailure(
      code: 'search_matcher_failed',
      message: 'Search output processing failed.',
      details: {},
    );
  }

  Future<void> prepare() async {
    _worker = Isolate.spawn(
      _walk,
      (_port.sendPort, records),
      onError: _port.sendPort,
      onExit: _port.sendPort,
    );
    await _worker;
    _input = await _receive<SendPort>();
  }

  Future<bool> consume(List<int> bytes) {
    _input.send(bytes);
    return _receive<bool>();
  }

  Future<void> seal(int exitCode, List<int> stderr) async {
    if (exitCode == 2 &&
        records is _ContentRecords &&
        _ContentRecords.invalidPattern(stderr)) {
      throw const EnvironmentFailure(
        code: 'search_invalid_pattern',
        message: 'Invalid regular expression.',
        details: {},
      );
    }
    final stopped =
        stopping &&
        (exitCode == -ProcessSignal.sigterm.signalNumber ||
            exitCode == -ProcessSignal.sigkill.signalNumber);
    if (stderr.isNotEmpty || (exitCode != 0 && exitCode != 1 && !stopped)) {
      throw _traversalFailure(exitCode, stderr.isNotEmpty);
    }
    _input.send(null);
    final (value, sawHit, extra) = await _receive<(T, bool, String?)>();
    if ((exitCode == 1 && sawHit) ||
        (exitCode == 0 && !sawHit && records is _ContentRecords)) {
      throw _traversalFailure(exitCode, false);
    }
    result = value;
    extraPath = extra;
  }

  EnvironmentFailure _traversalFailure(int exitCode, bool diagnostic) =>
      EnvironmentFailure(
        code: 'search_traversal_failed',
        message: 'Search did not complete cleanly.',
        details: {'exitCode': exitCode, 'diagnostic': diagnostic},
      );

  Future<void> close() => _closing ??= () async {
    if (_worker == null) return;
    (await _worker)?.kill(priority: Isolate.immediate);
    _port.close();
    await _replies.cancel();
  }();
}
