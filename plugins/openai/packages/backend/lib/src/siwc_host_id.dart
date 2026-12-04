import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'siwc_http.dart';

final _urn = RegExp(
  r'^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
bool validSiwcHostId(String value) =>
    value.length == 45 && _urn.hasMatch(value);

/// Development CLI only. Follow ADELE's local-state layout without importing
/// host infrastructure or requiring the application to be running.
Directory siwcDevelopmentDirectory() {
  final env = Platform.environment;
  String absolute(String? path) {
    if (path == null || path.isEmpty || !Directory(path).isAbsolute) {
      throw SiwcFailure.hostIdentity;
    }
    return path;
  }

  String linuxState() {
    final xdg = env['XDG_STATE_HOME'];
    final base = xdg != null && Directory(xdg).isAbsolute
        ? xdg
        : '${absolute(env['HOME'])}/.local/state';
    return '$base/adele/state';
  }

  final state = switch (Platform.operatingSystem) {
    'linux' => linuxState(),
    'macos' =>
      '${absolute(env['HOME'])}/Library/Application Support/ADELE/state',
    'windows' => '${absolute(env['LOCALAPPDATA'])}/ADELE/state',
    _ => throw SiwcFailure.hostIdentity,
  };
  return Directory('$state/development/openai-siwc');
}

String _newId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  return 'urn:uuid:${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String loadSiwcHostId(Directory directory) {
  try {
    if (!directory.isAbsolute) throw SiwcFailure.hostIdentity;
    // Even an unusual XDG/HOME setting must not create a per-checkout host.
    var ancestor = directory;
    while (!ancestor.existsSync() && ancestor.path != ancestor.parent.path) {
      ancestor = ancestor.parent;
    }
    ancestor = Directory(ancestor.resolveSymbolicLinksSync());
    while (true) {
      if (FileSystemEntity.typeSync(
            '${ancestor.path}/.git',
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        throw SiwcFailure.hostIdentity;
      }
      if (ancestor.path == ancestor.parent.path) break;
      ancestor = ancestor.parent;
    }
    directory.createSync(recursive: true);
    final lock = File(
      '${directory.path}/host-id.lock',
    ).openSync(mode: FileMode.append);
    try {
      // This CLI operation is synchronous within one invocation. A stable OS
      // lock also serializes separate processes and is released on process exit.
      lock.lockSync(FileLock.blockingExclusive);
      final file = File('${directory.path}/host-id');
      switch (FileSystemEntity.typeSync(file.path, followLinks: false)) {
        case FileSystemEntityType.file:
          final input = file.openSync();
          try {
            final value = ascii.decode(input.readSync(46));
            if (!validSiwcHostId(value)) throw SiwcFailure.hostIdentity;
            return value;
          } finally {
            input.closeSync();
          }
        case FileSystemEntityType.notFound:
          final value = _newId();
          // Exclusive create also refuses to replace an unreadable existing
          // file. An interrupted first write fails closed on the next invocation.
          file.createSync(exclusive: true);
          file.writeAsStringSync(value, flush: true);
          return value;
        default:
          throw SiwcFailure.hostIdentity;
      }
    } finally {
      lock.closeSync();
    }
  } catch (_) {
    throw SiwcFailure.hostIdentity;
  }
}
