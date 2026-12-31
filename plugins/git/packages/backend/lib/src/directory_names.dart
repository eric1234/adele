part of 'git_worktree_environment_provider.dart';

/// One listen owns the walk, including any native metadata I/O that cannot be
/// interrupted. Stopping wakes both a paused producer and a pending list read.
final class _DirectoryListing {
  _DirectoryListing(this.owner, this.id, this.request);

  final GitWorktreeEnvironmentProvider owner;
  final EnvironmentId id;
  final EnvironmentDirectoryNamesRequest request;
  final _watch = Stopwatch();
  final _settled = Completer<void>();
  Completer<void>? _resume;
  DirectChildNames? _source;
  Future<void>? _cancelling;
  bool _stopped = false;

  late final _controller = StreamController<EnvironmentDirectoryNamesBatch>(
    sync: true,
    onListen: _run,
    onResume: _wake,
    onCancel: stop,
  );

  Stream<EnvironmentDirectoryNamesBatch> get stream => _controller.stream;

  void _wake() {
    _resume?.complete();
    _resume = null;
  }

  Future<void> stop() {
    _stopped = true;
    _wake();
    if (_source case final source?) {
      _cancelling ??= source.cancel().catchError((Object _) {
        // Preserve the stop reason. The walk joins this cleanup in finally.
      });
    }
    return _settled.future;
  }

  void _checkDeadline() {
    if (_stopped || _watch.elapsed >= owner._streamDeadline) {
      throw const EnvironmentFailure(
        code: 'directory_names_timed_out',
        message: 'The directory listing deadline expired.',
        details: {},
      );
    }
  }

  Future<void> _run() async {
    owner._listings.add(this);
    _watch.start();
    final timer = Timer(owner._streamDeadline, stop);
    try {
      await owner._observe(
        id,
        'directory listing',
        _list,
        checkDeadline: _checkDeadline,
      );
    } on EnvironmentFailure catch (error) {
      // Shared workspace failures can carry the relative path in details.
      if (_controller.hasListener) {
        _controller.addError(
          EnvironmentFailure(
            code: error.code,
            message: error.message,
            details: const {},
          ),
        );
      }
    } on Object {
      if (_controller.hasListener) {
        _controller.addError(
          const EnvironmentFailure(
            code: 'unreadable',
            message: 'The requested directory could not be listed.',
            details: {},
          ),
        );
      }
    } finally {
      timer.cancel();
      _watch.stop();
      owner._listings.remove(this);
      _settled.complete();
      // A paused listener may never consume the queued error or done event.
      unawaited(_controller.close());
    }
  }

  Future<void> _list(
    WorktreeEnvironment environment,
    int Function() requireLive,
  ) async {
    Future<void> demand() async {
      while (_controller.isPaused && !_stopped) {
        await (_resume ??= Completer<void>()).future;
      }
      requireLive();
    }

    final names = <String>[];
    var offset = 0;
    var batchBytes = 0;
    void publish() {
      requireLive();
      _controller.add(
        EnvironmentDirectoryNamesBatch(
          origin: request.origin,
          path: request.path,
          offset: offset,
          names: names,
        ),
      );
      offset += names.length;
      names.clear();
      batchBytes = 0;
    }

    await demand();
    final before = await owner._pathInspector.inspectDirectory(
      environment,
      request,
      requireLive,
    );
    await demand();
    final source = _source = DirectChildNames(before.path, requireLive);
    final seen = <String>{};
    var bytes = 0;
    try {
      while (true) {
        final name = await source.next();
        if (name == null) break;
        final size = utf8.encode(name).length;
        bytes += size;
        if (!seen.add(name)) throw _directoryChanged;
        if (seen.length > environmentDirectoryNamesLimit ||
            bytes > environmentDirectoryNamesByteLimit ||
            size > environmentDirectoryNamesBatchByteLimit) {
          throw const EnvironmentFailure(
            code: environmentDirectoryTooLargeCode,
            message: 'The directory exceeds the listing limits.',
            details: {},
          );
        }
        if (batchBytes + size > environmentDirectoryNamesBatchByteLimit) {
          await demand();
          publish();
        }
        names.add(name);
        batchBytes += size;
        if (names.length == environmentDirectoryNamesBatchLimit ||
            batchBytes == environmentDirectoryNamesBatchByteLimit) {
          await demand();
          publish();
        }
        if (_controller.isPaused) await demand();
      }
    } finally {
      _source = null;
      await (_cancelling ?? source.cancel());
    }
    await demand();
    if (names.isNotEmpty) {
      publish();
      await demand();
    }
    final after = await owner._pathInspector.inspectDirectory(
      environment,
      request,
      requireLive,
    );
    if (after != before) throw _directoryChanged;
    await environment.validateGitCheckout();
    await demand();
    publish(); // Empty marker. _observe still fences settlement at EOF.
    await demand();
  }
}

const _directoryChanged = EnvironmentFailure(
  code: 'directory_changed',
  message: 'The directory changed during enumeration.',
  details: {},
);
