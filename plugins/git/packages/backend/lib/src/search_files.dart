part of 'foreground_process.dart';

/// Consume the native walk in traversal order. Never feed a positive glob to
/// the walker: it could override a project exclusion.
final class _PathRecords
    extends _SearchRecords<EnvironmentFileDiscoveryResult> {
  _PathRecords(this.request);

  final EnvironmentFileDiscoveryRequest request;
  late final Glob _glob;
  final _paths = <String>{};
  final _record = Uint8List(environmentDiscoveryPathByteLimit + 1);
  int _length = 0;
  @override
  String get expectedProfileId => request.expectedProfileId;

  List<String> get arguments => [
    ..._searchFlags,
    if (request.includeIgnored) '--no-ignore',
    ..._fileFlags,
  ];

  @override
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
  @override
  bool consume(List<int> bytes) {
    if (capped) return false;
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
      _validateSearchPath(path);
      if (_paths.contains(path)) {
        throw const FormatException('Invalid search record.');
      }
      sawHit = true;
      if (!_glob.matches(path)) continue;
      if (_paths.length == request.limit) {
        extraPath = path;
        return true;
      }
      _paths.add(path);
    }
    return false;
  }

  @override
  EnvironmentFileDiscoveryResult finish() {
    if (_length != 0) throw const FormatException('Unterminated record.');
    return EnvironmentFileDiscoveryResult(
      paths: _paths.toList()..sort(),
      limit: request.limit,
      coverage: capped
          ? EnvironmentFileDiscoveryCoverage.matchLimit
          : EnvironmentFileDiscoveryCoverage.complete,
    );
  }
}
