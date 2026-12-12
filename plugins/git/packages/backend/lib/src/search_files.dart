part of 'foreground_process.dart';

/// Consume the native walk in traversal order. Never feed a positive glob to
/// the walker: it could override a project exclusion.
final class _PathRecords {
  _PathRecords(this.request);

  final EnvironmentFileDiscoveryRequest request;
  late final Glob _glob;
  final _paths = <String>{};
  final _record = Uint8List(environmentDiscoveryPathByteLimit + 1);
  int _length = 0;
  bool _capped = false;
  bool _sawFile = false;

  void prepare() {
    Glob matcher(String current) => Glob(
      request.pattern,
      context: p.Context(style: p.Style.posix, current: current),
      caseSensitive: true,
    );
    try {
      _glob = matcher('/')..matches('');
      matcher('.').matches('');
    } on Object {
      throw const EnvironmentFailure(
        code: 'search_invalid_pattern',
        message: 'Invalid pathname glob.',
        details: {},
      );
    }
  }

  /// Returns true exactly once, to initiate an intentional bounded stop.
  bool consume(List<int> bytes) {
    if (_capped) return false;
    for (final byte in bytes) {
      if (byte != 0) {
        if (_length == environmentDiscoveryPathByteLimit) {
          throw const EnvironmentFailure(
            code: 'search_path_overflow',
            message: 'A discovered path exceeded the byte limit.',
            details: {'maximumBytes': environmentDiscoveryPathByteLimit},
          );
        }
        _record[++_length] = byte;
        continue;
      }
      // A leading BOM is filename data. Prefix a sentinel so the UTF-8 decoder
      // never silently removes it or substitutes for malformed input.
      final path = utf8
          .decode(Uint8List.sublistView(_record, 0, _length + 1))
          .substring(1);
      _length = 0;
      validateEnvironmentDiscoveryPath(path);
      if (path.split('/').any((part) => part.toLowerCase() == '.git') ||
          _paths.contains(path)) {
        throw const FormatException('Invalid search record.');
      }
      _sawFile = true;
      if (!_glob.matches(path)) continue;
      if (_paths.length == environmentFileDiscoveryLimit) {
        _capped = true;
        return true;
      }
      _paths.add(path);
    }
    return false;
  }

  EnvironmentFileDiscoveryResult finish() {
    if (_length != 0) throw const FormatException('Unterminated record.');
    return EnvironmentFileDiscoveryResult(
      paths: _paths.toList()..sort(),
      coverage: _capped
          ? EnvironmentFileDiscoveryCoverage.matchLimit
          : EnvironmentFileDiscoveryCoverage.complete,
    );
  }
}

/// package:glob uses a backtracking RegExp. Keep it off the supervisor's
/// isolate so even one expensive match cannot block cancellation or timeout.
final class _FileDiscovery {
  _FileDiscovery(this.request);
  final EnvironmentFileDiscoveryRequest request;
  String get mode => request.includeIgnored ? 'all' : 'files';
  late final _port = ReceivePort();
  late final _replies = StreamIterator<Object?>(_port);
  late final SendPort _input;
  Future<Isolate>? _worker;
  Future<void>? _closing;
  late final EnvironmentFileDiscoveryResult result;
  late final bool _sawFile;

  static void _walk((SendPort, EnvironmentFileDiscoveryRequest) args) {
    final (reply, request) = args;
    final records = _PathRecords(request);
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
          Isolate.exit(reply, (records.finish(), records._sawFile));
        }
        reply.send(records.consume(bytes as List<int>));
      } on EnvironmentFailure catch (error) {
        Isolate.exit(reply, error);
      } on Object {
        Isolate.exit(
          reply,
          const EnvironmentFailure(
            code: 'search_invalid_output',
            message: 'Invalid file discovery output.',
            details: {},
          ),
        );
      }
    });
  }

  Future<T> _receive<T>() async {
    if (await _replies.moveNext()) {
      final value = _replies.current;
      if (value is EnvironmentFailure) throw value;
      if (value is T) return value;
    }
    throw const EnvironmentFailure(
      code: 'search_matcher_failed',
      message: 'File matching failed.',
      details: {},
    );
  }

  Future<void> prepare() async {
    _worker = Isolate.spawn(
      _walk,
      (_port.sendPort, request),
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

  Future<void> seal() async {
    _input.send(null);
    final (paths, sawFile) =
        await _receive<(EnvironmentFileDiscoveryResult, bool)>();
    result = paths;
    _sawFile = sawFile;
  }

  Future<void> close() => _closing ??= () async {
    if (_worker == null) return;
    (await _worker)?.kill(priority: Isolate.immediate);
    _port.close();
    await _replies.cancel();
  }();

  Future<void> finish(
    int exitCode,
    bool diagnostic,
    WorktreeEnvironment environment,
    void Function() requireLive,
  ) async {
    if (exitCode == 121) {
      throw const EnvironmentFailure(
        code: 'search_unsafe_ignore',
        message: 'Ignore sources could not be safely inspected.',
        details: {},
      );
    }
    final stopped =
        result.truncated &&
        (exitCode == -ProcessSignal.sigterm.signalNumber ||
            exitCode == -ProcessSignal.sigkill.signalNumber);
    final empty = exitCode == 1 && !_sawFile;
    if (diagnostic || (exitCode != 0 && !stopped && !empty)) {
      throw EnvironmentFailure(
        code: 'search_traversal_failed',
        message: 'File discovery did not complete cleanly.',
        details: {'exitCode': exitCode, 'diagnostic': diagnostic},
      );
    }
    for (final path in result.paths) {
      requireLive();
      await environment.validateDiscoveredFile(path);
    }
  }
}
