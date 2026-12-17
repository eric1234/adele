part of 'foreground_process.dart';

/// Consume the native walk in traversal order. Never feed a positive glob to
/// the walker: it could override a project exclusion.
final class _PathRecords
    extends _SearchRecords<EnvironmentFileDiscoveryResult> {
  _PathRecords(this.request, EnvironmentSearchScope? scope)
    : _prefix = scope == null || scope.path.isEmpty ? '' : '${scope.path}/',
      super(scope);

  final EnvironmentFileDiscoveryRequest request;
  // Workspace records already include the scope; external records start at
  // the requested directory. Only origin-relative paths go into the result.
  final String _prefix;
  late final _addedPrefix = scope?.origin == EnvironmentFileOrigin.workspace
      ? ''
      : _prefix;
  late final _nativeLimit =
      environmentDiscoveryPathByteLimit - utf8.encode(_addedPrefix).length;
  late final Glob _glob;
  final _paths = <String>{};
  final _record = Uint8List(environmentDiscoveryPathByteLimit + 1);
  int _length = 0;
  @override
  String get expectedProfileId => request.expectedProfileId;

  @override
  bool get includeIgnored => request.includeIgnored;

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
        if (_length >= _nativeLimit) {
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
      final native = utf8
          .decode(Uint8List.sublistView(_record, 0, _length + 1))
          .substring(1);
      _length = 0;
      final path = '$_addedPrefix$native';
      _validateSearchPath(path);
      if (!path.startsWith(_prefix) || _paths.contains(path)) {
        throw const FormatException('Invalid search record.');
      }
      sawHit = true;
      if (!_glob.matches(path.substring(_prefix.length))) continue;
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
