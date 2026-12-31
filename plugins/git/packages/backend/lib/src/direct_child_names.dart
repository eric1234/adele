import 'dart:async';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:path/path.dart' as p;

typedef VisitChildNames =
    Future<void> Function(String parent, void Function(String name) visit);

/// Bind to a checked direct path. Each relative parent must be a prefix of
/// that path below [root], or empty for [root] itself.
VisitChildNames directChildNames(String root, void Function() requireLive) =>
    (parent, visit) async {
      requireLive();
      final source = DirectChildNames(p.join(root, parent), requireLive);
      try {
        while (true) {
          final name = await source.next();
          if (name == null) break;
          requireLive();
          visit(name);
        }
      } finally {
        await source.cancel();
      }
    };

/// Pull one name at a time from an already verified direct directory. Keep the
/// actual listing cancellable even while waiting for its next entry.
final class DirectChildNames {
  DirectChildNames(String directory, this.requireLive)
    : _entries = StreamIterator(Directory(directory).list(followLinks: false));

  final void Function() requireLive;
  final StreamIterator<FileSystemEntity> _entries;
  final _replacementNames = <String>{};

  Future<void> cancel() => _entries.cancel();

  Future<String?> next() async {
    requireLive();
    if (!await _entries.moveNext()) return null;
    requireLive();
    final entry = _entries.current;
    final name = p.basename(entry.path);
    // Directory.list replaces malformed UTF-8. A literal U+FFFD must
    // exist under that spelling and be unambiguous in this directory.
    if (name.contains('\ufffd')) {
      final type = await FileSystemEntity.type(entry.path, followLinks: false);
      requireLive();
      if (type == FileSystemEntityType.notFound ||
          !_replacementNames.add(name)) {
        throw const EnvironmentFailure(
          code: 'unrepresentable_directory_name',
          message: 'A directory entry name cannot be represented literally.',
          details: {},
        );
      }
    }
    return name;
  }
}
