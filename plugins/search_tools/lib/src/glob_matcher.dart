import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

enum WorkspaceGlobFailure implements Exception {
  invalidInput,
  invalidPattern,
  unavailable,
  observationChanged,
  invalidOutput,
  execution,
  timedOut,
}

/// Not a file discovery result. Both the retained names and the witness for
/// truncation still need direct regular-file inspection and scope revalidation.
final class WorkspaceGlobCandidates {
  WorkspaceGlobCandidates._(Set<String> retained, this._extraPath)
    : paths = List.unmodifiable(retained.toList()..sort());

  final List<String> paths;
  final String? _extraPath;

  bool get truncated => _extraPath != null;
  EnvironmentFileDiscoveryCoverage get coverage => truncated
      ? EnvironmentFileDiscoveryCoverage.matchLimit
      : EnvironmentFileDiscoveryCoverage.complete;
}

/// The worker sees only a pattern, a bound and one stdout chunk at a time.
void matchPaths((SendPort, String, int) request) {
  final (reply, pattern, limit) = request;
  final GlobRecords records;
  try {
    records = GlobRecords(pattern, limit);
  } on Object {
    Isolate.exit(reply, WorkspaceGlobFailure.invalidPattern);
  }
  final input = ReceivePort();
  reply.send(input.sendPort);
  input.listen((chunk) {
    try {
      if (chunk == null) Isolate.exit(reply, records.finish());
      reply.send(records.consume(chunk as List<int>));
    } on Object {
      // Decoder and matcher exceptions may contain the original bytes.
      Isolate.exit(reply, WorkspaceGlobFailure.invalidOutput);
    }
  });
}

final class GlobRecords {
  GlobRecords(String pattern, this._limit) {
    Glob prepare(String current) => Glob(
      pattern,
      context: p.Context(style: p.Style.posix, current: current),
      caseSensitive: true,
    )..matches('');

    _matcher = prepare('/');
    prepare('.');
  }

  late final Glob _matcher;
  final int _limit;
  final _retained = <String>{};
  final _record = Uint8List(environmentDiscoveryPathByteLimit + 1);
  int _length = 0;
  String? _extra;

  int get retainedCount => _retained.length;
  int get pendingBytes => _length;

  bool consume(List<int> bytes) {
    if (_extra != null) return false;
    for (final byte in bytes) {
      if (byte != 0) {
        if (_length == environmentDiscoveryPathByteLimit) {
          throw WorkspaceGlobFailure.invalidOutput;
        }
        _record[++_length] = byte;
        continue;
      }
      // Decode with a sentinel so a leading UTF-8 BOM remains filename data.
      final path = utf8
          .decode(Uint8List.sublistView(_record, 0, _length + 1))
          .substring(1);
      _length = 0;
      validateEnvironmentDiscoveryPath(path);
      if (path.split('/').any((part) => part.toLowerCase() == '.git') ||
          _retained.contains(path)) {
        throw WorkspaceGlobFailure.invalidOutput;
      }
      if (!_matcher.matches(path)) continue;
      if (_retained.length == _limit) {
        _extra = path;
        return true;
      }
      _retained.add(path);
    }
    return false;
  }

  WorkspaceGlobCandidates finish() {
    if (_length != 0) throw WorkspaceGlobFailure.invalidOutput;
    return WorkspaceGlobCandidates._(_retained, _extra);
  }
}
