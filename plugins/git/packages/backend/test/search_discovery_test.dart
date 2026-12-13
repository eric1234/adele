import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:git_backend/src/foreground_process.dart';
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('search-one');
  final other = EnvironmentId('search-two');
  final unavailable = _failure(environmentSearchUnavailableCode);
  final stale = _failure(environmentSearchProfileChangedCode);
  String? helperPath;
  late Directory temp;
  late Directory repository;
  late Directory checkout;
  late WorktreeEnvironment environment;
  late Directory installation;
  late File rg;
  late File marker;
  late File started;
  late File hold;
  late File mode;
  late GitWorktreeEnvironmentProvider provider;

  GitWorktreeEnvironmentProvider createProvider(List<String> directories) {
    final instance = GitWorktreeEnvironmentProvider(
      ptyHelperPath: helperPath,
      searchInstallationDirectories: directories,
    );
    instance.liveObjects.bind(id, environment);
    addTearDown(instance.close);
    return instance;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('adele-search-');
    addTearDown(() => temp.delete(recursive: true));
    repository = await Directory('${temp.path}/repository').create();
    checkout = await Directory('${repository.path}/task').create();
    final root = await Directory('${checkout.path}/nested').create();
    final gitDirectory = await Directory(
      '${repository.path}/metadata',
    ).create();
    final contents = 'gitdir: ${gitDirectory.path}\n';
    marker = await File('${checkout.path}/.git').writeAsString(contents);
    environment = WorktreeEnvironment(
      root,
      projectRepositoryRoot: repository,
      gitCheckout: (
        root: checkout,
        gitDirectory: gitDirectory,
        marker: contents,
      ),
    );
    installation = await Directory('${temp.path}/installed').create();
    rg = File('${installation.path}/rg');
    started = File('${temp.path}/started');
    hold = File('${temp.path}/hold');
    mode = File('${temp.path}/mode');
    provider = createProvider([installation.path]);
  });

  if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
    test('unsupported supervision platform is unavailable', () async {
      await expectLater(provider.describeSearch(id), throwsA(unavailable));
    });
    return;
  }

  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('adele-search-helper-');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${await dir.resolveSymbolicLinks()}/helper';
    final result = await Process.run('cc', [
      'native/git_pty_helper.c',
      '-o',
      path,
      '-lutil',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    helperPath = path;
  });

  Future<void> install() async {
    final result = await Process.run('cc', [
      '-DFIXTURE="${temp.path}"',
      '-DROOT="${environment.root.path}"',
      'test/fixtures/search_probe.c',
      '-o',
      rg.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  File rootFile(String name) => File('${environment.root.path}/$name');

  EnvironmentContentSearchRequest query(
    EnvironmentSearchProfile profile, {
    bool includeIgnored = false,
    String scope = '',
  }) => EnvironmentContentSearchRequest(
    expectedProfileId: profile.profileId,
    pattern: '--version',
    includeIgnored: includeIgnored,
    relativePath: scope,
  );

  EnvironmentFileDiscoveryRequest request(
    EnvironmentSearchProfile profile, {
    bool includeIgnored = false,
  }) => EnvironmentFileDiscoveryRequest(
    expectedProfileId: profile.profileId,
    pattern: '**',
    includeIgnored: includeIgnored,
  );

  Future<int> waitForStart(File signal) async {
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 2)) {
      if (await signal.exists()) {
        final text = await signal.readAsString();
        if (text.endsWith('\n')) return int.parse(text.trim());
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('No process reported its PID in ${signal.path}.');
  }

  test(
    're-probes a direct installation with fixed argv, cwd and environment',
    () async {
      await expectLater(provider.describeSearch(id), throwsA(unavailable));
      await install();
      await provider.readDirectory(id, '');
      expect(await started.exists(), isFalse);
      final first = await provider.describeSearch(id);
      expect(first.engine, 'ripgrep');
      expect(first.version, '14.1.0');
      expect(first.profileId, isNot(contains(temp.path)));
      expect((await provider.describeSearch(id)).profileId, first.profileId);
      await mode.writeAsString('v');
      final next = await provider.describeSearch(id);
      expect(next.version, '15.0.0');
      expect(next.profileId, isNot(first.profileId));
      await rg.delete();
      await expectLater(provider.describeSearch(id), throwsA(unavailable));
    },
  );

  test('IDs do not cross Environments or provider generations', () async {
    await install();
    await expectLater(
      provider.describeSearch(other),
      throwsA(_failure('environment_not_live')),
    );
    expect(await started.exists(), isFalse);
    provider.liveObjects.bind(other, environment);
    final first = await provider.describeSearch(id);
    expect(
      (await provider.describeSearch(other)).profileId,
      isNot(first.profileId),
    );
    await expectLater(
      provider.discoverFiles(other, request(first)).single,
      throwsA(stale),
    );
    await expectLater(
      provider.searchContent(other, query(first)).single,
      throwsA(stale),
    );
    await provider.close();
    final replacement = createProvider([installation.path]);
    expect(
      (await replacement.describeSearch(id)).profileId,
      isNot(first.profileId),
    );
    await expectLater(
      replacement.discoverFiles(id, request(first)).single,
      throwsA(stale),
    );
    await expectLater(
      replacement.searchContent(id, query(first)).single,
      throwsA(stale),
    );
    expect(await rootFile('started').exists(), isFalse);
    await expectLater(
      provider.describeSearch(id),
      throwsA(_failure('environment_provider_closed')),
    );
  });

  test(
    'excludes empty, relative, Project, Task and aliased candidates',
    () async {
      await install();
      final root = environment.root;
      final relative = await Directory('${root.path}/bin').create();
      for (final directory in [root, relative, checkout, repository]) {
        await rg.copy('${directory.path}/rg');
      }
      final alias = await Link('${temp.path}/alias').create(relative.path);
      await rg.delete();
      await Link(rg.path).create('${root.path}/rg');
      final untrusted = createProvider([
        '',
        '.',
        'bin',
        root.path,
        checkout.path,
        repository.path,
        alias.path,
        installation.path,
      ]);
      await expectLater(untrusted.describeSearch(id), throwsA(unavailable));
      expect(await started.exists(), isFalse);
    },
  );

  test(
    'even identical helper bytes under the Project or an alias are unavailable',
    () async {
      await install();
      final copy = await File(helperPath!).copy('${repository.path}/helper');
      final alias = await Link('${temp.path}/helper').create(helperPath!);
      for (final path in [null, copy.path, alias.path]) {
        final local = GitWorktreeEnvironmentProvider(
          ptyHelperPath: path,
          searchInstallationDirectories: [installation.path],
        );
        addTearDown(local.close);
        local.liveObjects.bind(id, environment);
        await expectLater(local.describeSearch(id), throwsA(unavailable));
        await local.readDirectory(id, '');
      }
      expect(await started.exists(), isFalse);
    },
  );

  test(
    'unsupported helper or Landlock probe is optional without fallback',
    () async {
      await install();
      for (final exit in [64, 120]) {
        final supervisor = GitBufferedProcessSupervisor(
          searchHelper: helperPath,
          searchInstallationDirectories: [installation.path],
          startProcess:
              (
                launcher,
                args, {
                required workingDirectory,
                required environment,
              }) => Process.start(launcher, [
                '--',
                '/bin/sh',
                '-c',
                'exit $exit',
              ]),
        );
        addTearDown(supervisor.close);
        await expectLater(
          supervisor.describeSearch(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
          ),
          throwsA(unavailable),
        );
      }
      expect(await started.exists(), isFalse);
    },
  );

  test('non-executable files and script wrappers are not launched', () async {
    await rg.writeAsString('#!/bin/sh\ntouch "${started.path}"\n');
    await expectLater(provider.describeSearch(id), throwsA(unavailable));
    expect((await Process.run('chmod', ['+x', rg.path])).exitCode, 0);
    await expectLater(provider.describeSearch(id), throwsA(unavailable));
    expect(await started.exists(), isFalse);
  });

  test('incompatibility is distinct from an unexpected probe exit', () async {
    await install();
    for (final action in ['i', 'b', 'u']) {
      await mode.writeAsString(action);
      await expectLater(provider.describeSearch(id), throwsA(unavailable));
    }
    for (final (action, exitCode) in [('x', 2), ('f', 127)]) {
      await mode.writeAsString(action);
      await expectLater(
        provider.describeSearch(id),
        throwsA(
          _failure(
            'search_probe_failed',
          ).having((error) => error.details['exitCode'], 'exitCode', exitCode),
        ),
      );
    }
  });

  test('both probe pipes fail on overflow', () async {
    await install();
    for (final (action, pipe) in [('o', 'stdout'), ('e', 'stderr')]) {
      await mode.writeAsString(action);
      await expectLater(
        provider.describeSearch(id),
        throwsA(
          _failure(
            'process_output_overflow',
          ).having((error) => error.details['stream'], 'pipe', pipe),
        ),
      );
    }
  });

  test('rejects an invalid live checkout before starting', () async {
    await install();
    await marker.delete();
    await expectLater(
      provider.describeSearch(id),
      throwsA(_failure('git_checkout_changed')),
    );
    expect(await started.exists(), isFalse);
  });

  Future<String> invalidate(String invalidation) async {
    switch (invalidation) {
      case 'checkout':
        await marker.writeAsString('gitdir: /elsewhere\n');
        return 'git_checkout_changed';
      case 'rebind':
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(
          id,
          WorktreeEnvironment(
            environment.root,
            projectRepositoryRoot: repository,
            gitCheckout: environment.gitCheckout,
          ),
        );
        return 'environment_not_live';
      default:
        await rg.delete();
        return 'search_installation_changed';
    }
  }

  const invalidations = ['checkout', 'rebind', 'installation'];
  for (final invalidation in invalidations) {
    for (final incompatible in [false, true]) {
      test(
        'fences $invalidation during probe (incompatible: $incompatible)',
        () async {
          await install();
          await hold.create();
          if (incompatible) await mode.writeAsString('i');
          final discovery = provider.describeSearch(id);
          await waitForStart(started);
          final code = await invalidate(invalidation);
          final rejected = expectLater(discovery, throwsA(_failure(code)));
          await hold.delete();
          await rejected;
        },
      );
    }
  }

  for (final close in [false, true]) {
    test(
      '${close ? 'shutdown' : 'timeout'} kills and reaps the probe',
      () async {
        await install();
        await hold.create();
        final rejected = expectLater(
          provider.describeSearch(id),
          throwsA(
            _failure(
              close ? 'environment_provider_closed' : 'process_timed_out',
            ),
          ),
        );
        final pid = await waitForStart(started);
        if (close) await provider.close();
        await rejected.timeout(const Duration(seconds: 5));
        expect(await Directory('/proc/$pid').exists(), isFalse);
      },
    );
  }

  Future<List<String>> holdMatches(int count) async {
    final paths = [for (var i = 0; i < count; i++) 'file-$i'];
    for (final path in paths) {
      await rootFile(path).create();
    }
    await rootFile('files').writeAsString('${paths.join('\x00')}\x00');
    await rootFile('hold').create();
    return paths;
  }

  Future<void> holdContent(int count) async {
    await rootFile('ok').writeAsString(_content(count, complete: false));
    await rootFile('content').writeAsString(_content(count, complete: false));
    await rootFile('hold').create();
  }

  for (final content in [false, true]) {
    final operation = content ? 'content search' : 'enumeration';
    Stream<Object> execute(
      GitBufferedProcessSupervisor supervisor,
      EnvironmentSearchProfile profile,
    ) => content
        ? supervisor.searchContent(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
            request: query(profile, scope: 'ok'),
          )
        : supervisor.discoverFiles(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
            request: request(profile),
          );

    test(
      'the deadline kills and reaps $operation held at 100 matches',
      () async {
        await install();
        final supervisor = GitBufferedProcessSupervisor(
          searchDeadline: const Duration(seconds: 1),
          searchHelper: helperPath,
          searchInstallationDirectories: [installation.path],
        );
        addTearDown(supervisor.close);
        final profile = await supervisor.describeSearch(
          environmentId: id,
          environment: environment,
          requireBinding: () => 1,
        );
        if (content) {
          await holdContent(100);
        } else {
          await holdMatches(100);
        }
        final rejected = expectLater(
          execute(supervisor, profile).single,
          throwsA(_failure('process_timed_out')),
        );
        final pid = await waitForStart(rootFile('started'));
        await rejected.timeout(const Duration(seconds: 5));
        expect(await Directory('/proc/$pid').exists(), isFalse);
        expect(supervisor.activeExecutionCount, 0);
      },
    );

    test('cancellation retains ownership of a late $operation start', () async {
      await install();
      await rootFile(content ? 'content' : 'files').create();
      if (content) await rootFile('ok').create();
      await rootFile('hold').create();
      final pending = Completer<Process>();
      final release = Completer<void>();
      final supervisor = GitBufferedProcessSupervisor(
        searchHelper: helperPath,
        searchInstallationDirectories: [installation.path],
        startProcess:
            (
              launcher,
              argv, {
              required workingDirectory,
              required environment,
            }) async {
              final process = await Process.start(
                launcher,
                argv,
                workingDirectory: workingDirectory,
                environment: environment,
                includeParentEnvironment: false,
              );
              if (argv.contains(content ? 'content' : 'files')) {
                pending.complete(process);
                await release.future;
              }
              return process;
            },
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await supervisor.close();
      });
      final profile = await supervisor.describeSearch(
        environmentId: id,
        environment: environment,
        requireBinding: () => 1,
      );
      final subscription = execute(
        supervisor,
        profile,
      ).listen((_) => fail('Late result'));
      final process = await pending.future;
      final cancelling = subscription.cancel();
      expect(supervisor.activeExecutionCount, 1);
      release.complete();
      await cancelling;
      expect(await process.exitCode, isNegative);
      expect(supervisor.activeExecutionCount, 0);
    });
  }

  group('content search', () {
    late EnvironmentSearchProfile profile;
    late File records;
    late File action;
    late File searching;
    setUp(() async {
      await install();
      profile = await provider.describeSearch(id);
      records = await rootFile('content').writeAsString(_content(1));
      await rootFile('ok').writeAsString(_content(1));
      action = rootFile('mode');
      searching = rootFile('started');
    });

    Future<EnvironmentContentSearchResult> search({
      bool all = false,
      String scope = '',
    }) => provider
        .searchContent(id, query(profile, includeIgnored: all, scope: scope))
        .single;

    test('fences new sibling reads and rejects out-of-scope records', () async {
      for (final all in [true, false]) {
        expect((await search(scope: 'ok', all: all)).matches.single.path, 'ok');
      }
      String at(String path) => _content(1)
          .replaceAll('./ok', './$path')
          .replaceAll('b2s=', base64.encode(utf8.encode(path)));
      await rootFile('ok').writeAsString(at('ok/child'));
      await expectLater(
        search(scope: 'ok'),
        throwsA(_failure('search_invalid_output')),
      );
      await rootFile('ok').delete();
      await rootFile('ok/records').create(recursive: true);
      await rootFile('ok/records').writeAsString(at('ok-other/file'));
      await expectLater(
        search(scope: 'ok'),
        throwsA(_failure('search_invalid_output')),
      );
    });

    test('rechecks the direct scope even with no matching paths', () async {
      await rootFile('ok').writeAsString(_content(0));
      await rootFile('empty').create();
      final pause = await rootFile('hold').create();
      final result = search(scope: 'ok');
      await waitForStart(rootFile('ready'));
      await rootFile('ok').delete();
      await Link(rootFile('ok').path).create('content');
      final rejected = expectLater(
        result,
        throwsA(_failure('path_alias_unsupported')),
      );
      await pause.delete();
      await rejected;
    });

    test('generated cancellation owns native scope preparation', () async {
      final path = '${temp.path}/preparing-helper';
      final built = await Process.run('cc', [
        'native/git_pty_helper.c',
        'test/fixtures/search_scope_hold.c',
        '-Wl,--wrap=fdopendir',
        '-o',
        path,
        '-lutil',
      ]);
      expect(built.exitCode, 0, reason: '${built.stderr}');
      final local = GitWorktreeEnvironmentProvider(
        ptyHelperPath: path,
        searchInstallationDirectories: [installation.path],
      );
      addTearDown(local.close);
      local.liveObjects.bind(id, environment);
      final current = await local.describeSearch(id);
      final dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(local),
      );
      addTearDown(dispatcher.close);
      final frames = <String>[];
      Future<void> send(
        String kind, [
        Map<String, Object?> fields = const {},
      ]) => dispatcher.handle({
        'kind': kind,
        'requestId': 1,
        ...fields,
      }, (frame) => frames.add(frame['kind']! as String));
      await send('streamOpen', {
        'method': 'environment.searchContent',
        'payload': {
          'environmentId': id.value,
          'expectedProfileId': current.profileId,
          'pattern': '--version',
          'includeIgnored': true,
          'relativePath': 'ok',
        },
      });
      await send('streamCredit', {'credit': 1});
      final pid = await waitForStart(rootFile('preparing'));
      await send('streamCancel');
      expect(frames, ['streamCancelled']);
      expect(await Directory('/proc/$pid').exists(), isFalse);
      expect(await searching.exists(), isFalse);
    });

    test(
      'split records, encoded bytes, fixed argv and confined reads',
      () async {
        await action.writeAsString('s');
        expect((await search()).matches.single.snippet, 'é--version');
        final external = await File(
          '${temp.path}/secret',
        ).writeAsString('outside');
        await Link(rootFile('outside').path).create(external.path);
        await action.writeAsString('l');
        await rootFile('content-all').writeAsString(_content(2));
        expect((await search(all: true)).matches.last.lineNumber, 2);
        expect((await search()).matches.single.path, 'ok');
      },
    );

    test(
      'rejects incomplete, inconsistent and malformed JSON events',
      () async {
        final valid = _content(1);
        final [begin, match, end, summary, _] = valid.split('\n');
        for (final bad in [
          '',
          '{oops}\n',
          '{}\n',
          valid.trimRight(),
          '$valid{',
          '$valid$summary\n',
          '$begin\n$end\n$summary\n',
          '$match\n$end\n$summary\n',
          '$begin\n$match\n$summary\n',
          '$begin\n$match\n$end\n',
          '$begin\n$match\n$match\n$end\n$summary\n',
          valid.replaceFirst('begin', 'unknown'),
          valid.replaceFirst('./ok', '/ok'),
          valid.replaceFirst('./ok', './../ok'),
          valid.replaceFirst('./ok', './.GiT/x'),
          valid.replaceFirst('./ok', './other'),
          valid.replaceFirst('./ok', r'\ud800'),
          valid.replaceFirst('b2s=', '/w=='),
          valid.replaceFirst('b2s=', '%%%'),
          valid.replaceFirst('"line_number":1', '"line_number":0'),
          valid.replaceFirst('"start":2', '"start":-1'),
          valid.replaceFirst('"end":11', '"end":12'),
          valid.replaceFirst('"matched_lines":1', '"matched_lines":0'),
          valid.replaceFirst('--version', '--invalid'),
        ]) {
          expect(bad, isNot(valid));
          await records.writeAsString(bad);
          await expectLater(
            search(),
            throwsA(_failure('search_invalid_output')),
            reason: bad,
          );
        }
      },
    );

    test('limits each encoded event and diagnostics, not the stream', () async {
      await records.writeAsString('x' * (2 * 1024 * 1024 + 1));
      await expectLater(search(), throwsA(_failure('search_record_overflow')));
      await records.writeAsString(_content(1));
      await action.writeAsString('e');
      await expectLater(search(), throwsA(_failure('process_output_overflow')));
    });

    test(
      'diagnostics and inconsistent exit codes invalidate results',
      () async {
        for (final mode in ['d', '1', '2']) {
          await action.writeAsString(mode);
          await expectLater(
            search(),
            throwsA(_failure('search_traversal_failed')),
          );
        }
        await records.writeAsString(_content(0));
        await action.delete();
        await expectLater(
          search(),
          throwsA(_failure('search_traversal_failed')),
        );
        await action.writeAsString('1');
        expect((await search()).matches, isEmpty);
      },
    );

    test(
      'rejects stale bindings and replaced or missing installations',
      () async {
        await mode.writeAsString('v');
        await expectLater(search(scope: 'ok'), throwsA(stale));
        await mode.delete();
        await invalidate('rebind');
        await expectLater(search(scope: 'ok'), throwsA(stale));
        profile = await provider.describeSearch(id);
        await rg.delete();
        await expectLater(search(), throwsA(unavailable));
        expect(await searching.exists(), isFalse);
      },
    );

    test('helper identity is checked on re-probe', () async {
      final copy = await File(helperPath!).copy('${temp.path}/helper');
      final local = GitWorktreeEnvironmentProvider(
        ptyHelperPath: copy.path,
        searchInstallationDirectories: [installation.path],
      );
      addTearDown(local.close);
      local.liveObjects.bind(id, environment);
      final current = query(await local.describeSearch(id), scope: 'ok');
      await copy.writeAsBytes([0], mode: FileMode.append);
      await expectLater(
        local.searchContent(id, current).single,
        throwsA(stale),
      );
      await copy.delete();
      await expectLater(
        local.searchContent(id, current).single,
        throwsA(unavailable),
      );
    });

    for (final invalidation in invalidations) {
      test('no late publication after $invalidation', () async {
        final pause = await rootFile('hold').create();
        final result = search(scope: 'ok');
        await waitForStart(searching);
        final code = await invalidate(invalidation);
        final rejected = expectLater(result, throwsA(_failure(code)));
        await pause.delete();
        await rejected;
      });
    }

    test('shutdown reaps a held search instead of publishing', () async {
      await rootFile('hold').create();
      final rejected = expectLater(
        search(scope: 'ok'),
        throwsA(_failure('process_provider_closed')),
      );
      final pid = await waitForStart(searching);
      await provider.close();
      await rejected;
      expect(await Directory('/proc/$pid').exists(), isFalse);
    });

    test('match 101 permits a stop only after cleanup', () async {
      await holdContent(101);
      final result = await search().timeout(const Duration(seconds: 5));
      final pid = await waitForStart(searching);
      expect(await Directory('/proc/$pid').exists(), isFalse);
      expect(result.matches, hasLength(100));
      expect(result.truncated, isTrue);
    });
  });

  group('file discovery', () {
    late EnvironmentSearchProfile profile;
    late File records;
    late File action;
    late File enumerating;
    late File pause;

    setUp(() async {
      await install();
      profile = await provider.describeSearch(id);
      records = await rootFile('files').writeAsString('ok\x00');
      await rootFile('ok').create();
      action = rootFile('mode');
      enumerating = rootFile('started');
      pause = rootFile('hold');
    });

    Future<EnvironmentFileDiscoveryResult> discover({
      bool includeIgnored = false,
    }) => provider
        .discoverFiles(id, request(profile, includeIgnored: includeIgnored))
        .single;

    test(
      'generated stream cancellation reaps a held native enumeration',
      () async {
        await pause.create();
        final dispatcher = EnvironmentProviderServiceDispatcher(
          EnvironmentProviderServiceAdapter(provider),
        );
        addTearDown(dispatcher.close);
        final frames = <String>[];
        Future<void> send(
          String kind, [
          Map<String, Object?> args = const {},
        ]) => dispatcher.handle({
          'kind': kind,
          'requestId': 1,
          ...args,
        }, (frame) => frames.add(frame['kind']! as String));
        await send('streamOpen', {
          'method': 'environment.discoverFiles',
          'payload': {
            'environmentId': id.value,
            'expectedProfileId': profile.profileId,
            'pattern': '**',
            'includeIgnored': false,
          },
        });
        await send('streamCredit', {'credit': 1});
        final pid = await waitForStart(enumerating);
        await send('streamCancel');
        expect(frames, ['streamCancelled']);
        expect(await Directory('/proc/$pid').exists(), isFalse);
      },
    );

    test('invalid globs never start enumeration', () async {
      for (final pattern in ['[', '{,src/}*.dart']) {
        await expectLater(
          provider
              .discoverFiles(
                id,
                EnvironmentFileDiscoveryRequest(
                  expectedProfileId: profile.profileId,
                  pattern: pattern,
                ),
              )
              .single,
          throwsA(_failure('search_invalid_pattern')),
        );
      }
      expect(await enumerating.exists(), isFalse);
    });

    test(
      'uses fixed argv, root cwd and environment for files and all',
      () async {
        await rootFile('ignored').create();
        await rootFile('all').writeAsString('ok\x00ignored\x00');
        expect((await discover()).paths, ['ok']);
        expect((await discover(includeIgnored: true)).paths, ['ignored', 'ok']);
      },
    );

    test('rejects a changed checkout before re-probing', () async {
      await started.delete();
      await marker.delete();
      await expectLater(discover(), throwsA(_failure('git_checkout_changed')));
      expect(await started.exists(), isFalse);
      expect(await enumerating.exists(), isFalse);
    });

    test('rejects a stale profile after a same-root rebind', () async {
      await invalidate('rebind');
      await expectLater(discover(), throwsA(stale));
      expect(await enumerating.exists(), isFalse);
    });

    test(
      'retirement invalidates even an identical instance rebound later',
      () async {
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, environment);
        await expectLater(discover(), throwsA(stale));
        expect(await enumerating.exists(), isFalse);
      },
    );

    test('re-probes changed, incompatible and removed installations', () async {
      await mode.writeAsString('v');
      await expectLater(discover(), throwsA(stale));
      await mode.writeAsString('i');
      await expectLater(discover(), throwsA(unavailable));
      await mode.delete();
      await rg.delete();
      await expectLater(discover(), throwsA(unavailable));
      expect(await enumerating.exists(), isFalse);
    });

    test('rejects a changed executable even with the same banner', () async {
      await rg.writeAsBytes([0], mode: FileMode.append);
      await expectLater(discover(), throwsA(stale));
      expect(await enumerating.exists(), isFalse);
    });

    for (final invalidation in invalidations) {
      test('fences $invalidation during enumeration', () async {
        await pause.create();
        final result = discover();
        final pid = await waitForStart(enumerating);
        final code = await invalidate(invalidation);
        final rejected = expectLater(result, throwsA(_failure(code)));
        await pause.delete();
        await rejected;
        expect(await Directory('/proc/$pid').exists(), isFalse);
      });
    }

    test('provider shutdown kills and reaps a held enumeration', () async {
      await pause.create();
      final rejected = expectLater(
        discover(),
        throwsA(_failure('process_provider_closed')),
      );
      final pid = await waitForStart(enumerating);
      await provider.close();
      expect(await Directory('/proc/$pid').exists(), isFalse);
      await rejected;
      await expectLater(
        discover(),
        throwsA(_failure('environment_provider_closed')),
      );
    });

    test(
      'reassembles split UTF-8 records and preserves a leading BOM',
      () async {
        const name = '\ufeffline\nbreak';
        await rootFile(name).create();
        await records.writeAsString('$name\x00ok\x00');
        await action.writeAsString('s');
        final result = await discover();
        expect(result.paths, ['ok', name]);
        expect(result.coverage, EnvironmentFileDiscoveryCoverage.complete);
      },
    );

    test(
      'rejects malformed UTF-8, bad paths, duplicates and missing NUL',
      () async {
        final invalid = throwsA(_failure('search_invalid_output'));
        await records.writeAsBytes([0xc3, 0x28, 0]);
        await expectLater(discover(), invalid);
        for (final record in [
          '\x00',
          '/absolute\x00',
          '../escape\x00',
          './ok\x00',
          'dir//file\x00',
          'dir/.GiT/config\x00',
          'ok\x00ok\x00',
          'ok\x00unterminated',
        ]) {
          await records.writeAsString(record);
          await expectLater(discover(), invalid, reason: record);
        }
      },
    );

    test('bounds individual paths and the diagnostic pipe', () async {
      await records.writeAsString(
        'x' * (environmentDiscoveryPathByteLimit + 1),
      );
      await expectLater(discover(), throwsA(_failure('search_path_overflow')));
      await records.writeAsString('ok\x00');
      await action.writeAsString('e');
      await expectLater(
        discover(),
        throwsA(
          _failure(
            'process_output_overflow',
          ).having((error) => error.details['stream'], 'pipe', 'stderr'),
        ),
      );
    });

    test('diagnostics and nonzero exits invalidate partial paths', () async {
      for (final (mode, exitCode) in [('d', 0), ('1', 1), ('2', 2)]) {
        await action.writeAsString(mode);
        await expectLater(
          discover(),
          throwsA(
            _failure('search_traversal_failed').having(
              (error) => error.details,
              'details',
              {'exitCode': exitCode, 'diagnostic': mode == 'd'},
            ),
          ),
        );
      }
      await records.writeAsString('');
      await action.writeAsString('1');
      final empty = await discover();
      expect(empty.paths, isEmpty);
      expect(empty.coverage, EnvironmentFileDiscoveryCoverage.complete);
    });

    test('match 101 stops and reaps a held enumeration successfully', () async {
      final paths = await holdMatches(101);
      final result = await discover().timeout(const Duration(seconds: 5));
      final pid = await waitForStart(enumerating);
      expect(await Directory('/proc/$pid').exists(), isFalse);
      expect(result.paths, paths.take(100).toList()..sort());
      expect(result.coverage, EnvironmentFileDiscoveryCoverage.matchLimit);
    });
  });
}

TypeMatcher<EnvironmentFailure> _failure(String code) =>
    isA<EnvironmentFailure>().having((error) => error.code, 'code', code);

String _content(int count, {bool complete = true}) {
  final output = StringBuffer();
  void event(String type, Map<String, Object?> data) =>
      output.writeln(jsonEncode({'type': type, 'data': data}));
  const path = {'text': './ok'};
  final stats = {'matched_lines': count};
  if (count > 0) {
    event('begin', {'path': path});
    for (var i = 0; i < count; i++) {
      event('match', {
        'path': {'bytes': 'b2s='},
        'line_number': i + 1,
        'absolute_offset': i * 12,
        'lines': {'bytes': base64.encode(utf8.encode('é--version\n'))},
        'submatches': [
          {
            'match': {'text': '--version'},
            'start': 2,
            'end': 11,
          },
        ],
      });
    }
    if (complete) {
      event('end', {'path': path, 'binary_offset': null, 'stats': stats});
    }
  }
  if (complete) event('summary', {'stats': stats});
  return output.toString();
}
