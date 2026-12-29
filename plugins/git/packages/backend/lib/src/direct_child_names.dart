import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:path/path.dart' as p;

typedef VisitChildNames =
    Future<void> Function(String parent, void Function(String name) visit);

/// Bind to a checked direct path. Each relative parent must be a prefix of
/// that path below [root], or empty for [root] itself.
VisitChildNames directChildNames(
  String root,
  void Function() requireLive,
) => (parent, visit) async {
  requireLive();
  final directory = Directory(p.join(root, parent));
  final replacementNames = <String>{};
  await for (final entry in directory.list(followLinks: false)) {
    requireLive();
    final name = p.basename(entry.path);
    // Directory.list replaces malformed UTF-8. A literal U+FFFD must
    // exist under that spelling and be unambiguous in this directory.
    if (name.contains('\ufffd')) {
      final type = await FileSystemEntity.type(entry.path, followLinks: false);
      requireLive();
      if (type == FileSystemEntityType.notFound ||
          !replacementNames.add(name)) {
        throw const EnvironmentFailure(
          code: 'unrepresentable_directory_name',
          message: 'A directory entry name cannot be represented literally.',
          details: {},
        );
      }
    }
    visit(name);
  }
};
