@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:git_backend/src/foreground_process.dart';
import 'package:test/test.dart';

import 'support/credit_channel.dart';

const _bound = Duration(seconds: 8);
const _budget = 8 * 1024 * 1024;
const _out = EnvironmentProcessOutputStream.stdout;
const _err = EnvironmentProcessOutputStream.stderr;

void main() {
  if (Abi.current() != Abi.linuxX64) {
    test('native system program', () {}, skip: 'Requires Linux x64.');
    return;
  }
  final id = EnvironmentId('stream-test');
  final request = EnvironmentSystemProgramRequest(
    program: 'witness',
    arguments: ['probe', ''],
  );
  late Directory temp;
  late Directory home;
  late WorktreeEnvironment worktree;
  late File installation;
  late File marker;
  late GitBufferedProcessSupervisor supervisor;
  late String observationId;
  late bool live;
  late int checks;
  final starts = <String>[];
  final children = <Process>[];
  final pipes = <_Pipe>[];
  Future<void> Function(String mode)? beforeStart;
  Stream<List<int>> Function(Stream<List<int>>)? transform;

  int requireBinding() {
    checks++;
    if (!live) {
      throw const EnvironmentFailure(
        code: 'environment_not_live',
        message: 'Binding changed.',
        details: {},
      );
    }
    return 1;
  }

  Future<Process> start(
    String launcher,
    List<String> argv, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) async {
    final mode = argv[2];
    starts.add(mode);
    await beforeStart?.call(mode);
    final process = await Process.start(
      launcher,
      argv,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
      runInShell: false,
    );
    children.add(process);
    if (mode == 'probe') return process;
    final out = _Pipe(transform?.call(process.stdout) ?? process.stdout);
    final err = _Pipe(process.stderr);
    pipes.addAll([out, err]);
    return _ProcessView(process, out, err);
  }

  Future<void> prepare({
    int chunk = 32 * 1024,
    int budget = _budget,
    Duration deadline = const Duration(seconds: 30),
    bool instrument = true,
  }) async {
    supervisor = GitBufferedProcessSupervisor(
      searchInstallationDirectories: [
        '${temp.path}/first',
        installation.parent.path,
      ],
      startProcess: instrument ? start : null,
      streamDeadline: deadline,
      maximumChunkBytes: chunk,
      maximumPendingBytes: budget,
    );
    addTearDown(supervisor.close);
    final observation = await GitSystemProgramProbe(
      supervisor: supervisor,
      environmentId: id,
      environment: worktree,
      request: request,
      requireBinding: requireBinding,
    ).observe().timeout(_bound);
    expect(observation.result.exitCode, 37);
    await _until(() => supervisor.activeExecutionCount == 0);
    observationId = observation.observationId;
    children.clear();
    starts.clear();
    checks = 0;
  }

  GitSystemProgramInvocation invoke(
    List<String> arguments, {
    String? expected,
    EnvironmentDirectDirectory? workingDirectory,
  }) => supervisor.streamSystemProgram(
    environment: worktree,
    environmentId: id,
    requireBinding: requireBinding,
    request: EnvironmentSystemProgramExecutionRequest(
      probe: request,
      expectedObservationId: expected ?? observationId,
      arguments: arguments,
      workingDirectory: workingDirectory,
    ),
  );

  setUp(() async {
    live = true;
    checks = 0;
    starts.clear();
    children.clear();
    pipes.clear();
    beforeStart = null;
    transform = null;
    temp = await Directory.systemTemp.createTemp('adele-program-');
    addTearDown(() => temp.delete(recursive: true));
    final checkout = await Directory('${temp.path}/checkout').create();
    final root = await Directory('${checkout.path}/nested').create();
    final gitDirectory = await Directory('${temp.path}/metadata').create();
    final contents = 'gitdir: ${gitDirectory.path}\n';
    marker = await File('${checkout.path}/.git').writeAsString(contents);
    home = await Directory('${temp.path}/Private-Home').create();
    worktree = WorktreeEnvironment(
      root,
      fileEnvironment: {'HOME': home.path},
      gitCheckout: (
        root: checkout,
        gitDirectory: gitDirectory,
        marker: contents,
      ),
    );
    final bin = await Directory('${temp.path}/installed').create();
    installation = File('${bin.path}/${request.program}');
    final build = await Process.run('cc', [
      '-pthread',
      '-DFIXTURE="${temp.path}"',
      '-DROOT="${root.path}"',
      'test/fixtures/system_program_stream.c',
      '-o',
      installation.path,
    ]);
    expect(build.exitCode, 0, reason: '${build.stderr}');
  });

  Future<void> released(GitSystemProgramInvocation run) async {
    await _until(() => supervisor.activeExecutionCount == 0);
    expect(supervisor.retainedOutputBytes, 0);
    expect(run.retainedBytes, 0);
    expect(pipes.every((pipe) => pipe.subscription?.cancelled == true), isTrue);
    expect(run.stop(), EnvironmentSystemProgramStop.inactive);
    for (final child in children) {
      await child.exitCode.timeout(_bound);
      expect(await Directory('/proc/${child.pid}').exists(), isFalse);
    }
  }

  Future<int> descendant() async {
    final pid = int.parse(await File('${temp.path}/descendant').readAsString());
    addTearDown(() async {
      if (await _alive(pid)) Process.killPid(pid, ProcessSignal.sigkill);
    });
    return pid;
  }

  group('generated provider', () {
    late GitWorktreeEnvironmentProvider provider;
    late CreditChannel channel;
    late GeneratedEnvironmentProvider host;
    final other = EnvironmentId('other');

    GeneratedEnvironmentProvider connect(
      GitWorktreeEnvironmentProvider backend,
    ) {
      backend.liveObjects.bind(id, worktree);
      backend.liveObjects.bind(other, worktree);
      addTearDown(backend.close);
      final dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(backend),
      );
      addTearDown(dispatcher.close);
      final transport = CreditChannel(dispatcher);
      if (backend == provider) channel = transport;
      return GeneratedEnvironmentProvider(
        providerId: backend.providerId,
        service: EnvironmentProviderServiceClient(transport),
      );
    }

    Future<void> setup({int chunk = 1, int seconds = 30}) async {
      provider = GitWorktreeEnvironmentProvider(
        searchInstallationDirectories: [installation.parent.path],
        maximumChunkBytes: chunk,
        streamDeadline: Duration(seconds: seconds),
      );
      host = connect(provider);
      final observation = await host
          .observeSystemProgram(id, request)
          .timeout(_bound);
      expect(observation.result.exitCode, 37);
      observationId = observation.observationId;
    }

    Stream<EnvironmentSystemProgramEvent> stream(String mode) =>
        host.streamSystemProgram(
          id,
          EnvironmentSystemProgramExecutionRequest(
            probe: request,
            expectedObservationId: observationId,
            arguments: [mode],
            workingDirectory: null,
          ),
        );

    Future<EnvironmentSystemProgramStop> stop(String handle) =>
        host.stopSystemProgram(id, handle).timeout(_bound);

    test(
      'paused stop preserves the exact suffix and late stderr, not the sibling',
      () async {
        await setup();
        final first = await _CreditRun(stream('late')).pauseAfterPrefix();
        final second = await _CreditRun(stream('late')).pauseAfterPrefix();
        expect(first.handle, isNot(second.handle));
        expect(first.handle, isNot(observationId));
        final paused = channel.credits;
        expect(
          await stop(observationId),
          EnvironmentSystemProgramStop.inactive,
        );
        expect(
          await host.stopSystemProgram(other, first.handle).timeout(_bound),
          EnvironmentSystemProgramStop.inactive,
        );
        final replacement = connect(
          GitWorktreeEnvironmentProvider(
            searchInstallationDirectories: [installation.parent.path],
          ),
        );
        expect(
          await replacement.stopSystemProgram(id, first.handle).timeout(_bound),
          EnvironmentSystemProgramStop.inactive,
        );
        final watch = Stopwatch()..start();
        expect(await stop(first.handle), EnvironmentSystemProgramStop.accepted);
        watch.stop();
        await _until(
          () async =>
              await stop(first.handle) == EnvironmentSystemProgramStop.inactive,
        );
        expect(channel.credits, paused);
        await first.finishLate();
        expect(await stop(first.handle), EnvironmentSystemProgramStop.inactive);
        expect(
          await stop(second.handle),
          EnvironmentSystemProgramStop.accepted,
        );
        await second.finishLate();
        print(
          'paused stop ack=${watch.elapsedMicroseconds}us; no replacement credit; both exit 47 after independent stops',
        );
      },
    );

    test('duplicate paused stop is live until escalation', () async {
      await setup();
      final run = await _CreditRun(stream('resist')).pauseAfterPrefix();
      final paused = channel.credits;
      // This fixture ignores TERM. Queue both requests in the same turn.
      expect(await Future.wait([stop(run.handle), stop(run.handle)]), [
        EnvironmentSystemProgramStop.accepted,
        EnvironmentSystemProgramStop.duplicate,
      ]);
      expect(channel.credits, paused);
      final end = await run.finish();
      expect(end.exitCode, -ProcessSignal.sigkill.signalNumber);
      expect(end.stop!.initialAccepted, isTrue);
      expect(end.stop!.escalationAccepted, isTrue);
      expect(await stop(run.handle), EnvironmentSystemProgramStop.inactive);
    });

    test(
      'same-ID rebind retires control before delivery and cannot select the new run',
      () async {
        await setup();
        final old = await _CreditRun(stream('late')).pauseAfterPrefix();
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, worktree);
        expect(await stop(old.handle), EnvironmentSystemProgramStop.inactive);
        final fresh = await host
            .observeSystemProgram(id, request)
            .timeout(_bound);
        expect(fresh.observationId, isNot(observationId));
        observationId = fresh.observationId;
        final current = await _CreditRun(stream('late')).pauseAfterPrefix();
        expect(await stop(old.handle), EnvironmentSystemProgramStop.inactive);
        await expectLater(
          old.next(),
          throwsA(_failure('environment_not_live')),
        );
        expect(
          await stop(current.handle),
          EnvironmentSystemProgramStop.accepted,
        );
        await current.finishLate();
      },
    );

    test('fresh comparison fails before opening or launching', () async {
      await setup();
      final pending = stream('tree');
      await File('${temp.path}/change').create();
      final run = _CreditRun(pending);
      await expectLater(
        run.next(),
        throwsA(_failure('system_program_observation_changed')),
      );
      expect(await File('${temp.path}/descendant').exists(), isFalse);
    });

    for (final action in ['cancel', 'timeout', 'shutdown']) {
      test('paused $action reclaims the group without credit', () async {
        await setup(seconds: action == 'timeout' ? 2 : 30);
        final run = await _CreditRun(stream('tree')).pauseAfterPrefix();
        final pid = await descendant();
        expect(await _alive(pid), isTrue);
        final paused = channel.credits;
        if (action == 'cancel') await run.cancel();
        if (action == 'shutdown') await provider.close().timeout(_bound);
        await _until(() async => !await _alive(pid));
        if (action == 'shutdown') {
          await expectLater(
            stop(run.handle),
            throwsA(_failure('environment_provider_closed')),
          );
        } else {
          expect(await stop(run.handle), EnvironmentSystemProgramStop.inactive);
        }
        expect(channel.credits, paused);
        if (action != 'cancel') {
          await expectLater(
            run.next(),
            throwsA(
              _failure(
                action == 'timeout'
                    ? 'process_timed_out'
                    : 'environment_provider_closed',
              ),
            ),
          );
        }
      });
    }

    test(
      'multi-MiB per-pipe binary fidelity under single-item credit',
      () async {
        await setup(chunk: environmentSystemProgramChunkLimit);
        final watch = Stopwatch()..start();
        final run = _CreditRun(stream('pressure'));
        expect((await run.next()).handle, isNotNull);
        final counts = {_out: 0, _err: 0};
        while (true) {
          final event = await run.next();
          if (event.exitCode != null) {
            expect(event.exitCode, 23);
            expect(event.stop, isNull);
            break;
          }
          final pipe = event.stream!;
          final bytes = decodeEnvironmentProcessBytes(
            event.bytesBase64!,
            maximumBytes: environmentSystemProgramChunkLimit,
          );
          _verify(bytes, counts[pipe]!, pipe == _out ? 1 : 2);
          counts[pipe] = counts[pipe]! + bytes.length;
        }
        await run.eof();
        expect(counts, {
          _out: 10 * 1024 * 1024 + 37,
          _err: 9 * 1024 * 1024 + 19,
        });
        print(
          'generated stdout=${counts[_out]} stderr=${counts[_err]} credits=${channel.credits} elapsed=${watch.elapsedMilliseconds}ms',
        );
      },
      timeout: const Timeout(Duration(seconds: 45)),
    );
  });

  test(
    'lazy one-shot re-probe, separate frozen literal argv and root',
    () async {
      await prepare();
      // A new higher-priority candidate appearing during the re-probe must
      // not be selected by a second name resolution before execution.
      beforeStart = (mode) async {
        if (mode != 'probe') return;
        final first = await Directory('${temp.path}/first').create();
        await File('/usr/bin/false').copy('${first.path}/${request.program}');
      };
      final args = [
        'literal',
        '',
        r'$HOME; $(false) | *',
        'two words',
        ...List.filled(2048, '--literal=012345678901234567890123456789'),
      ];
      final run = invoke(args);
      args.clear();
      expect(run.stop(), EnvironmentSystemProgramStop.inactive);
      expect(supervisor.activeExecutionCount, 0);
      expect(starts, isEmpty);
      expect(checks, 0);
      final events = await run.events.toList().timeout(_bound);
      expect(events, hasLength(2));
      expect(events.first, isA<GitSystemProgramOpened>());
      final result = events.last as GitSystemProgramCompleted;
      expect(result.exitCode, 23);
      expect(result.stop, isNull);
      expect(starts, ['probe', 'literal']);
      expect(() => run.events.listen(null), throwsStateError);
      await released(run);
    },
  );

  group('payload directory', () {
    const workspace = EnvironmentFileOrigin.workspace;
    const absolute = EnvironmentFileOrigin.filesystemRoot;
    const user = EnvironmentFileOrigin.home;
    EnvironmentDirectDirectory directory(
      EnvironmentFileOrigin origin,
      String path, [
      String? excluded,
    ]) => EnvironmentDirectDirectory(
      origin: origin,
      path: path,
      excludedComponent: excluded,
    );

    late Directory selected;
    setUp(() async {
      selected = await Directory('${home.path}/x').create();
    });

    test('one neutral observation, distinct direct payload roots', () async {
      final root = worktree.root.path;
      final literal = await Directory('$root/~/x').create(recursive: true);
      await File('/usr/bin/false').copy('${selected.path}/witness');
      await prepare();
      for (final (address, expected) in [
        (null, root),
        (directory(workspace, ''), root),
        (directory(workspace, '~/x', 'checkout'), literal.path),
        (directory(user, ''), home.path),
        (directory(user, 'x'), selected.path),
        (directory(absolute, ''), '/'),
        (directory(absolute, selected.path.substring(1)), selected.path),
        (directory(absolute, literal.path.substring(1)), literal.path),
      ]) {
        starts.clear();
        final run = invoke(['cwd'], workingDirectory: address);
        final events = await run.events.toList().timeout(_bound);
        expect(starts, ['probe', 'cwd']);
        expect(events.first, isA<GitSystemProgramOpened>());
        final bytes = events
            .skip(1)
            .take(events.length - 2)
            .cast<GitSystemProgramBytes>();
        expect(bytes.map((e) => e.pipe), everyElement(_out));
        expect(bytes.expand((e) => e.bytes), utf8.encode(expected));
        expect((events.last as GitSystemProgramCompleted).exitCode, 23);
        await released(run);
      }
    });

    Future<void> rejected(
      EnvironmentDirectDirectory address,
      String code, {
      bool probed = false,
    }) async {
      final run = invoke(['cwd'], workingDirectory: address);
      final seen = <GitSystemProgramEvent>[];
      await expectLater(
        run.events.forEach(seen.add).timeout(_bound),
        throwsA(
          _failure(code)
              .having((e) => e.details, 'details', {'environmentId': id.value})
              .having((e) => e.message, 'message', isNot(contains(temp.path))),
        ),
      );
      expect(seen, isEmpty);
      expect(starts, [if (probed) 'probe']);
      await released(run);
    }

    test(
      'invalid selections fail without launch, opening or fallback',
      () async {
        final root = worktree.root.path;
        await File('${home.path}/file').create();
        await Link('$root/alias').create(root);
        await Link('${home.path}/leaf').create(selected.path);
        await prepare();
        await rejected(directory(workspace, 'missing'), 'not_found');
        await rejected(directory(user, 'file'), 'not_directory');
        await rejected(directory(workspace, 'alias'), 'path_alias_unsupported');
        await rejected(
          directory(workspace, 'alias/x'),
          'path_alias_unsupported',
        );
        await rejected(directory(user, 'leaf'), 'path_alias_unsupported');
        await rejected(
          directory(user, 'x', 'private-HOME'),
          environmentPathComponentExcludedCode,
        );
        await rejected(
          directory(absolute, root.substring(1), 'CHECKOUT'),
          environmentPathComponentExcludedCode,
        );
        await rejected(
          directory(workspace, 'missing', 'Missing'),
          environmentPathComponentExcludedCode,
        );
        await rejected(directory(user, 'a' * 256), 'unreadable');
        worktree = WorktreeEnvironment(
          worktree.root,
          gitCheckout: worktree.gitCheckout,
          fileEnvironment: {},
        );
        await rejected(directory(user, ''), 'home_unavailable');
      },
    );

    for (final (change, code) in [
      ('link', 'path_alias_unsupported'),
      ('replacement', 'process_working_directory_changed'),
      ('missing', 'not_found'),
      ('file', 'not_directory'),
    ]) {
      Future<void> changeDirectory() async {
        final moved = await selected.rename('${home.path}/moved');
        switch (change) {
          case 'link':
            await Link(selected.path).create(moved.path);
          case 'replacement':
            await selected.create();
          case 'file':
            await File(selected.path).create();
        }
      }

      test('$change during the fresh probe prevents payload launch', () async {
        await prepare();
        beforeStart = (mode) async {
          if (mode == 'probe') await changeDirectory();
        };
        await rejected(directory(user, 'x'), code, probed: true);
      });

      test('$change while paused fences bytes and completion', () async {
        await prepare(chunk: 1);
        final reader = _Paused(
          invoke(['home-late'], workingDirectory: directory(user, 'x')),
        );
        await reader.ready;
        await changeDirectory();
        await reader.finish(error: code);
        expect(reader.out, 'ready'.codeUnits);
        expect(reader.err, isEmpty);
        expect(starts, ['probe', 'home-late']);
        await released(reader.run);
      });
    }

    test('child creation and sibling edits do not invalidate cwd', () async {
      await prepare(chunk: 1);
      final reader = _Paused(
        invoke(['home-late'], workingDirectory: directory(user, 'x')),
      );
      await reader.ready;
      await File('${selected.path}/child').create();
      await File('${home.path}/sibling').writeAsString('edited');
      expect(reader.run.stop(), EnvironmentSystemProgramStop.accepted);
      await reader.finish();
      expect(reader.out, 'ready\x00suffix'.codeUnits);
      expect(reader.terminal.single.exitCode, 47);
      expect(starts, ['probe', 'home-late']);
      await released(reader.run);
    });

    test('an external cwd does not bypass the live checkout guard', () async {
      await prepare(chunk: 1);
      final reader = _Paused(
        invoke(['home-late'], workingDirectory: directory(user, 'x')),
      );
      await reader.ready;
      await marker.delete();
      await reader.finish(error: 'git_checkout_changed');
      expect(reader.out, 'ready'.codeUnits);
      expect(starts, ['probe', 'home-late']);
      await released(reader.run);
    });

    test(
      'drift after the final byte blocks completion without a pause',
      () async {
        await prepare();
        final run = invoke(['cwd'], workingDirectory: directory(user, 'x'));
        final output = <int>[];
        final expected = utf8.encode(selected.path);
        await expectLater(
          run.events
              .forEach((event) {
                if (event is GitSystemProgramOpened) return;
                output.addAll((event as GitSystemProgramBytes).bytes);
                if (output.length == expected.length) selected.deleteSync();
              })
              .timeout(_bound),
          throwsA(_failure('not_found')),
        );
        expect(output, expected);
        expect(starts, ['probe', 'cwd']);
        await released(run);
      },
    );
  });

  test('rejects bad IDs, NUL, malformed and excess argv before work', () async {
    await prepare();
    for (final args in [
      ['a\x00'],
      ['\ud800'],
      ['\udfff'],
      List.filled(4097, ''),
      ['\u00e9' * 65536],
      ['a' * 131071, ''],
    ]) {
      expect(() => invoke(args), throwsFormatException);
    }
    for (final bad in ['', 'a/b', 'a' * 257]) {
      expect(() => invoke([], expected: bad), throwsFormatException);
    }
    expect(starts, isEmpty);
    expect(checks, 0);
  });

  for (final change in ['id', 'probe exit', 'metadata', 'missing', 'binding']) {
    test('$change prevents execution without substitution', () async {
      await prepare();
      final run = invoke(['late'], expected: change == 'id' ? 'other' : null);
      var code = 'system_program_observation_changed';
      switch (change) {
        case 'probe exit':
          await File('${temp.path}/change').create();
        case 'metadata':
          await installation.setLastModified(DateTime.utc(2001));
        case 'missing':
          await installation.delete();
          code = environmentSystemProgramUnavailableCode;
        case 'binding':
          live = false;
          code = 'environment_not_live';
      }
      await expectLater(
        run.events.drain<void>().timeout(_bound),
        throwsA(_failure(code)),
      );
      expect(starts, change == 'missing' || !live ? isEmpty : ['probe']);
      await released(run);
    });
  }

  test('binding is checked even on a failed native re-probe', () async {
    await prepare();
    beforeStart = (_) async {
      live = false;
      throw ProcessException(installation.path, ['private']);
    };
    final run = invoke(['late']);
    await expectLater(
      run.events.drain<void>().timeout(_bound),
      throwsA(_failure('environment_not_live')),
    );
    expect(starts, ['probe']);
    await released(run);
  });

  test(
    'concurrent exact binary pipes, upstream pause and charged suffix',
    () async {
      await prepare(chunk: 1024);
      final run = invoke(['pressure']);
      final counts = {_out: 0, _err: 0};
      final paused = Completer<void>();
      final done = Completer<void>();
      GitSystemProgramCompleted? completion;
      var retained = 0;
      var reads = 0;
      var resumed = false;
      late final StreamSubscription<GitSystemProgramEvent> subscription;
      subscription = run.events.listen(
        (event) {
          expect(completion, isNull);
          if (event is GitSystemProgramOpened) return;
          if (event is GitSystemProgramCompleted) {
            completion = event;
            return;
          }
          final chunk = event as GitSystemProgramBytes;
          final pipe = chunk.pipe;
          final bytes = chunk.bytes;
          expect(bytes.length, inInclusiveRange(1, 1024));
          expect(bytes.buffer.lengthInBytes, bytes.length);
          _verify(bytes, counts[pipe]!, pipe == _out ? 1 : 2);
          counts[pipe] = counts[pipe]! + bytes.length;
          bytes.fillRange(0, bytes.length, 0);
          if (!paused.isCompleted && run.retainedBytes != 0) {
            subscription.pause();
            retained = run.retainedBytes;
            reads = pipes.first.reads + pipes.last.reads;
            paused.complete();
          } else if (paused.isCompleted && !resumed) {
            resumed = true;
            expect(pipes.first.reads + pipes.last.reads, reads);
          }
        },
        onError: done.completeError,
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      addTearDown(subscription.cancel);
      subscription.pause();
      await _until(() => pipes.length == 2 && pipes.every((p) => p.paused));
      expect(pipes.map((p) => p.reads), [0, 0]);
      subscription.resume();
      await paused.future.timeout(_bound);
      await Future<void>.delayed(Duration.zero);
      expect(pipes.every((p) => p.paused), isTrue);
      expect(supervisor.retainedOutputBytes, retained);
      expect(pipes.first.reads + pipes.last.reads, reads);
      subscription.resume();
      await done.future.timeout(_bound);
      expect(resumed, isTrue);
      expect(counts, {_out: 10 * 1024 * 1024 + 37, _err: 9 * 1024 * 1024 + 19});
      final peak = max(pipes.first.peak, pipes.last.peak);
      expect(peak, inInclusiveRange(retained, _budget));
      print(
        'stdout=${counts[_out]} stderr=${counts[_err]} peak=$peak paused=$retained',
      );
      expect(completion!.exitCode, 23);
      expect(completion!.stop, isNull);
      await released(run);
    },
  );

  test('busy stdout cannot starve stderr or KILL escalation', () async {
    await prepare();
    final run = invoke(['busy']);
    var count = 0;
    var diagnostic = false;
    GitSystemProgramCompleted? terminal;
    await run.events
        .forEach((event) {
          expect(terminal, isNull);
          switch (event) {
            case GitSystemProgramOpened():
              break;
            case GitSystemProgramBytes(pipe: _out, :final bytes):
              expect(bytes.length, inInclusiveRange(1, 32 * 1024));
              count += bytes.length;
            case GitSystemProgramBytes(pipe: _err, :final bytes):
              expect(bytes, [254]);
              diagnostic = true;
              expect(run.stop(), EnvironmentSystemProgramStop.accepted);
            case GitSystemProgramCompleted():
              terminal = event;
          }
        })
        .timeout(_bound);
    expect(count, greaterThanOrEqualTo(65536));
    expect(diagnostic, isTrue);
    expect(terminal!.exitCode, -ProcessSignal.sigkill.signalNumber);
    expect(terminal!.stop, (termSent: true, killSent: true));
    await released(run);
  });

  test(
    'a failed pipe after partial output cannot complete or leak details',
    () async {
      await prepare();
      transform = (pipe) => pipe.transform(
        StreamTransformer.fromHandlers(
          handleData: (bytes, sink) {
            sink.add(bytes);
            sink.addError(FileSystemException('private', installation.path));
          },
        ),
      );
      final run = invoke(['late', 'private']);
      final seen = <GitSystemProgramEvent>[];
      await expectLater(
        run.events.forEach(seen.add).timeout(_bound),
        throwsA(
          _failure('process_output_failed')
              .having((e) => e.details, 'details', {'environmentId': id.value})
              .having((e) => e.message, 'message', isNot(contains('private'))),
        ),
      );
      expect(seen.first, isA<GitSystemProgramOpened>());
      expect(seen.skip(1), isNotEmpty);
      expect(seen.skip(1), everyElement(isA<GitSystemProgramBytes>()));
      await released(run);
    },
  );

  test('a small view cannot hide an oversized backing allocation', () async {
    await prepare(budget: 32);
    transform = (pipe) => pipe.map((bytes) {
      final data = Uint8List(128)..setAll(0, bytes);
      return Uint8List.sublistView(data, 0, bytes.length);
    });
    final run = invoke(['late']);
    await expectLater(
      run.events.drain<void>().timeout(_bound),
      throwsA(_failure('process_output_overflow')),
    );
    await released(run);
  });

  test(
    'paused stops are isolated and preserve actual exit and late diagnostics',
    () async {
      await prepare(chunk: 1);
      final lateRun = _Paused(invoke(['late']));
      await lateRun.ready;
      final lateChild = children.last;
      final resist = _Paused(invoke(['resist']));
      await resist.ready;
      final resistantChild = children.last;
      expect(lateRun.run.stop(), EnvironmentSystemProgramStop.accepted);
      expect(lateRun.run.stop(), EnvironmentSystemProgramStop.duplicate);
      expect(await lateChild.exitCode.timeout(_bound), 47);
      expect(await _alive(resistantChild.pid), isTrue);
      expect(resist.run.stop(), EnvironmentSystemProgramStop.accepted);
      expect(resist.run.stop(), EnvironmentSystemProgramStop.duplicate);
      final killed = -ProcessSignal.sigkill.signalNumber;
      expect(await resistantChild.exitCode.timeout(_bound), killed);
      for (final reader in [lateRun, resist]) {
        expect(reader.out, 'ready'.codeUnits);
        expect(reader.terminal, isEmpty);
        expect(reader.subscription.isPaused, isTrue);
        expect(reader.run.stop(), EnvironmentSystemProgramStop.inactive);
        await reader.finish();
        final result = reader.terminal.single;
        expect(result.exitCode, reader == lateRun ? 47 : killed);
        expect(result.stop!.termSent, isTrue);
        expect(result.stop!.killSent, reader == lateRun ? isNull : isTrue);
        expect(reader.out, 'ready\x00suffix'.codeUnits);
        expect(reader.err, reader == lateRun ? [255, 0, 128, 47] : [0, 254]);
        expect(reader.run.stop(), EnvironmentSystemProgramStop.inactive);
      }
      await released(lateRun.run);
      await released(resist.run);
    },
  );

  test(
    'natural leader exit before drain cleans group but is not a stop',
    () async {
      await prepare(chunk: 1);
      final reader = _Paused(invoke(['natural']));
      await reader.ready;
      final pid = await descendant();
      expect(await children.last.exitCode.timeout(_bound), 23);
      await _until(() async => !await _alive(pid));
      expect(reader.run.stop(), EnvironmentSystemProgramStop.inactive);
      await reader.finish();
      expect(reader.out, 'ready\x00suffix'.codeUnits);
      expect(reader.err, [0, 254]);
      expect(reader.terminal.single.exitCode, 23);
      expect(reader.terminal.single.stop, isNull);
      await released(reader.run);
    },
  );

  for (final action in ['cancel', 'timeout', 'shutdown']) {
    test('$action reclaims paused work without more demand', () async {
      await prepare(
        chunk: 1,
        deadline: Duration(seconds: action == 'timeout' ? 2 : 30),
      );
      final timers = <Timer>[];
      final activeTimers = timers.where((timer) => timer.isActive);
      final producer = Zone.current.fork(
        specification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            timers.add(timer);
            return timer;
          },
        ),
      );
      final reader = producer.run(() => _Paused(invoke(['tree'])));
      await reader.ready;
      final stderrBytes = reader.err.length;
      final pid = await descendant();
      expect(await _alive(pid), isTrue);
      expect(pipes.every((p) => p.paused), isTrue);
      expect(activeTimers, isNotEmpty);
      if (action == 'cancel') {
        await producer.run(reader.subscription.cancel).timeout(_bound);
      }
      if (action == 'shutdown') {
        await producer.run(supervisor.close).timeout(_bound);
      }
      await released(reader.run);
      await _until(() async => !await _alive(pid));
      // Native release can precede the failure path's final validation.
      // Wait outside the captured zone, without giving the stream demand.
      await _until(() => activeTimers.isEmpty);
      expect(activeTimers, isEmpty);
      expect(reader.terminal, isEmpty);
      expect(reader.done.isCompleted, isFalse);
      expect(reader.errors, isEmpty);
      if (action != 'cancel') {
        expect(reader.subscription.isPaused, isTrue);
        await reader.finish(
          error: action == 'timeout'
              ? 'process_timed_out'
              : 'process_provider_closed',
        );
        final failure = reader.errors.single as EnvironmentFailure;
        expect(failure.details['cleanupIncomplete'], isNot(true));
      }
      expect(reader.out, 'ready'.codeUnits);
      expect(reader.err, hasLength(stderrBytes));
    });
  }

  for (final (change, code) in [
    ('binding', 'environment_not_live'),
    ('checkout', 'git_checkout_changed'),
    ('installation', 'system_program_changed'),
  ]) {
    test('$change invalidation fences the paused suffix', () async {
      await prepare(chunk: 1);
      final reader = _Paused(invoke(['late']));
      await reader.ready;
      switch (change) {
        case 'binding':
          live = false;
        case 'checkout':
          await marker.delete();
        case 'installation':
          await installation.setLastModified(DateTime.utc(2001));
      }
      await reader.finish(error: code);
      expect(reader.out, 'ready'.codeUnits);
      expect(reader.err, isEmpty);
      await released(reader.run);
    });
  }

  test('installation drift after the final byte blocks completion', () async {
    await prepare(instrument: false);
    final run = invoke(['natural']);
    var received = 0;
    await expectLater(
      run.events
          .forEach((event) {
            if (event is GitSystemProgramOpened) return;
            received += (event as GitSystemProgramBytes).bytes.length;
            if (received == 14) {
              installation.setLastModifiedSync(DateTime.utc(2001));
            }
          })
          .timeout(_bound),
      throwsA(_failure('system_program_changed')),
    );
    expect(received, 14);
    final pid = await descendant();
    await _until(() async => !await _alive(pid));
    await released(run);
  });

  for (final phase in ['probe', 'late']) {
    test('cancellation retains a delayed $phase native start', () async {
      await prepare();
      final entered = Completer<void>();
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      beforeStart = (mode) async {
        if (mode != phase) return;
        entered.complete();
        await gate.future;
      };
      final run = invoke(['late']);
      final subscription = run.events.listen(
        (_) => fail('Unexpected publication'),
      )..pause();
      await entered.future.timeout(_bound);
      expect(run.stop(), EnvironmentSystemProgramStop.inactive);
      await subscription.cancel().timeout(_bound);
      expect(supervisor.activeExecutionCount, greaterThan(0));
      gate.complete();
      await released(run);
      expect(starts, phase == 'probe' ? ['probe'] : ['probe', 'late']);
      expect(children.length, starts.length);
    });
  }
}

void _verify(List<int> chunk, int offset, int fd) {
  const prefix = [0xef, 0xbb, 0xbf, 0, 0xff, 0x80];
  for (final byte in chunk) {
    final expected = offset < prefix.length
        ? prefix[offset]
        : ((offset * 17 + fd) ^ (offset >> 9) ^ (offset >> 17)) & 255;
    if (byte != expected) fail('Mismatch on pipe $fd at $offset.');
    offset++;
  }
}

TypeMatcher<EnvironmentFailure> _failure(String code) =>
    isA<EnvironmentFailure>().having((e) => e.code, 'code', code);

Future<void> _until(FutureOr<bool> Function() condition) async {
  final watch = Stopwatch()..start();
  while (!await condition()) {
    if (watch.elapsed >= _bound) fail('Condition did not settle.');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<bool> _alive(int pid) async {
  try {
    final stat = await File('/proc/$pid/stat').readAsString();
    return stat[stat.lastIndexOf(')') + 2] != 'Z';
  } on FileSystemException {
    return false;
  }
}

final class _CreditRun {
  _CreditRun(Stream<EnvironmentSystemProgramEvent> events)
    : _reader = StreamIterator(events) {
    addTearDown(cancel);
  }

  final StreamIterator<EnvironmentSystemProgramEvent> _reader;
  late final String handle;
  final out = <int>[];
  final err = <int>[];

  Future<void> cancel() => _reader.cancel().timeout(_bound);
  Future<void> eof() async =>
      expect(await _reader.moveNext().timeout(_bound), isFalse);

  Future<EnvironmentSystemProgramEvent> next() async {
    expect(await _reader.moveNext().timeout(_bound), isTrue);
    return _reader.current;
  }

  void _append(EnvironmentSystemProgramEvent event) {
    (event.stream == _out ? out : err).addAll(
      decodeEnvironmentProcessBytes(event.bytesBase64!, maximumBytes: 1),
    );
  }

  Future<_CreditRun> pauseAfterPrefix() async {
    handle = (await next()).handle!;
    while (out.length < 5) {
      _append(await next());
    }
    expect(out, 'ready'.codeUnits);
    return this;
  }

  Future<EnvironmentSystemProgramEvent> finish() async {
    while (true) {
      final event = await next();
      if (event.exitCode != null) {
        await eof();
        expect(out, 'ready\x00suffix'.codeUnits);
        return event;
      }
      _append(event);
    }
  }

  Future<void> finishLate() async {
    expect(err, isEmpty);
    final end = await finish();
    expect(err, [255, 0, 128, 47]);
    expect(end.exitCode, 47);
    expect(end.stop!.initialAccepted, isTrue);
    expect(end.stop!.escalationAccepted, isNull);
  }
}

final class _Paused {
  _Paused(this.run) {
    subscription = run.events.listen(
      (event) {
        expect(terminal, isEmpty);
        switch (event) {
          case GitSystemProgramOpened():
            break;
          case GitSystemProgramBytes(:final pipe, :final bytes):
            (pipe == _out ? out : err).addAll(bytes);
            if (out.length == 5 && !_ready.isCompleted) {
              subscription.pause();
              _ready.complete();
            }
          case GitSystemProgramCompleted():
            terminal.add(event);
        }
      },
      onError: errors.add,
      onDone: done.complete,
    );
    addTearDown(subscription.cancel);
  }

  final GitSystemProgramInvocation run;
  final _ready = Completer<void>();
  final done = Completer<void>();
  final terminal = <GitSystemProgramCompleted>[];
  final errors = <Object>[];
  final out = <int>[];
  final err = <int>[];
  late final StreamSubscription<GitSystemProgramEvent> subscription;

  Future<void> get ready => _ready.future.timeout(_bound);

  Future<void> finish({String? error}) async {
    subscription.resume();
    await done.future.timeout(_bound);
    if (error == null) {
      expect(errors, isEmpty);
    } else {
      expect(errors.single, _failure(error));
      expect(terminal, isEmpty);
    }
  }
}

// Observe actual Process subscriptions, not a proxy controller's queue.
final class _Pipe extends StreamView<List<int>> {
  _Pipe(super.stream);
  _Subscription? subscription;
  bool get paused => subscription?.isPaused ?? false;
  int reads = 0;
  int peak = 0;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return subscription = _Subscription(
      super.listen(
        (bytes) {
          reads++;
          peak = max(
            peak,
            bytes is Uint8List ? bytes.buffer.lengthInBytes : bytes.length,
          );
          onData?.call(bytes);
        },
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      ),
    );
  }
}

final class _Subscription implements StreamSubscription<List<int>> {
  _Subscription(this.native);
  final StreamSubscription<List<int>> native;
  bool cancelled = false;
  @override
  Future<void> cancel() async {
    await native.cancel();
    cancelled = true;
  }

  @override
  bool get isPaused => native.isPaused;
  @override
  void pause([Future<void>? resumeSignal]) => native.pause(resumeSignal);
  @override
  void resume() => native.resume();
  @override
  void onData(void Function(List<int>)? handleData) =>
      native.onData(handleData);
  @override
  void onError(Function? handleError) => native.onError(handleError);
  @override
  void onDone(void Function()? handleDone) => native.onDone(handleDone);
  @override
  Future<E> asFuture<E>([E? futureValue]) => native.asFuture(futureValue);
}

final class _ProcessView implements Process {
  _ProcessView(this.process, this.stdout, this.stderr);
  final Process process;
  @override
  final Stream<List<int>> stdout;
  @override
  final Stream<List<int>> stderr;
  @override
  IOSink get stdin => process.stdin;
  @override
  Future<int> get exitCode => process.exitCode;
  @override
  int get pid => process.pid;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      process.kill(signal);
}
