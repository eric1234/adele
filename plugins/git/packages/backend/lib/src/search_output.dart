part of 'foreground_process.dart';

void _validateSearchPath(String path) {
  validateEnvironmentDiscoveryPath(path);
  if (path.split('/').any((part) => part.toLowerCase() == '.git')) {
    throw const FormatException('Unexpected Git metadata.');
  }
}

sealed class _SearchRecords<T extends Object> {
  String get expectedProfileId;
  List<String> get arguments;
  bool capped = false;
  bool sawHit = false;
  void prepare() {}
  bool consume(List<int> bytes);
  T finish();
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
          Isolate.exit(reply, (records.finish(), records.sawHit));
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
    if (exitCode == 122) {
      throw const EnvironmentFailure(
        code: 'search_invalid_scope',
        message: 'The scope could not be safely inspected or read.',
        details: {},
      );
    }
    if (exitCode == 123) {
      throw const EnvironmentFailure(
        code: 'search_scope_overflow',
        message: 'The required scope exclusions exceeded the argument budget.',
        details: {},
      );
    }
    if (exitCode == 121) {
      throw const EnvironmentFailure(
        code: 'search_unsafe_ignore',
        message: 'Ignore sources could not be safely inspected.',
        details: {},
      );
    }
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
    final (value, sawHit) = await _receive<(T, bool)>();
    if ((exitCode == 1 && sawHit) ||
        (exitCode == 0 && !sawHit && records is _ContentRecords)) {
      throw _traversalFailure(exitCode, false);
    }
    result = value;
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
