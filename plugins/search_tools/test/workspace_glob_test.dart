import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:search_tools_plugin/src/glob_matcher.dart' show GlobRecords;
import 'package:search_tools_plugin/workspace_glob.dart';
import 'package:test/test.dart';

typedef _Event = EnvironmentSystemProgramEvent;
typedef _Stop = EnvironmentSystemProgramStop;
typedef _Failure = WorkspaceGlobFailure;
typedef _Kind = EnvironmentDirectoryEntryKind;
typedef _Reply = EnvironmentPathInspectionResult;

final _opened = _Event(
  kind: EnvironmentSystemProgramEventKind.opened,
  handle: 'from-opening',
  stream: null,
  bytesBase64: null,
  exitCode: null,
  stop: null,
);

_Event _bytes(List<int> data, {bool stderr = false}) => _Event(
  kind: EnvironmentSystemProgramEventKind.bytes,
  handle: null,
  stream: stderr
      ? EnvironmentProcessOutputStream.stderr
      : EnvironmentProcessOutputStream.stdout,
  bytesBase64: base64.encode(data),
  exitCode: null,
  stop: null,
);

_Event _out(String text) => _bytes(utf8.encode(text));

_Event _exit(int code, {bool? term, bool? kill}) => _Event(
  kind: EnvironmentSystemProgramEventKind.completed,
  handle: null,
  stream: null,
  bytesBase64: null,
  exitCode: code,
  stop: term == null
      ? null
      : EnvironmentSystemProgramStopEvidence(
          initialAccepted: term,
          escalationAccepted: kill,
        ),
);

_Reply _reply(
  List<String> paths, {
  EnvironmentFileOrigin origin = EnvironmentFileOrigin.workspace,
  Map<String, _Kind> kinds = const {},
}) => _Reply(
  origin: origin,
  entries: [
    for (final path in paths)
      EnvironmentPathInspectionEntry(
        path: path,
        kind: kinds[path] ?? (path.isEmpty ? _Kind.directory : _Kind.file),
        observationId: 'private-id',
      ),
  ],
);

final class _Grant
    implements
        AuthorizedEnvironmentSystemProgramService,
        AuthorizedEnvironmentPathInspectionService {
  _Grant(this.events);

  final Stream<_Event> events;
  final probes = <EnvironmentSystemProgramRequest>[];
  final launches = <EnvironmentSystemProgramExecutionRequest>[];
  final stops = <String>[];
  final stopped = Completer<void>();
  Future<_Stop>? acknowledgement;
  String banner = 'ripgrep 14.1.0\n';
  final batches = <EnvironmentPathInspectionRequest>[];
  final inspecting = Completer<void>();
  FutureOr<_Reply> Function(List<String>) inspect = _reply;

  @override
  Future<_Reply> inspectPaths(EnvironmentPathInspectionRequest request) async {
    batches.add(request);
    inspecting.complete();
    return inspect(request.paths);
  }

  void expectBatch(List<String> paths) {
    final request = batches.single;
    expect(request.origin, EnvironmentFileOrigin.workspace);
    expect(request.excludedComponent, '.git');
    expect(request.paths, paths);
  }

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    EnvironmentSystemProgramRequest request,
  ) async {
    probes.add(request);
    return EnvironmentSystemProgramObservation(
      observationId: 'actual-id',
      result: EnvironmentBufferedProcessResult(
        exitCode: 0,
        stdoutBase64: base64.encode(utf8.encode(banner)),
        stderrBase64: '',
      ),
    );
  }

  @override
  Stream<_Event> streamSystemProgram(
    EnvironmentSystemProgramExecutionRequest request,
  ) {
    launches.add(request);
    return events;
  }

  @override
  Future<_Stop> stopSystemProgram(String handle) {
    stops.add(handle);
    if (!stopped.isCompleted) stopped.complete();
    return acknowledgement ?? Future.value(_Stop.accepted);
  }
}

void main() {
  final one = WorkspaceGlob(pattern: '*.dart', limit: 1);
  final extra = _out('z.dart\x00miss\x00a-private.dart\x00');

  test(
    'bounds the frozen query and compiles before any program request',
    () async {
      for (final pattern in [
        '',
        'x' * 513,
        '/x',
        r'\\x',
        r'C:\x',
        'a/../x',
        'x\x00',
        '\ud800',
      ]) {
        expect(
          () => WorkspaceGlob(pattern: pattern),
          throwsA(_Failure.invalidInput),
        );
      }
      for (final limit in [0, 101]) {
        expect(
          () => WorkspaceGlob(pattern: '*', limit: limit),
          throwsA(_Failure.invalidInput),
        );
      }
      final grant = _Grant(const Stream.empty());
      for (final pattern in ['[', '{,src/}*.dart']) {
        await expectLater(
          WorkspaceGlob(pattern: pattern).discoverFiles(grant, grant).single,
          throwsA(_Failure.invalidPattern),
        );
      }
      expect(grant.probes, isEmpty);
      expect(grant.launches, isEmpty);
    },
  );

  test('one observed root walk, direct vs recursive POSIX matching', () async {
    for (final all in [false, true]) {
      final grant = _Grant(
        Stream.fromIterable([
          _opened,
          _out('src/z.dart\x00src/lib/a.dart\x00src/file.DART\x00z.dart\x00'),
          _exit(0),
        ]),
      );
      final result = WorkspaceGlob(
        pattern: all ? 'src/**/*.dart' : 'src/*.dart',
        includeIgnored: all,
      ).discoverFiles(grant, grant);
      expect(grant.probes, isEmpty);
      expect((await result.single).paths, [
        if (all) 'src/lib/a.dart',
        'src/z.dart',
      ]);
      final probe = grant.probes.single;
      expect(probe.program, 'rg');
      expect(probe.arguments, ['--no-config', '--version']);
      final launch = grant.launches.single;
      expect(launch.probe, same(probe));
      expect(launch.expectedObservationId, 'actual-id');
      expect(launch.workingDirectory, isNull);
      expect(launch.arguments, [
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
        if (all) '--no-ignore',
        '--files',
        '--null',
      ]);
    }
  });

  test(
    'incompatible banner and changed observation are distinct and never retried',
    () async {
      final bad = _Grant(const Stream.empty())..banner = 'private';
      await expectLater(
        one.discoverFiles(bad, bad).single,
        throwsA(_Failure.unavailable),
      );
      expect(bad.launches, isEmpty);
      final changed = _Grant(
        Stream.error(
          const EnvironmentFailure(
            code: 'system_program_observation_changed',
            message: 'private',
            details: {'private': true},
          ),
        ),
      );
      await expectLater(
        one.discoverFiles(changed, changed).single,
        throwsA(_Failure.observationChanged),
      );
      expect(changed.probes, hasLength(1));
      expect(changed.launches, hasLength(1));
      expect(changed.batches, isEmpty);
    },
  );

  test(
    'split UTF-8, leading BOM, newline, literal tilde and exact byte bound',
    () async {
      const name = '\ufeffline\n\u00e9.dart';
      final maximum = '\u00e9' * 2048;
      final grant = _Grant(
        Stream.fromIterable([
          _opened,
          for (final byte in utf8.encode('$name\x00~/file\x00')) _bytes([byte]),
          _out(maximum),
          _out('\x00'),
          _exit(0),
        ]),
      );
      final result = await WorkspaceGlob(
        pattern: '**',
      ).discoverFiles(grant, grant).single;
      expect(result.paths, ['~/file', maximum, name]);
      grant.expectBatch(['~/file', maximum, name, '']);
      expect(() => result.paths.clear(), throwsUnsupportedError);
    },
  );

  test(
    'malformed nonmatches and duplicate retained hits invalidate the walk',
    () async {
      for (final invalid in [
        _bytes([0xc3, 0x28, 0]),
        _out('x' * 4097),
        _out('unterminated'),
        for (final path in [
          '',
          '/x',
          'a/../x',
          './x',
          'a//x',
          'd/.GiT/x',
          'ok.dart',
        ])
          _out('$path\x00'),
      ]) {
        final grant = _Grant(
          Stream.fromIterable([
            _opened,
            _out('ok.dart\x00'),
            invalid,
            _exit(0),
          ]),
        );
        await expectLater(
          one.discoverFiles(grant, grant).single,
          throwsA(_Failure.invalidOutput),
        );
        expect(grant.stops, isEmpty);
        expect(grant.batches, isEmpty);
      }
    },
  );

  test('misses retain only the unfinished record, even at 100 hits', () {
    final records = GlobRecords('*.dart', 100);
    for (var i = 0; i < 100; i++) {
      expect(records.consume(utf8.encode('$i.dart\x00')), isFalse);
    }
    for (var i = 0; i < 128; i++) {
      final misses = [for (var j = 0; j < 100; j++) '$i-$j-${'x' * 170}\x00'];
      expect(records.consume(utf8.encode('${misses.join()}part')), isFalse);
      expect(records.retainedCount, 100);
      expect(records.pendingBytes, 4);
    }
    expect(records.consume(utf8.encode('.dart\x00unread')), isTrue);
    expect(records.pendingBytes, 0);
    expect(records.finish().paths, hasLength(100));
  });

  test(
    'exactly full is complete; only the next match stops, before sorting',
    () async {
      for (final capped in [false, true]) {
        final grant = _Grant(
          Stream.fromIterable([
            _opened,
            _out('z.dart\x00miss\x00b.dart\x00nested/y.dart\x00'),
            if (capped) ...[
              _bytes([...utf8.encode('a-private.dart\x00'), 0xff, 0]),
              _out('z.dart\x00../bad\x00'),
            ],
            _exit(capped ? -15 : 0, term: capped ? true : null),
          ]),
        );
        final result = await WorkspaceGlob(
          pattern: '*.dart',
          limit: 2,
        ).discoverFiles(grant, grant).single;
        grant.expectBatch([
          'b.dart',
          'z.dart',
          if (capped) 'a-private.dart',
          '',
        ]);
        expect(result.paths, ['b.dart', 'z.dart']);
        expect(result.limit, 2);
        expect(result.coverage.name, capped ? 'matchLimit' : 'complete');
        expect(grant.stops, [if (capped) 'from-opening']);
      }
    },
  );

  test(
    'natural exit can race stop; signal must match accepted evidence',
    () async {
      for (final (stop, exit, success) in [
        (_Stop.inactive, _exit(0), true),
        (_Stop.accepted, _exit(0, term: false), true),
        (_Stop.accepted, _exit(-9, term: true, kill: true), true),
        (_Stop.inactive, _exit(-15), false),
        (_Stop.accepted, _exit(-15, term: false), false),
        (_Stop.accepted, _exit(-9, term: true), false),
        (_Stop.accepted, _exit(-15), false),
        (_Stop.accepted, _exit(2, term: true), false),
        (_Stop.duplicate, _exit(0), false),
      ]) {
        final grant = _Grant(Stream.fromIterable([_opened, extra, exit]))
          ..acknowledgement = Future.value(stop);
        final result = one.discoverFiles(grant, grant).single;
        if (success) {
          expect((await result).paths, ['z.dart']);
        } else {
          await expectLater(result, throwsA(_Failure.execution));
          expect(grant.batches, isEmpty);
        }
        expect(grant.stops, ['from-opening']);
      }
    },
  );

  test('exit 1 requires no candidates; signals require our own stop', () async {
    final empty = _Grant(Stream.fromIterable([_opened, _exit(1)]));
    expect((await one.discoverFiles(empty, empty).single).paths, isEmpty);
    empty.expectBatch(['']);
    for (final exit in [_exit(1), _exit(-15, term: true), _exit(2)]) {
      final grant = _Grant(
        Stream.fromIterable([_opened, _out('miss\x00'), exit]),
      );
      await expectLater(
        one.discoverFiles(grant, grant).single,
        throwsA(_Failure.execution),
      );
    }
  });

  test(
    'late diagnostics, overflow, missing completion or failed EOF discard the cap',
    () async {
      for (final end in ['stderr', 'overflow', 'incomplete', 'failure']) {
        Stream<_Event> events() async* {
          yield _opened;
          yield extra;
          if (end == 'incomplete') return;
          if (end == 'stderr' || end == 'overflow') {
            yield _bytes(utf8.encode('private'), stderr: true);
            if (end == 'overflow') {
              yield _bytes(List.filled(8192, 42), stderr: true);
            }
          }
          yield _exit(-15, term: true);
          if (end == 'failure') throw StateError('private');
        }

        final grant = _Grant(events());
        await expectLater(
          one.discoverFiles(grant, grant),
          emitsInOrder([
            emitsError(
              end == 'incomplete' ? _Failure.invalidOutput : _Failure.execution,
            ),
            emitsDone,
          ]),
        );
        expect(grant.stops, ['from-opening']);
        expect(grant.batches, isEmpty);
      }
    },
  );

  test(
    'one full batch checks 100 sorted names, private extra and root',
    () async {
      final paths = List.generate(100, (i) => 'item-$i.dart')..sort();
      final grant = _Grant(
        Stream.fromIterable([
          _opened,
          _out('${paths.reversed.join('\x00')}\x00a-private.dart\x00'),
          _exit(-15, term: true),
        ]),
      );
      final result = await WorkspaceGlob(
        pattern: '*.dart',
      ).discoverFiles(grant, grant).single;
      grant.expectBatch([...paths, 'a-private.dart', '']);
      expect(result.paths, paths);
      expect(result.truncated, isTrue);
      expect(result.limit, 100);
    },
  );

  test(
    'invalid inspection discards every hit and exposes only safe failures',
    () async {
      Never failBatch(String code, [int? index]) => throw EnvironmentFailure(
        code: code,
        message: 'private error: a-private.dart',
        details: {'private': 'private-id', 'index': ?index},
      );
      for (final (inspect, expected)
          in <(_Reply Function(List<String>), _Failure)>[
            ((_) => failBatch('not_found', 0), _Failure.notFound),
            ((_) => failBatch('not_found', 1), _Failure.invalidOutput),
            (
              (_) => failBatch('path_alias_unsupported', 1),
              _Failure.invalidOutput,
            ),
            (
              (_) => failBatch(environmentPathInspectionUnavailableCode),
              _Failure.inspectionUnavailable,
            ),
            ((_) => failBatch('path_inspection_timed_out'), _Failure.timedOut),
            ((_) => throw StateError('private'), _Failure.execution),
            for (final path in ['z.dart', 'a-private.dart', ''])
              (
                (paths) => _reply(paths, kinds: {path: _Kind.other}),
                _Failure.invalidOutput,
              ),
            (
              (paths) => _reply(paths, origin: EnvironmentFileOrigin.home),
              _Failure.invalidOutput,
            ),
            (
              (paths) => _reply(paths.reversed.toList()),
              _Failure.invalidOutput,
            ),
            ((paths) => _reply(paths.sublist(1)), _Failure.invalidOutput),
          ]) {
        final grant = _Grant(
          Stream.fromIterable([_opened, extra, _exit(-15, term: true)]),
        )..inspect = inspect;
        await expectLater(
          one.discoverFiles(grant, grant),
          emitsInOrder([emitsError(expected), emitsDone]),
        );
        grant.expectBatch(['z.dart', 'a-private.dart', '']);
        expect(grant.launches, hasLength(1));
      }
    },
  );

  test(
    'stop holds credit, drains through EOF, then waits for inspection',
    () async {
      final ack = Completer<_Stop>();
      final draining = Completer<void>();
      final atEof = Completer<void>();
      final release = Completer<void>();
      Stream<_Event> events() async* {
        yield _opened;
        yield extra;
        draining.complete();
        yield _out('ignored');
        yield _exit(-15, term: true);
        atEof.complete();
        await release.future;
      }

      final held = Completer<_Reply>();
      final grant = _Grant(events())
        ..acknowledgement = ack.future
        ..inspect = (_) => held.future;
      final seen = <EnvironmentFileDiscoveryResult>[];
      final done = one.discoverFiles(grant, grant).forEach(seen.add);
      await grant.stopped.future;
      expect(draining.isCompleted, isFalse);
      ack.complete(_Stop.accepted);
      await atEof.future;
      expect(seen, isEmpty);
      expect(grant.batches, isEmpty);
      release.complete();
      await grant.inspecting.future;
      grant.expectBatch(['z.dart', 'a-private.dart', '']);
      expect(seen, isEmpty);
      held.complete(_reply(grant.batches.single.paths));
      await done;
      expect(seen.single.truncated, isTrue);
      expect(grant.stops, ['from-opening']);
    },
  );

  test(
    'abandoning during stop does not await the reply or resume the pipe',
    () async {
      final ack = Completer<_Stop>();
      final events = StreamController<_Event>();
      final grant = _Grant(events.stream)..acknowledgement = ack.future;
      final subscription = one
          .discoverFiles(grant, grant)
          .listen((_) => fail('Unexpected result'));
      events
        ..add(_opened)
        ..add(extra);
      await grant.stopped.future;
      expect(events.isPaused, isTrue);
      await subscription.cancel().timeout(const Duration(seconds: 3));
      expect(events.hasListener, isFalse);
      ack.complete(_Stop.accepted);
      await events.close();
      expect(grant.stops, ['from-opening']);
    },
  );

  for (final (timeout, inspecting) in [
    (false, false),
    (true, false),
    (false, true),
    (true, true),
  ]) {
    test(
      '${timeout ? 'deadline' : 'cancellation'} abandons ${inspecting ? 'inspection' : 'a paused matcher'} without another credit',
      () async {
        final held = Completer<_Reply>();
        final paused = Completer<void>();
        var resumed = false;
        final events = StreamController<_Event>(
          onResume: () {
            if (paused.isCompleted) resumed = true;
          },
        );
        final grant = _Grant(
          events.stream.map((event) {
            if (event == extra) paused.complete();
            return event;
          }),
        )..inspect = (_) => held.future;
        late final Timer deadline;
        late void Function() expire;
        final errors = <Object>[];
        final done = Completer<void>();
        final subscription = runZoned(
          () => one
              .discoverFiles(grant, grant)
              .listen(
                (_) => fail('Unexpected result'),
                onError: errors.add,
                onDone: done.complete,
              ),
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, callback) {
              final timer = parent.createTimer(zone, duration, callback);
              if (duration == const Duration(seconds: 30)) {
                deadline = timer;
                expire = callback;
              }
              return timer;
            },
          ),
        );
        events.add(_opened);
        if (inspecting) {
          events.add(_exit(1));
          await events.close();
          await grant.inspecting.future;
          expect(deadline.isActive, isTrue);
        } else {
          events.add(extra);
          await paused.future.timeout(const Duration(seconds: 3));
          expect(events.isPaused, isTrue);
        }
        if (timeout) {
          expire();
          await done.future;
          expect(errors, [_Failure.timedOut]);
        } else {
          await subscription.cancel();
          expect(errors, isEmpty);
        }
        expect(deadline.isActive, isFalse);
        expect(events.hasListener, isFalse);
        expect(resumed, isFalse);
        expect(grant.stops, isEmpty);
        if (inspecting) {
          if (timeout) {
            held.completeError(StateError('private late error'));
          } else {
            held.complete(_reply(['']));
          }
          await Future<void>.delayed(Duration.zero);
          expect(errors, [if (timeout) _Failure.timedOut]);
          grant.expectBatch(['']);
        } else {
          await events.close();
        }
      },
    );
  }
}
