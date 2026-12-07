import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:adele_plugin_backend_support/backend_local_state.dart';

import 'siwc_http.dart';

final _urn = RegExp(
  r'^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
bool validSiwcHostId(String value) =>
    value.length == 45 && _urn.hasMatch(value);

/// An installation identity, not an account, record or backend-generation ID.
Future<String> resolveSiwcHostId(
  BackendLocalStateService localState, {
  void Function()? checkLive,
}) async => (await _resolve(localState, true, checkLive))!;

/// Status may validate an existing host identity, but never establishes one.
Future<String?> readSiwcHostId(
  BackendLocalStateService localState, {
  void Function()? checkLive,
}) => _resolve(localState, false, checkLive);

Future<String?> _resolve(
  BackendLocalStateService localState,
  bool create,
  void Function()? checkLive,
) async {
  const deadline = Duration(seconds: 10);
  late final String root;
  try {
    root = await localState.getLocalStateRoot().timeout(deadline);
    final directory = Directory(root);
    if (!directory.isAbsolute || _isFileSystemRoot(directory)) {
      throw SiwcFailure.hostIdentity;
    }
  } catch (_) {
    throw SiwcFailure.hostIdentity;
  }
  checkLive?.call();
  late final String? id;
  try {
    // Neither filesystem operations nor waits for another publisher may block
    // this backend isolate's reverse-call/retirement message handling.
    id = await _loadOffIsolate(
      '$root/plugins/openai/siwc',
      create,
    ).timeout(deadline);
  } catch (_) {
    throw SiwcFailure.hostIdentity;
  }
  checkLive?.call();
  return id;
}

Future<String?> _loadOffIsolate(String path, bool create) =>
    Isolate.run(() => _load(Directory(path), create));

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

String loadSiwcHostId(Directory directory) => _load(directory, true)!;

String? _load(Directory directory, bool create) {
  try {
    if (!_prepareDirectory(directory, create)) return null;
    final id = File('${directory.path}/host-id');
    final claim = File('${directory.path}/host-id.lock');
    final pending = File('${directory.path}/host-id.pending');
    final claimType = _type(claim);
    if (claimType != FileSystemEntityType.notFound &&
        (claimType != FileSystemEntityType.file || claim.lengthSync() != 0)) {
      throw SiwcFailure.hostIdentity;
    }
    final existing = _readId(id);
    if (existing != null) {
      if (_type(pending) != FileSystemEntityType.notFound) {
        throw SiwcFailure.hostIdentity;
      }
      return existing;
    }
    if (!create) {
      if (claimType != FileSystemEntityType.notFound ||
          _type(pending) != FileSystemEntityType.notFound) {
        throw SiwcFailure.hostIdentity;
      }
      return null;
    }

    // A permanent, empty, exclusive-create claim elects exactly one first
    // writer, including between isolates in the *same* process. Never unlink
    // or steal a claim, even after a crash. Readers see only the flushed ID.
    if (claimType == FileSystemEntityType.notFound) {
      try {
        claim.createSync(exclusive: true);
      } on PathExistsException {
        return _awaitPublication(id);
      }
      pending.createSync(exclusive: true);
      final value = _newId();
      pending.writeAsStringSync(value, flush: true);
      pending.renameSync(id.path);
      return value;
    }
    return _awaitPublication(id);
  } catch (_) {
    throw SiwcFailure.hostIdentity;
  }
}

FileSystemEntityType _type(FileSystemEntity entity) =>
    FileSystemEntity.typeSync(entity.path, followLinks: false);

bool _isFileSystemRoot(Directory dir) {
  if (dir.parent.path == dir.path) return true;
  final uri = dir.uri;
  final components = uri.pathSegments.where((s) => s.isNotEmpty);
  // The root of a Windows UNC path is its share, not the server name.
  return components.isEmpty ||
      (Platform.isWindows && uri.host.isNotEmpty && components.length == 1);
}

bool _prepareDirectory(Directory directory, bool create) {
  final path = directory.path;
  final parts = path.split(Platform.isWindows ? RegExp(r'[/\\]') : '/');
  if (!directory.isAbsolute ||
      path.contains('\x00') ||
      (Platform.isWindows && path.replaceAll(r'\', '/').startsWith('//?/')) ||
      parts.any((s) => s == '.' || s == '..' || s.toLowerCase() == '.git')) {
    throw SiwcFailure.hostIdentity;
  }
  // The host selects a private local-state root. Check each existing component
  // before creating any children; neither dangling links nor worktrees qualify.
  final ancestors = [directory];
  while (!_isFileSystemRoot(ancestors.last)) {
    ancestors.add(ancestors.last.parent);
  }
  for (final dir in ancestors.reversed) {
    switch (_type(dir)) {
      case FileSystemEntityType.directory:
        if (_type(File('${dir.path}/.git')) != FileSystemEntityType.notFound) {
          throw SiwcFailure.hostIdentity;
        }
      case FileSystemEntityType.notFound:
        if (!create) return false;
        dir.createSync();
      default:
        throw SiwcFailure.hostIdentity;
    }
  }
  return true;
}

String _awaitPublication(File file) {
  final timer = Stopwatch()..start();
  do {
    final id = _readId(file);
    if (id != null) return id;
    sleep(const Duration(milliseconds: 20));
  } while (timer.elapsed < const Duration(seconds: 2));
  throw SiwcFailure.hostIdentity;
}

String? _readId(File file) {
  switch (_type(file)) {
    case FileSystemEntityType.notFound:
      return null;
    case FileSystemEntityType.file:
      if (file.lengthSync() != 45) throw SiwcFailure.hostIdentity;
      final input = file.openSync();
      try {
        final value = ascii.decode(input.readSync(46));
        if (!validSiwcHostId(value)) throw SiwcFailure.hostIdentity;
        return value;
      } finally {
        input.closeSync();
      }
    default:
      throw SiwcFailure.hostIdentity;
  }
}
