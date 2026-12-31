part of 'worktree_environment.dart';

/// One per provider generation. Native locations and stat evidence stay here.
final class GitPathInspector {
  late final _generation = _newGeneration();

  static String _newGeneration() {
    final random = math.Random.secure();
    return base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
  }

  /// Direct location and comparable directory evidence, not a snapshot.
  Future<
    ({String path, int mode, int size, DateTime modified, DateTime changed})
  >
  inspectDirectory(
    WorktreeEnvironment environment,
    EnvironmentDirectDirectory request,
    void Function() requireLive,
  ) async {
    if (Platform.isWindows) {
      throw const EnvironmentFailure(
        code: environmentDirectoryNamesUnavailableCode,
        message: 'Git directory names require a POSIX filesystem.',
        details: {},
      );
    }
    final (:path, :stat) = await _directDirectory(
      environment,
      request,
      requireLive,
    );
    return (
      path: path,
      mode: stat.mode,
      size: stat.size,
      modified: stat.modified,
      changed: stat.changed,
    );
  }

  /// Compare the directory itself, not timestamps or size: a payload may
  /// legitimately add and remove children. Only used on Linux x64.
  static Future<({String path, int device, int inode})> inspectWorkingDirectory(
    WorktreeEnvironment environment,
    EnvironmentDirectDirectory request,
    void Function() requireLive,
  ) async {
    if (!DynamicLibrary.process().providesSymbol('statx')) {
      throw const EnvironmentFailure(
        code: environmentSystemProgramWorkingDirectoryUnavailableCode,
        message: 'Direct working directories require statx.',
        details: {},
      );
    }
    final directory = await _directDirectory(environment, request, requireLive);
    const typeAndInode = 0x01 | 0x100;
    final data = _directStatx(directory.path, typeAndInode);
    final type = data.getUint16(0x1c, Endian.host) & 0xf000;
    if (type == 0xa000) throw _pathAliasUnsupported();
    if (type != 0x4000) {
      throw _failure('not_directory', 'Expected a direct directory.');
    }
    return (
      path: directory.path,
      device: data.getUint64(0x88, Endian.host), // stx_dev_major and minor
      inode: data.getUint64(0x20, Endian.host),
    );
  }

  static Future<({String path, FileStat stat})> _directDirectory(
    WorktreeEnvironment environment,
    EnvironmentDirectDirectory request,
    void Function() requireLive,
  ) async {
    final excluded = request.excludedComponent;
    if (excluded != null &&
        environment._containsComponent(
          request.origin,
          request.path,
          excluded,
        )) {
      throw _failure(
        environmentPathComponentExcludedCode,
        'The path contains an excluded component.',
      );
    }
    final (:path, :stat) = await environment._inspectDirectPath(
      request.origin,
      request.path,
      kind: 'directory',
      requireLive: requireLive,
      verifyObservation: true,
    );
    requireLive();
    if (stat.type != FileSystemEntityType.directory) {
      throw _failure('not_directory', 'Expected a direct directory.');
    }
    return (path: path, stat: stat);
  }

  Future<EnvironmentPathInspectionResult> inspect(
    WorktreeEnvironment environment,
    String environmentId,
    EnvironmentPathInspectionRequest request,
    int Function() requireLive,
  ) async {
    if (!Platform.isLinux ||
        Abi.current() != Abi.linuxX64 ||
        !DynamicLibrary.process().providesSymbol('statx')) {
      throw const EnvironmentFailure(
        code: environmentPathInspectionUnavailableCode,
        message: 'Git path inspection requires Linux x64 with statx.',
        details: {},
      );
    }
    final origin = request.origin;
    final entries = <EnvironmentPathInspectionEntry>[];
    for (final (index, relativePath) in request.paths.indexed) {
      final revision = requireLive();
      final excluded = request.excludedComponent;
      if (excluded != null &&
          environment._containsComponent(origin, relativePath, excluded)) {
        throw EnvironmentFailure(
          code: environmentPathComponentExcludedCode,
          message: 'The path contains an excluded component.',
          details: {'index': index},
        );
      }

      final ({String path, FileStat stat}) observed;
      final List<int> evidence;
      try {
        observed = await environment._inspectDirectPath(
          origin,
          relativePath,
          kind: 'path',
          requireLive: requireLive,
          verifyObservation: true,
        );
        requireLive();
        final stat = observed.stat;
        evidence = stat.type == FileSystemEntityType.notFound
            ? _deviceEvidence(observed.path)
            : [
                stat.mode,
                stat.size,
                stat.modified.microsecondsSinceEpoch,
                stat.changed.microsecondsSinceEpoch,
              ];
      } on EnvironmentFailure catch (error) {
        // HOME availability, binding and deadline failures affect the batch.
        if (error.code != 'not_found' &&
            error.code != 'path_alias_unsupported' &&
            error.code != 'outside_root' &&
            error.code != 'unreadable') {
          rethrow;
        }
        throw EnvironmentFailure(
          code: error.code,
          message: error.message,
          details: {'index': index},
        );
      } on FileSystemException {
        throw EnvironmentFailure(
          code: _inspectionUnreadable.code,
          message: _inspectionUnreadable.message,
          details: {'index': index},
        );
      }
      requireLive();
      final (:path, :stat) = observed;
      final kind = stat.type == FileSystemEntityType.directory
          ? EnvironmentDirectoryEntryKind.directory
          : _isRegularFile(stat)
          ? EnvironmentDirectoryEntryKind.file
          : EnvironmentDirectoryEntryKind.other;
      const domain = 'git-path-observation-v1';
      final identity = sha256.convert(
        utf8.encode(
          jsonEncode([
            domain,
            _generation,
            environmentId,
            revision,
            environment.root.path,
            origin.name,
            relativePath,
            path,
            kind.name,
            evidence,
          ]),
        ),
      );
      entries.add(
        EnvironmentPathInspectionEntry(
          path: relativePath,
          kind: kind,
          observationId: '$domain:$identity',
        ),
      );
    }
    return EnvironmentPathInspectionResult(origin: origin, entries: entries);
  }
}

const _inspectionUnreadable = EnvironmentFailure(
  code: 'unreadable',
  message: 'The requested path could not be inspected.',
  details: {},
);

// Dart reports notFound for devices as well as EACCES, ENAMETOOLONG, etc.
// Require a direct canonical path and distinguish Linux ENOENT and ENOTDIR.
Future<void> _requireCanonicalSpecialPath(String path) async {
  try {
    if (await File(path).resolveSymbolicLinks() != path) {
      throw _pathAliasUnsupported();
    }
  } on FileSystemException catch (error) {
    if (const {2, 20}.contains(error.osError?.errorCode)) {
      throw _failure('not_found', 'The requested path does not exist.');
    }
    throw _inspectionUnreadable;
  }
}

// Dart 3.10 FileStat has no device kind. Only positive no-follow evidence
// for S_IFCHR or S_IFBLK can classify an otherwise unknown entity as other.
List<int> _deviceEvidence(String path) {
  const typeModeCtime = 0x01 | 0x02 | 0x80;
  final data = _directStatx(path, typeModeCtime);
  final mode = data.getUint16(0x1c, Endian.host);
  if (!const {0x2000, 0x6000}.contains(mode & 0xf000)) {
    throw _inspectionUnreadable;
  }
  return [
    mode,
    data.getInt64(0x60, Endian.host),
    data.getUint32(0x68, Endian.host),
  ];
}

ByteData _directStatx(String path, int fields) {
  const atSymlinkNoFollow = 0x100;
  // Linux UAPI <linux/stat.h>: struct statx is 256 bytes, independent of libc.
  const statSize = 256;
  final bytes = utf8.encode(path);
  final buffer = _malloc(statSize + bytes.length + 1);
  if (buffer == nullptr) throw _inspectionUnreadable;
  try {
    final name = buffer + statSize;
    name.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    // Absolute canonical paths only. No directory descriptor or cwd lookup.
    if (_statx(-1, name, atSymlinkNoFollow, fields, buffer) != 0) {
      throw _inspectionUnreadable;
    }
    final data = ByteData.sublistView(
      Uint8List.fromList(buffer.asTypedList(statSize)),
    );
    if (data.getUint32(0, Endian.host) & fields != fields) {
      throw _inspectionUnreadable;
    }
    return data;
  } finally {
    _free(buffer);
  }
}

@Native<Pointer<Uint8> Function(Size)>(symbol: 'malloc')
external Pointer<Uint8> _malloc(int length);

@Native<Void Function(Pointer<Uint8>)>(symbol: 'free')
external void _free(Pointer<Uint8> buffer);

@Native<Int32 Function(Int32, Pointer<Uint8>, Int32, Uint32, Pointer<Uint8>)>(
  symbol: 'statx',
)
external int _statx(
  int dir,
  Pointer<Uint8> path,
  int flags,
  int mask,
  Pointer<Uint8> result,
);
