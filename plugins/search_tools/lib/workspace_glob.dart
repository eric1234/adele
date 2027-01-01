import 'dart:async';
import 'dart:convert';
import 'dart:io' show ProcessSignal;
import 'dart:isolate';

import 'package:adele_environment/adele_environment.dart';

import 'src/glob_matcher.dart';

export 'src/glob_matcher.dart' show WorkspaceGlobFailure;

/// A workspace-root query, independent of catalog profiles and launch authority.
final class WorkspaceGlob {
  WorkspaceGlob({
    required this.pattern,
    this.limit = environmentFileDiscoveryLimit,
    this.includeIgnored = false,
  }) {
    if (limit < 1 ||
        limit > environmentFileDiscoveryLimit ||
        pattern.isEmpty ||
        pattern.length > 512 ||
        pattern.startsWith('/') ||
        pattern.startsWith(r'\\') ||
        RegExp(r'^[A-Za-z]:[/\\]').hasMatch(pattern) ||
        pattern.split('/').contains('..') ||
        pattern.contains('\x00') ||
        pattern.runes.any((rune) => rune >= 0xd800 && rune <= 0xdfff)) {
      throw WorkspaceGlobFailure.invalidInput;
    }
  }

  final String pattern;
  final int limit;
  final bool includeIgnored;

  /// Listen only after authorization. Cancelling abandons the walk, unlike
  /// stopping at an extra match, which still requires a clean drain.
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    AuthorizedEnvironmentSystemProgramService programs,
    AuthorizedEnvironmentPathInspectionService inspection,
  ) => _Walk(this, programs, inspection).output.stream;
}

final _version = EnvironmentSystemProgramRequest(
  program: 'rg',
  arguments: const ['--no-config', '--version'],
);

Future<String> _observeRipgrep(
  AuthorizedEnvironmentSystemProgramService programs,
) async {
  final observed = await programs.observeSystemProgram(_version);
  final result = observed.result;
  final banner = decodeEnvironmentProcessBytes(
    result.stdoutBase64,
    maximumBytes: environmentSystemProgramPipeLimit,
  );
  if (result.exitCode != 0 ||
      result.stderrBase64.isNotEmpty ||
      !RegExp(r'^ripgrep \d+\.\d+\.\d+\b').hasMatch(latin1.decode(banner))) {
    throw WorkspaceGlobFailure.unavailable;
  }
  return observed.observationId;
}

const _budget = Duration(seconds: 30);

final class _Walk {
  _Walk(this.query, this.programs, this.inspection);

  final WorkspaceGlob query;
  final AuthorizedEnvironmentSystemProgramService programs;
  final AuthorizedEnvironmentPathInspectionService inspection;
  late final output = StreamController<EnvironmentFileDiscoveryResult>(
    onListen: _run,
    onCancel: _close,
  );
  final _watch = Stopwatch();
  late final Timer _deadline;
  late final _port = ReceivePort();
  late final _replies = StreamIterator<Object?>(_port);
  late final Future<Isolate> _worker;
  StreamIterator<EnvironmentSystemProgramEvent>? _events;
  Future<void>? _closing;

  void _checkLive() {
    if (_closing != null || _watch.elapsed >= _budget) {
      throw WorkspaceGlobFailure.timedOut;
    }
  }

  Future<T> _receive<T>() async {
    if (await _replies.moveNext()) {
      _checkLive();
      final reply = _replies.current;
      if (reply is WorkspaceGlobFailure) throw reply;
      if (reply is T) return reply;
    }
    throw WorkspaceGlobFailure.execution;
  }

  Future<void> _run() async {
    _watch.start();
    _deadline = Timer(_budget, () => _finish(WorkspaceGlobFailure.timedOut));
    try {
      _worker = Isolate.spawn(
        matchPaths,
        (_port.sendPort, query.pattern, query.limit),
        onExit: _port.sendPort,
        onError: _port.sendPort,
      );
      await _worker;
      final input = await _receive<SendPort>();
      final id = await _observeRipgrep(programs);
      _checkLive();
      final request = EnvironmentSystemProgramExecutionRequest(
        probe: _version,
        expectedObservationId: id,
        workingDirectory: null,
        // Neither operands nor positive globs: these can override ignores.
        arguments: [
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
          if (query.includeIgnored) '--no-ignore',
          '--files',
          '--null',
        ],
      );
      final events = _events = StreamIterator(
        programs.streamSystemProgram(request),
      );
      await _drain(events, input);
      _checkLive();
      input.send(null);
      final candidates = await _receive<GlobCandidates>();
      final result = await _verify(candidates);
      _checkLive();
      await _finish(result);
    } on EnvironmentFailure catch (error) {
      await _finish(switch (error.code) {
        environmentSystemProgramUnavailableCode ||
        environmentSystemProgramObservationUnavailableCode ||
        environmentSystemProgramExecutionUnavailableCode =>
          WorkspaceGlobFailure.unavailable,
        'system_program_changed' || 'system_program_observation_changed' =>
          WorkspaceGlobFailure.observationChanged,
        'process_timed_out' => WorkspaceGlobFailure.timedOut,
        _ => WorkspaceGlobFailure.execution,
      });
    } on WorkspaceGlobFailure catch (failure) {
      await _finish(failure);
    } on Object {
      await _finish(WorkspaceGlobFailure.execution);
    }
  }

  Future<EnvironmentFileDiscoveryResult> _verify(GlobCandidates hits) async {
    final request = EnvironmentPathInspectionRequest(
      origin: EnvironmentFileOrigin.workspace,
      paths: [...hits.paths, ?hits.extra, ''],
      excludedComponent: '.git',
    );
    _checkLive();
    final EnvironmentPathInspectionResult result;
    try {
      result = request.validateResult(await inspection.inspectPaths(request));
    } on EnvironmentFailure catch (error) {
      // Only a retained item can carry a missing-file distinction. Never
      // expose which item failed or why the private witness was rejected.
      if (error.details.containsKey('index')) {
        final index = error.details['index'];
        if (error.code == 'not_found' &&
            index is int &&
            index >= 0 &&
            index < hits.paths.length) {
          throw WorkspaceGlobFailure.notFound;
        }
        throw WorkspaceGlobFailure.invalidOutput;
      }
      throw switch (error.code) {
        environmentPathInspectionUnavailableCode =>
          WorkspaceGlobFailure.inspectionUnavailable,
        'path_inspection_timed_out' => WorkspaceGlobFailure.timedOut,
        _ => WorkspaceGlobFailure.execution,
      };
    } on FormatException {
      throw WorkspaceGlobFailure.invalidOutput;
    } finally {
      // Abandonment fences the unary reply, not the provider's native I/O.
      _checkLive();
    }
    for (final entry in result.entries) {
      final expected = entry.path.isEmpty
          ? EnvironmentDirectoryEntryKind.directory
          : EnvironmentDirectoryEntryKind.file;
      if (entry.kind != expected) throw WorkspaceGlobFailure.invalidOutput;
    }
    return EnvironmentFileDiscoveryResult(
      paths: hits.paths,
      limit: query.limit,
      coverage: hits.extra == null
          ? EnvironmentFileDiscoveryCoverage.complete
          : EnvironmentFileDiscoveryCoverage.matchLimit,
    );
  }

  Future<void> _drain(
    StreamIterator<EnvironmentSystemProgramEvent> events,
    SendPort input,
  ) async {
    String? handle;
    EnvironmentSystemProgramStop? stop;
    EnvironmentSystemProgramEvent? completion;
    var stdoutSeen = false;
    var stderrBytes = 0;
    // moveNext grants the next credit only after the worker acknowledges.
    while (await events.moveNext()) {
      _checkLive();
      final event = events.current;
      if (completion != null ||
          (handle == null) !=
              (event.kind == EnvironmentSystemProgramEventKind.opened)) {
        throw WorkspaceGlobFailure.invalidOutput;
      }
      switch (event.kind) {
        case EnvironmentSystemProgramEventKind.opened:
          handle = event.handle;
        case EnvironmentSystemProgramEventKind.bytes:
          if (event.stream == EnvironmentProcessOutputStream.stderr) {
            stderrBytes += decodeEnvironmentProcessBytes(
              event.bytesBase64!,
              maximumBytes: environmentSystemProgramPipeLimit - stderrBytes,
            ).length;
          } else if (stop == null) {
            stdoutSeen = true;
            input.send(base64.decode(event.bytesBase64!));
            if (await _receive<bool>()) {
              stop = await programs.stopSystemProgram(handle!);
            }
          }
        case EnvironmentSystemProgramEventKind.completed:
          completion = event;
      }
      _checkLive();
    }
    if (completion == null) throw WorkspaceGlobFailure.invalidOutput;
    final evidence = completion.stop;
    final code = completion.exitCode!;
    // An inactive handle can mean the child exited before the stop arrived.
    // Even an accepted stop is not evidence that a signal was delivered.
    final clean =
        code == 0 ||
        (code == 1 && !stdoutSeen) ||
        (code == -ProcessSignal.sigterm.signalNumber &&
            evidence?.initialAccepted == true) ||
        (code == -ProcessSignal.sigkill.signalNumber &&
            evidence?.escalationAccepted == true);
    if (!clean ||
        stderrBytes != 0 ||
        stop == EnvironmentSystemProgramStop.duplicate ||
        (stop == EnvironmentSystemProgramStop.accepted) != (evidence != null)) {
      throw WorkspaceGlobFailure.execution;
    }
  }

  Future<void> _finish(Object result) async {
    if (_closing != null) return;
    await _close();
    if (result is EnvironmentFileDiscoveryResult) {
      output.add(result);
    } else {
      output.addError(result);
    }
    unawaited(output.close());
  }

  // Reserve settlement before cancellation can synchronously wake moveNext.
  Future<void> _close() => _closing ??= Future.microtask(() async {
    _deadline.cancel();
    _port.close();
    try {
      await Future.wait<void>([
        _replies.cancel(),
        _worker.then((worker) => worker.kill(priority: Isolate.immediate)),
        if (_events case final events?) events.cancel(),
      ]);
    } on Object {
      // Spawn failure or a failed cancellation cannot recover a result.
    }
  });
}
