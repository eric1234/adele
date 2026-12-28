import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

/// Consumer only. Use the public request's validation, not a provider search.
final class GlobWalk {
  GlobWalk(
    String pattern, {
    int limit = 1,
    bool includeIgnored = false,
    bool optimize = true,
  }) : _request = EnvironmentFileDiscoveryRequest(
         expectedProfileId: 'test',
         pattern: pattern,
         limit: limit,
         includeIgnored: includeIgnored,
       ) {
    Glob matcher(String current) => Glob(
      pattern,
      context: p.Context(style: p.Style.posix, current: current),
      caseSensitive: true,
    );
    try {
      _glob = matcher('/')..matches('');
      matcher('.').matches('');
    } on Object {
      throw const FormatException('Invalid pathname glob.');
    }
    // Require the entire two-component shape. Every possible hit has this
    // literal basename or ASCII suffix; a type tests only that necessary
    // condition, without a positive override of the workspace ignore rules.
    final name = optimize ? _simple.firstMatch(pattern)?.group(1) : null;
    arguments = [
      '--no-config',
      '--hidden',
      '--no-ignore-parent',
      '--no-ignore-global',
      '--no-ignore-exclude',
      '--no-require-git',
      '--sort',
      'path',
      '--iglob',
      '!.git',
      if (includeIgnored) '--no-ignore',
      '--files',
      '--null',
      if (name != null) ...[
        '--type-clear',
        'adele',
        '--type-add',
        'adele:$name',
        '--type',
        'adele',
      ],
    ];
  }

  static final _simple = RegExp(
    r'^\*/((?:[A-Za-z0-9_][A-Za-z0-9_-]*|\*)\.[A-Za-z0-9]+)$',
  );
  final EnvironmentFileDiscoveryRequest _request;
  late final Glob _glob;
  late final List<String> arguments;
  final _retained = <String>{};
  final _record = Uint8List(environmentDiscoveryPathByteLimit + 1);
  int _length = 0;
  int peak = 0;
  int candidates = 0;
  int exact = 0;

  void add(List<int> bytes, {void Function(String, bool)? observe}) {
    for (final byte in bytes) {
      if (byte != 0) {
        if (_length == environmentDiscoveryPathByteLimit) {
          throw const FormatException('Oversized path.');
        }
        _record[++_length] = byte;
        peak = max(peak, _length);
        continue;
      }
      // Byte zero is a sentinel: a leading UTF-8 BOM belongs to the name.
      final path = utf8
          .decode(Uint8List.sublistView(_record, 0, _length + 1))
          .substring(1);
      _length = 0;
      validateEnvironmentDiscoveryPath(path);
      if (path.split('/').any((part) => part.toLowerCase() == '.git') ||
          _retained.contains(path)) {
        throw const FormatException('Invalid path record.');
      }
      candidates++;
      // Drain and validate to natural EOF even if coverage is already known.
      if (exact > _request.limit) continue;
      final hit = _glob.matches(path);
      observe?.call(path, hit);
      if (!hit) continue;
      exact++;
      if (exact <= _request.limit) _retained.add(path);
    }
  }

  EnvironmentFileDiscoveryResult finish(int exitCode) {
    if (_length != 0) throw const FormatException('Unterminated record.');
    // rg's exit status concerns emitted candidates, not exact Dart matches.
    if (exitCode != 0 && !(exitCode == 1 && candidates == 0)) {
      throw const FormatException('Traversal failed.');
    }
    return EnvironmentFileDiscoveryResult(
      paths: _retained.toList()..sort(),
      limit: _request.limit,
      coverage: exact > _request.limit
          ? EnvironmentFileDiscoveryCoverage.matchLimit
          : EnvironmentFileDiscoveryCoverage.complete,
    );
  }
}
