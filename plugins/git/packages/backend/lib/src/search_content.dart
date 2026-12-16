part of 'foreground_process.dart';

/// Sorted, single-threaded rg JSON: (begin match+ end)* summary. The bound
/// applies to one encoded event (including repeated submatches), not the file
/// or the total stream. Never skip an oversized line and claim completeness.
final class _ContentRecords
    extends _SearchRecords<EnvironmentContentSearchResult> {
  _ContentRecords(this.request);

  static const _recordLimit = 2 * 1024 * 1024;
  final EnvironmentContentSearchRequest request;
  FileStat? _scope;
  final _matches = <EnvironmentContentMatch>[];
  late final _record = Uint8List(_recordLimit);
  int _length = 0;
  String? _path;
  int _first = 0;
  int _lastLine = 0;
  int _nextOffset = 0;
  bool _summary = false;

  @override
  String get expectedProfileId => request.expectedProfileId;

  Future<List<String>> arguments(
    WorktreeEnvironment environment,
    void Function() requireLive,
  ) async {
    await validateScope(environment, requireLive);
    return [
      ..._searchFlags,
      if (request.includeIgnored) '--no-ignore',
      ..._contentFlags,
      if (request.relativePath.isNotEmpty)
        ...await _exclusions(environment.root, requireLive),
      '-e',
      request.pattern,
      '--',
      '.',
    ];
  }

  // Explicit paths and positive globs can override ignores. Walk from the root
  // and exclude only immediate siblings along the literal scope instead.
  Future<List<String>> _exclusions(
    Directory root,
    void Function() requireLive,
  ) async {
    final special = RegExp(r'[\\*?\[\]{},]');
    final filters = <String>[];
    var bytes = 0;
    var parent = root;
    for (final component in request.relativePath.split('/')) {
      requireLive();
      await for (final entry in parent.list(followLinks: false)) {
        requireLive();
        final name = p.basename(entry.path);
        if (name == component) continue;
        // Directory.list replaces malformed UTF-8. A literal U+FFFD in an
        // existing name is valid, but don't make a glob from a lossy path.
        if (name.contains('\ufffd') &&
            await FileSystemEntity.type(entry.path, followLinks: false) ==
                FileSystemEntityType.notFound) {
          throw const EnvironmentFailure(
            code: 'search_traversal_failed',
            message: 'A scope exclusion cannot be represented literally.',
            details: {},
          );
        }
        final path = p.relative(entry.path, from: root.path);
        final literal = path.replaceAllMapped(special, (m) => '\\${m[0]}');
        // A single brace alternative protects trailing whitespace from trimming.
        final filter = '--glob=!/{$literal}';
        bytes += utf8.encode(filter).length + 1;
        if (filters.length >= 2048 || bytes > 64 * 1024) {
          throw const EnvironmentFailure(
            code: 'search_scope_overflow',
            message:
                'The required scope exclusions exceeded the argument budget.',
            details: {},
          );
        }
        filters.add(filter);
      }
      parent = Directory(p.join(parent.path, component));
    }
    return filters;
  }

  Future<void> validateScope(
    WorktreeEnvironment environment,
    void Function() requireLive,
  ) async {
    if (request.relativePath.isEmpty) return;
    final current = await environment.inspectSearchScope(
      request.relativePath,
      requireLive,
    );
    final observed = _scope;
    if (observed != null &&
        (current.type != observed.type ||
            current.changed != observed.changed)) {
      throw const EnvironmentFailure(
        code: 'search_scope_changed',
        message: 'The search scope changed during search.',
        details: {},
      );
    }
    _scope = current;
  }

  static bool invalidPattern(List<int> stderr) {
    final diagnostic = utf8.decode(stderr, allowMalformed: true);
    return diagnostic.startsWith('rg: regex parse error:') ||
        diagnostic.startsWith(
          r'rg: the literal "\n" is not allowed in a regex',
        ) ||
        diagnostic.startsWith('rg: compiled regex exceeds size limit');
  }

  @override
  bool consume(List<int> bytes) {
    if (capped) return false;
    for (final byte in bytes) {
      if (byte == 10) {
        final line = utf8.decode(Uint8List.sublistView(_record, 0, _length));
        _length = 0;
        _event(jsonDecode(line) as Map<String, Object?>);
        if (capped) return true;
      } else {
        if (_length == _recordLimit) {
          throw const EnvironmentFailure(
            code: 'search_record_overflow',
            message: 'A content search record exceeded the byte limit.',
            details: {'maximumBytes': _recordLimit},
          );
        }
        _record[_length++] = byte;
      }
    }
    return false;
  }

  void _event(Map<String, Object?> event) {
    if (_summary) throw const FormatException('Record after summary.');
    final data = event['data'] as Map<String, Object?>;
    final type = event['type'];
    if (type == 'summary') {
      if (_path != null) throw const FormatException('Unclosed file.');
      _checkCount(data, _matches.length);
      _summary = true;
      return;
    }

    // Prefix a sentinel so a filename BOM survives strict decoding. Only the
    // explicit root argument's ./ prefix is an engine convention.
    final raw = utf8.decode([0, ..._bytes(data['path'])]).substring(1);
    final path = raw.startsWith('./') ? raw.substring(2) : raw;
    _validateSearchPath(path);
    final scope = request.relativePath;
    if (scope.isNotEmpty &&
        (_scope!.type == FileSystemEntityType.file
            ? path != scope
            : !path.startsWith('$scope/'))) {
      throw const FormatException('Unexpected path outside the search scope.');
    }
    if (type == 'begin') {
      if (_path != null || _matches.any((m) => m.path == path)) {
        throw const FormatException('Unexpected file start.');
      }
      _path = path;
      _first = _matches.length;
      _lastLine = _nextOffset = 0;
      return;
    }
    if (path != _path) throw const FormatException('Unexpected file.');
    switch (type) {
      case 'match':
        _match(path, data);
      case 'end':
        if (_lastLine == 0) throw const FormatException('Missing match.');
        _checkCount(data, _matches.length - _first);
        _path = null;
      default:
        throw const FormatException('Unexpected search event.');
    }
  }

  void _checkCount(Map<String, Object?> data, int count) {
    final stats = data['stats'] as Map<String, Object?>;
    if ((stats['matched_lines'] as int) != count) {
      throw const FormatException('Inconsistent matching line count.');
    }
  }

  void _match(String path, Map<String, Object?> data) {
    final number = data['line_number'] as int;
    final offset = data['absolute_offset'] as int;
    final bytes = _bytes(data['lines']);
    final newline = bytes.indexOf(10);
    if (number <= _lastLine ||
        offset < _nextOffset ||
        bytes.isEmpty ||
        (newline >= 0 && newline != bytes.length - 1)) {
      throw const FormatException('Invalid matching line.');
    }
    _lastLine = number;
    _nextOffset = offset + bytes.length;
    int? first;
    var previousEnd = 0;
    for (final item in data['submatches'] as List<Object?>) {
      final sub = item as Map<String, Object?>;
      final start = sub['start'] as int;
      final end = sub['end'] as int;
      final match = _bytes(sub['match']);
      if (start < previousEnd ||
          end > bytes.length ||
          end - start != match.length) {
        throw const FormatException('Invalid submatch range.');
      }
      for (var i = 0; i < match.length; ++i) {
        if (match[i] != bytes[start + i]) {
          throw const FormatException('Invalid submatch.');
        }
      }
      previousEnd = end;
      first ??= start;
    }
    if (first == null) throw const FormatException('Missing submatch.');
    sawHit = true;
    if (_matches.length == request.limit) {
      extraPath = path;
      return;
    }
    _matches.add(
      EnvironmentContentMatch(
        path: path,
        lineNumber: number,
        snippet: _snippet(bytes, first),
      ),
    );
  }

  static Uint8List _bytes(Object? field) {
    final value = field as Map<String, Object?>;
    if (value.length == 1) {
      if (value['text'] case final String text) {
        // jsonDecode accepts unpaired escaped surrogates; utf8.encode would
        // silently repair them, including in file identities.
        if (!text.runes.any((r) => r >= 0xd800 && r <= 0xdfff)) {
          return utf8.encode(text);
        }
      } else if (value['bytes'] case final String encoded) {
        final bytes = base64.decode(encoded);
        if (base64.encode(bytes) == encoded) return bytes;
      }
    }
    throw const FormatException('Invalid text or byte field.');
  }

  static String _snippet(Uint8List bytes, int byteOffset) {
    // Decode the prefix to translate rg's byte offset, not a Dart string index.
    // Only display text can replace malformed UTF-8 and control characters.
    const decoder = Utf8Decoder(allowMalformed: true);
    var end = bytes.length;
    if (bytes.last == 10) end--;
    if (end > 0 && bytes[end - 1] == 13) end--;
    final text = decoder.convert(bytes, 0, end);
    const limit = environmentSearchSnippetLimit;
    var start = 0;
    var stop = text.length;
    if (stop > limit) {
      final index = decoder.convert(bytes, 0, byteOffset).length;
      start = (index - limit ~/ 2).clamp(0, stop - limit);
      stop = start + limit;
      bool low(int i) => (text.codeUnitAt(i) & 0xfc00) == 0xdc00;
      if (low(start)) start++;
      if (stop < text.length && low(stop)) stop--;
    }
    return text
        .substring(start, stop)
        .replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f]'), '\ufffd');
  }

  @override
  EnvironmentContentSearchResult finish() {
    if (!capped && (!_summary || _length != 0)) {
      throw const FormatException('Incomplete content search output.');
    }
    _matches.sort(
      (a, b) => a.path == b.path
          ? a.lineNumber.compareTo(b.lineNumber)
          : a.path.compareTo(b.path),
    );
    return EnvironmentContentSearchResult(
      matches: _matches,
      limit: request.limit,
      coverage: capped
          ? EnvironmentContentSearchCoverage.matchLimit
          : EnvironmentContentSearchCoverage.complete,
    );
  }
}
