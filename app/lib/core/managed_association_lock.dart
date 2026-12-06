part of 'global_settings_service.dart';

/// Exclusion only, never a settings revision or credential grant. The caller
/// must revalidate the current worker baseline and protected binding under it.
/// Cooperators share a stable local-state root and never replace lock inodes.
@pragma('vm:isolate-unsendable')
final class _ManagedAssociationLock {
  _ManagedAssociationLock._(this._key, this._file);

  static final _held = <(int, int, int, String)>{};
  static const _busy = RecordCredentialFailure(
    RecordCredentialFailureKind.busy,
    preservesApplyState: true,
  );
  static const _unavailable = RecordCredentialFailure(
    RecordCredentialFailureKind.unavailable,
  );

  final (int, int, int, String) _key;
  int? _file;

  static Future<_ManagedAssociationLock> acquire(
    GlobalSettingsService settings,
    RecordView record,
    RecordCredentialSlotId slot,
  ) async {
    if (!identical(record._owner, settings._identity)) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRecord,
      );
    }
    final RecordTypeDefinition type;
    try {
      type = settings.records.definition(record.type);
    } on RecordTypeNotFound {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRecord,
      );
    }
    if (type.collection != record.collection ||
        !type.credentialSlots.any(
          (entry) =>
              entry.id == slot && entry.kind == RecordCredentialKind.managed,
        )) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.invalidSlot,
      );
    }
    if (!Platform.isLinux ||
        ffi.Abi.current() != ffi.Abi.linuxX64 ||
        RootIsolateToken.instance == null) {
      throw _unavailable;
    }

    void requireOwner() {
      if (settings._closing != null) {
        throw const RecordCredentialFailure(RecordCredentialFailureKind.closed);
      }
      if (settings._worker._failure != null ||
          settings._worker._events?.sendPort !=
              IsolateNameServer.lookupPortByName(_SettingsWorker._ownerName)) {
        throw _unavailable;
      }
    }

    try {
      // Not the Settings queue: contention must be observable even while a
      // managed operation holds that queue at a native preflight.
      await settings._worker._ready.future;
      requireOwner();
      final identity = jsonEncode([
        type.owner.value,
        type.id.value,
        type.collection.value,
        record.id.value,
        slot.value,
      ]);
      final name = '${sha256.convert(utf8.encode(identity))}.lock';
      final root = settings._roots.localStateRoot;
      if (!root.startsWith('/')) throw _unavailable;
      await Directory(root).create(recursive: true);
      requireOwner();
      return using((arena) {
        final api = _LinuxAssociationFiles.instance;
        final directory = '$root/managed-association-locks'.toNativeUtf8(
          allocator: arena,
        );
        if (api.mkdir(directory, 0x1c0 /* 0700 */) != 0 &&
            api.errno().value != _LinuxAssociationFiles.eexist) {
          throw _unavailable;
        }
        // The supplied root may be an alias. Its app-owned child must be an
        // actual private directory, not a link to an unrelated lock domain.
        final dir = api.openAt(
          _LinuxAssociationFiles.atFdcwd,
          directory,
          _LinuxAssociationFiles.directoryFlags,
          0,
        );
        if (dir < 0) throw _unavailable;
        try {
          final stat = api.inspect(dir, arena);
          if (stat.uid != api.geteuid() || (stat.mode & 0x3f) != 0) {
            throw _unavailable;
          }
          final key = (stat.devMajor, stat.devMinor, stat.inode, name);
          // Reserve by physical directory before *any* open of the lock file,
          // including creation. Symlink and bind-mount root aliases converge.
          if (!_held.add(key)) throw _busy;
          try {
            final fd = api.openFile(dir, name, arena);
            if (api.flock(fd, _LinuxAssociationFiles.tryExclusive) == 0) {
              return _ManagedAssociationLock._(key, fd);
            }
            final error = api.errno().value;
            api.close(fd);
            throw error == _LinuxAssociationFiles.ewouldblock
                ? _busy
                : _unavailable;
          } on Object {
            _held.remove(key);
            rethrow;
          }
        } finally {
          api.close(dir);
        }
      });
    } on RecordCredentialFailure {
      rethrow;
    } on Object {
      // No path, platform diagnostic, reference, or payload escapes.
      throw _unavailable;
    }
  }

  Future<void> release() async {
    final file = _file;
    if (file == null) return;
    _file = null;
    // flock belongs to this open description. Close (also on process death)
    // releases it; never unlink the stable file or retry close on Linux.
    final result = _LinuxAssociationFiles.instance.close(file);
    _held.remove(_key);
    if (result != 0) throw _unavailable;
  }
}

// Linux x64 only. Pin and inspect an existing inode with O_PATH before opening
// it for locking. In particular, never open a FIFO/device, follow a leaf link,
// truncate unexpected content, or close a normal fd on a hard-linked foreign
// POSIX lock. No native library, child process, or separately owned worker.
final class _LinuxAssociationFiles {
  static final instance = _LinuxAssociationFiles();
  static final _libc = ffi.DynamicLibrary.process();
  static const atFdcwd = -100;
  static const eexist = 17;
  static const ewouldblock = 11;
  static const tryExclusive = 2 | 4; // LOCK_EX | LOCK_NB
  static const _cloexec = 0x80000;
  static const _nofollow = 0x20000;
  static const _path = 0x200000;
  static const directoryFlags =
      _cloexec | _nofollow | _path | 0x10000; // O_DIRECTORY
  static const _createExclusive = 0x40 | 0x80; // O_CREAT | O_EXCL

  final openAt = _libc
      .lookupFunction<
        ffi.Int Function(
          ffi.Int,
          ffi.Pointer<Utf8>,
          ffi.Int,
          ffi.VarArgs<(ffi.Uint32,)>,
        ),
        int Function(int, ffi.Pointer<Utf8>, int, int)
      >('openat');
  final mkdir = _libc
      .lookupFunction<
        ffi.Int Function(ffi.Pointer<Utf8>, ffi.Uint32),
        int Function(ffi.Pointer<Utf8>, int)
      >('mkdir');
  final close = _libc
      .lookupFunction<ffi.Int Function(ffi.Int), int Function(int)>('close');
  final flock = _libc
      .lookupFunction<
        ffi.Int Function(ffi.Int, ffi.Int),
        int Function(int, int)
      >('flock');
  final errno = _libc
      .lookupFunction<
        ffi.Pointer<ffi.Int> Function(),
        ffi.Pointer<ffi.Int> Function()
      >('__errno_location', isLeaf: true);
  final geteuid = _libc.lookupFunction<ffi.Uint32 Function(), int Function()>(
    'geteuid',
  );
  final _statx = _libc
      .lookupFunction<
        ffi.Int Function(
          ffi.Int,
          ffi.Pointer<Utf8>,
          ffi.Int,
          ffi.Uint32,
          ffi.Pointer<_LockStatx>,
        ),
        int Function(int, ffi.Pointer<Utf8>, int, int, ffi.Pointer<_LockStatx>)
      >('statx');

  _LockStatx inspect(int fd, Arena arena) {
    const requiredFields = 0x30f; // type, mode, nlink, uid, ino, size
    final result = arena<_LockStatx>();
    final status = _statx(
      fd,
      ''.toNativeUtf8(allocator: arena),
      0x1000 /* AT_EMPTY_PATH */,
      requiredFields,
      result,
    );
    if (status != 0 || (result.ref.mask & requiredFields) != requiredFields) {
      throw _ManagedAssociationLock._unavailable;
    }
    return result.ref;
  }

  int openFile(int dir, String name, Arena arena) {
    final path = name.toNativeUtf8(allocator: arena);
    // Atomically create mode 0600, never replace a preexisting inode.
    final fresh = openAt(
      dir,
      path,
      _cloexec | _nofollow | _createExclusive,
      0x180 /* 0600 */,
    );
    if (fresh >= 0) return fresh;
    if (errno().value != eexist) throw _ManagedAssociationLock._unavailable;
    final pin = openAt(dir, path, _path | _nofollow | _cloexec, 0);
    if (pin < 0) throw _ManagedAssociationLock._unavailable;
    try {
      final stat = inspect(pin, arena);
      if ((stat.mode & 0xf000) != 0x8000 ||
          stat.nlink != 1 ||
          stat.size != 0 ||
          stat.uid != geteuid() ||
          (stat.mode & 0x3f) != 0) {
        throw _ManagedAssociationLock._unavailable;
      }
      final file = openAt(
        atFdcwd,
        '/proc/self/fd/$pin'.toNativeUtf8(allocator: arena),
        _cloexec,
        0,
      );
      if (file < 0) throw _ManagedAssociationLock._unavailable;
      return file;
    } finally {
      close(pin);
    }
  }
}

// The Linux statx ABI has a fixed 256-byte result. Only fields needed to
// distinguish the directory and validate the lock inode are named here.
final class _LockStatx extends ffi.Struct {
  @ffi.Uint32()
  external int mask;
  @ffi.Array(12)
  external ffi.Array<ffi.Uint8> beforeLinks;
  @ffi.Uint32()
  external int nlink;
  @ffi.Uint32()
  external int uid;
  @ffi.Uint32()
  external int gid;
  @ffi.Uint16()
  external int mode;
  @ffi.Uint16()
  external int spare;
  @ffi.Uint64()
  external int inode;
  @ffi.Uint64()
  external int size;
  @ffi.Array(88)
  external ffi.Array<ffi.Uint8> beforeDev;
  @ffi.Uint32()
  external int devMajor;
  @ffi.Uint32()
  external int devMinor;
  @ffi.Array(112)
  external ffi.Array<ffi.Uint8> remaining;
}
