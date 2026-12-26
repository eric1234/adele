part of 'foreground_process.dart';

/// Sorted, single-threaded rg JSON: (begin (context* match)+ context* end)*
/// summary. Bound each encoded event (including repeated submatches), not the
/// file or the total stream. Never skip an oversized line and claim completeness.
final class _ContentRecords
    extends _SearchRecords<EnvironmentContentSearchResult> {
  _ContentRecords(EnvironmentContentSearchRequest request)
    : expectedProfileId = request.expectedProfileId,
      pattern = request.pattern,
      includeIgnored = request.includeIgnored,
      limit = request.limit,
      context = request.context,
      super(
        request.relativePath.isEmpty
            ? null
            : EnvironmentSearchScope(
                origin: EnvironmentFileOrigin.workspace,
                path: request.relativePath,
              ),
      );

  _ContentRecords.external(EnvironmentExternalContentSearchRequest request)
    : expectedProfileId = request.expectedProfileId,
      pattern = request.pattern,
      includeIgnored = request.includeIgnored,
      limit = request.limit,
      context = request.context,
      super(request.scope);

  static const _recordLimit = 2 * 1024 * 1024;
  @override
  final String expectedProfileId;
  @override
  final bool includeIgnored;
  final String pattern;
  final int limit;
  final int context;
  final _matches = <EnvironmentContentMatch>[];
  final _neighbors = <(String, int), String>{};
  bool _contextIncomplete = false;
  late final _record = Uint8List(_recordLimit);
  int _length = 0;
  String? _path;
  int _first = 0;
  int _lastLine = 0;
  int? _nextOffset;
  int _lastHit = 0;
  int _leading = 0;
  bool _summary = false;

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
    final native = raw.startsWith('./') ? raw.substring(2) : raw;
    _validateSearchPath(native);
    final path = '$_addedPrefix$native';
    final target = scope;
    if (target != null &&
        target.path.isNotEmpty &&
        (_isFile ? path != target.path : !path.startsWith('${target.path}/'))) {
      throw const FormatException('Unexpected path outside the search scope.');
    }
    if (_addedPrefix.isNotEmpty) validateEnvironmentDiscoveryPath(path);
    if (type == 'begin') {
      if (_path != null || _matches.any((m) => m.path == path)) {
        throw const FormatException('Unexpected file start.');
      }
      _path = path;
      _first = _matches.length;
      _lastLine = _lastHit = _leading = 0;
      _nextOffset = 0;
      return;
    }
    if (path != _path) throw const FormatException('Unexpected file.');
    switch (type) {
      case 'match':
      case 'context':
        _line(_path!, data, hit: type == 'match');
      case 'end':
        if (_lastHit == 0 || _leading != 0) {
          throw const FormatException('Missing match.');
        }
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

  void _line(String path, Map<String, Object?> data, {required bool hit}) {
    final number = data['line_number'] as int;
    final offset = data['absolute_offset'] as int;
    final bytes = _bytes(data['lines']);
    final newline = bytes.indexOf(10);
    final minimumOffset = _nextOffset;
    final end = offset + bytes.length;
    if (number <= _lastLine ||
        minimumOffset == null ||
        offset < minimumOffset ||
        end < offset ||
        bytes.isEmpty ||
        (newline >= 0 && newline != bytes.length - 1)) {
      throw const FormatException('Invalid search line.');
    }
    // A gap is possible only after a full trailing window. Start a new
    // contiguous group, which must itself have a match after its leading rows.
    if (_lastLine != 0 && number != _lastLine + 1) {
      if (_lastHit == 0 || _lastLine - _lastHit != context) {
        throw const FormatException('Unexpected gap in search output.');
      }
      _lastHit = 0;
    }
    _lastLine = number;
    // An unterminated final line cannot be followed by another source row.
    _nextOffset = newline < 0 ? null : end;
    final submatches = data['submatches'] as List<Object?>;
    final trailing = _lastHit != 0 && number - _lastHit <= context;
    if (!hit) {
      if (context == 0 || submatches.isNotEmpty) {
        throw const FormatException('Unexpected context.');
      }
      // Only rows beyond the last hit's window need a future hit. Bound
      // even malformed streams to C provisional rows plus 2C per retained hit.
      if (!trailing) _leading++;
      if (_leading > context) {
        throw const FormatException('Unrelated context.');
      }
      _neighbors[(path, number)] = _snippet(bytes, 0);
      return;
    }
    if (_lastHit == 0 && _leading != min(number - 1, context)) {
      throw const FormatException('Missing leading context.');
    }
    final first = _validateSubmatches(bytes, submatches);
    sawHit = true;
    if (_matches.length == limit) {
      extraPath = path;
      _contextIncomplete = trailing;
      return;
    }
    _lastHit = number;
    _leading = 0;
    _matches.add(
      EnvironmentContentMatch(
        path: path,
        lineNumber: number,
        snippet: _snippet(bytes, first),
      ),
    );
  }

  static int _validateSubmatches(Uint8List bytes, List<Object?> submatches) {
    int? first;
    var previousEnd = 0;
    for (final item in submatches) {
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
    return first;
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

  int _compareLocation(
    EnvironmentContentContextLine a,
    EnvironmentContentContextLine b,
  ) {
    final path = _matches[a.matchIndex].path.compareTo(
      _matches[b.matchIndex].path,
    );
    return path == 0 ? a.lineNumber.compareTo(b.lineNumber) : path;
  }

  // Claim each location once, nearest hit first, using final match indexes.
  // Leading rows exclusive to the private extra hit are never claimed.
  Iterable<EnvironmentContentContextLine> _prioritizedNeighbors() sync* {
    for (var distance = 1; distance <= context; distance++) {
      final rows = <EnvironmentContentContextLine>[];
      for (final (index, match) in _matches.indexed) {
        for (final number in [
          match.lineNumber - distance,
          match.lineNumber + distance,
        ]) {
          final snippet = _neighbors.remove((match.path, number));
          if (snippet != null) {
            rows.add(
              EnvironmentContentContextLine(
                matchIndex: index,
                lineNumber: number,
                snippet: snippet,
              ),
            );
          }
        }
      }
      yield* rows..sort(_compareLocation);
    }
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
    var remaining = environmentSearchSnippetBudget;
    for (final match in _matches) {
      remaining -= match.snippet.length;
    }
    final lines = <EnvironmentContentContextLine>[];
    for (final row in _prioritizedNeighbors()) {
      if (row.snippet.length > remaining) {
        _contextIncomplete = true;
        break;
      }
      lines.add(row);
      remaining -= row.snippet.length;
    }
    return EnvironmentContentSearchResult(
      matches: _matches,
      limit: limit,
      context: context,
      contextLines: lines..sort(_compareLocation),
      contextIncomplete: _contextIncomplete,
      coverage: capped
          ? EnvironmentContentSearchCoverage.matchLimit
          : EnvironmentContentSearchCoverage.complete,
    );
  }
}
