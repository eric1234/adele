import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:git_backend/src/direct_child_names.dart';
import 'package:git_backend/src/foreground_process.dart';
import 'package:plugin_runtime/plugin_runtime.dart' show PluginRemoteFailure;
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('search-one');
  final other = EnvironmentId('search-two');
  final unavailable = _failure(environmentSearchUnavailableCode);
  final stale = _failure(environmentSearchProfileChangedCode);
  late Directory temp;
  late Directory repository;
  late Directory checkout;
  late Directory home;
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
    home = await Directory('${temp.path}/private home').create();
    final root = await Directory('${checkout.path}/nested').create();
    final gitDirectory = await Directory(
      '${repository.path}/metadata',
    ).create();
    final contents = 'gitdir: ${gitDirectory.path}\n';
    marker = await File('${checkout.path}/.git').writeAsString(contents);
    environment = WorktreeEnvironment(
      root,
      fileEnvironment: {'HOME': home.path},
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
      await expectLater(
        _generated(provider).observeSystemProgram(
          id,
          EnvironmentSystemProgramRequest(
            program: 'byte-witness',
            arguments: [],
          ),
        ),
        throwsA(_failure(environmentSystemProgramObservationUnavailableCode)),
      );
    });
    return;
  }

  Future<void> install({File? program}) async {
    final result = await Process.run('cc', [
      '-DFIXTURE="${temp.path}"',
      '-DROOT="${environment.root.path}"',
      program == null
          ? 'test/fixtures/search_probe.c'
          : 'test/fixtures/system_program.c',
      '-o',
      (program ?? rg).path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  File rootFile(String name) => File('${environment.root.path}/$name');

  EnvironmentContentSearchRequest query(
    EnvironmentSearchProfile profile, {
    int limit = environmentContentSearchLimit,
    int context = 0,
    bool includeIgnored = false,
    String scope = '',
  }) => EnvironmentContentSearchRequest(
    expectedProfileId: profile.profileId,
    pattern: '--version',
    limit: limit,
    context: context,
    includeIgnored: includeIgnored,
    relativePath: scope,
  );

  EnvironmentFileDiscoveryRequest request(
    EnvironmentSearchProfile profile, {
    int limit = environmentFileDiscoveryLimit,
    bool includeIgnored = false,
  }) => EnvironmentFileDiscoveryRequest(
    expectedProfileId: profile.profileId,
    pattern: '**',
    limit: limit,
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

  group('trusted program observation', () {
    const literal = ['two words', r'$HOME; $(false) | *', ''];
    const bound = Duration(seconds: 5);
    final request = EnvironmentSystemProgramRequest(
      program: 'byte-witness',
      arguments: literal,
    );
    late GeneratedEnvironmentProvider host;
    late GitBufferedProcessSupervisor supervisor;
    late File program;

    setUp(() async {
      host = _generated(provider);
      supervisor = GitBufferedProcessSupervisor(
        searchInstallationDirectories: [installation.path],
      );
      addTearDown(supervisor.close);
      program = File('${installation.path}/byte-witness');
      await install(program: program);
    });

    GitSystemProgramProbe probe({
      String name = 'byte-witness',
      List<String> arguments = literal,
    }) => GitSystemProgramProbe(
      supervisor: supervisor,
      environmentId: id,
      environment: environment,
      requireBinding: () => 1,
      request: EnvironmentSystemProgramRequest(
        program: name,
        arguments: arguments,
      ),
    );

    Future<String> witness(
      GeneratedEnvironmentProvider client,
      EnvironmentId target,
    ) async {
      final observation = await client
          .observeSystemProgram(target, request)
          .timeout(bound);
      final result = observation.result;
      expect(result.exitCode, 37);
      expect(base64.decode(result.stdoutBase64), [0, 0xff, 0x41, 0xc3]);
      expect(base64.decode(result.stderrBase64), [0x80, 0, 0x42, 0xfe]);
      expect(
        observation.observationId,
        matches(r'^git-system-program-v1:[0-9a-f]{64}$'),
      );
      return observation.observationId;
    }

    test(
      'generated observations repeat the probe and bind installation metadata',
      () async {
        final first = await witness(host, id);
        await started.delete();
        expect(await witness(host, id), first);
        expect(await started.exists(), isTrue);
        await program.setLastModified(DateTime.utc(2001));
        expect(await witness(host, id), isNot(first));
      },
    );

    test(
      'IDs are local to the Environment, generation and exact binding',
      () async {
        final first = await witness(host, id);
        provider.liveObjects.bind(other, environment);
        expect(await witness(host, other), isNot(first));
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, environment);
        expect(await witness(host, id), isNot(first));
        await provider.close();
        final replacement = _generated(createProvider([installation.path]));
        expect(await witness(replacement, id), isNot(first));
      },
    );

    test(
      'argv order matters even for identical exit and empty output',
      () async {
        // The witness returns 11 without writing on any unexpected invocation.
        Future<String> rejectedArguments(List<String> arguments) async {
          final observation = await host
              .observeSystemProgram(
                id,
                EnvironmentSystemProgramRequest(
                  program: request.program,
                  arguments: arguments,
                ),
              )
              .timeout(bound);
          expect(observation.result.exitCode, 11);
          expect(observation.result.stdoutBase64, isEmpty);
          expect(observation.result.stderrBase64, isEmpty);
          return observation.observationId;
        }

        final first = await rejectedArguments(['a', 'b']);
        expect(await rejectedArguments(['b', 'a']), isNot(first));
      },
    );

    test('no workspace substitution or inspection-error fallback', () async {
      final broken = _generated(
        createProvider(['${temp.path}/${'x' * 4096}', installation.path]),
      );
      await expectLater(
        broken.observeSystemProgram(id, request),
        throwsA(_failure('system_program_inspection_failed')),
      );
      await program.rename(rootFile(request.program).path);
      await expectLater(
        host.observeSystemProgram(id, request),
        throwsA(
          _failure(
            'system_program_unavailable',
          ).having((e) => e.details, 'details', isEmpty),
        ),
      );
      expect(await started.exists(), isFalse);
    });

    for (final (invalidation, code) in [
      ('rebind', 'environment_not_live'),
      ('retirement', 'environment_not_live'),
      ('checkout', 'git_checkout_changed'),
      ('shutdown', 'environment_provider_closed'),
    ]) {
      test('generated observation fences $invalidation while held', () async {
        await hold.create();
        final rejected = expectLater(
          host.observeSystemProgram(id, request),
          throwsA(
            _failure(
              code,
            ).having((e) => e.message, 'message', isNot(contains('search'))),
          ),
        );
        late int pid;
        try {
          pid = await waitForStart(started);
          switch (invalidation) {
            case 'rebind':
              provider.liveObjects.unbind(id);
              provider.liveObjects.bind(id, environment);
            case 'retirement':
              provider.liveObjects.unbind(id);
              // Even an installation failure must pass the settlement guard.
              await program.delete();
            case 'checkout':
              await marker.delete();
            case 'shutdown':
              await provider.close().timeout(bound);
          }
        } finally {
          await hold.delete();
        }
        await rejected.timeout(bound);
        expect(await Directory('/proc/$pid').exists(), isFalse);
      });
    }

    test(
      'rejects paths to a runnable decoy and invalid process text',
      () async {
        final nested = await Directory('${installation.path}/nested').create();
        final decoy = await program.copy('${nested.path}/decoy');
        for (final name in [
          '',
          '.',
          '..',
          'nested/decoy',
          decoy.path,
          './byte-witness',
          r'nested\decoy',
          'byte-witness\x00',
          '\ud800',
        ]) {
          expect(() => probe(name: name).observe(), throwsFormatException);
        }
        for (final argument in ['a\x00b', '\ud800']) {
          expect(
            () => probe(arguments: [argument]).observe(),
            throwsFormatException,
          );
        }
        expect(supervisor.activeExecutionCount, 0);
        expect(await started.exists(), isFalse);
      },
    );

    test('metadata drift discards both pipes before settlement', () async {
      await hold.create();
      final rejected = expectLater(
        probe().observe(),
        throwsA(
          _failure('system_program_changed')
              .having((e) => e.details, 'details', isEmpty)
              .having((e) => e.message, 'message', isNot(contains(temp.path))),
        ),
      );
      try {
        await waitForStart(started);
        await program.setLastModified(DateTime.utc(2001));
      } finally {
        await hold.delete();
      }
      await rejected.timeout(const Duration(seconds: 5));
      expect(supervisor.retainedOutputBytes, 0);
    });
  });

  test(
    'one probe per description and listen, no traversal on mismatch',
    () async {
      await install();
      await rootFile('ok').create();
      await rootFile('files').writeAsString('ok\x00');
      await rootFile('content').writeAsString(_content(1));
      final launches = File('${temp.path}/launches');
      final profile = await provider.describeSearch(id);
      final files = provider.discoverFiles(id, request(profile));
      final content = provider.searchContent(id, query(profile));
      expect(await launches.readAsString(), 'P');
      expect((await files.single).paths, ['ok']);
      expect(await launches.readAsString(), 'PPF');
      expect((await content.single).matches.single.path, 'ok');
      expect(await launches.readAsString(), 'PPFPC');
      await mode.writeAsString('v');
      await expectLater(
        provider.discoverFiles(id, request(profile)).single,
        throwsA(stale),
      );
      expect(await launches.readAsString(), 'PPFPCP');
    },
  );

  test(
    'Git metadata in captured HOME blocks search but not a direct read',
    () async {
      await install();
      final hidden = await Directory(
        '${home.path}/.GiT/profile',
      ).create(recursive: true);
      await File('${hidden.path}/ok').writeAsString('ordinary text');
      provider.liveObjects.bind(
        other,
        WorktreeEnvironment(
          environment.root,
          gitCheckout: environment.gitCheckout,
          projectRepositoryRoot: repository,
          fileEnvironment: {'HOME': hidden.path},
        ),
      );
      final profile = await provider.describeSearch(other);
      const target = '~/ok';
      final search = provider.searchExternalContent(
        other,
        EnvironmentExternalContentSearchRequest(
          expectedProfileId: profile.profileId,
          scope: EnvironmentSearchScope.parse(target),
          pattern: '--version',
          includeIgnored: true,
          limit: 1,
          context: 0,
        ),
      );
      await expectLater(
        search.single,
        throwsA(
          _failure('search_git_metadata')
              .having((e) => e.details, 'details', {'relativePath': 'ok'})
              .having((e) => e.message, 'message', isNot(contains(home.path))),
        ),
      );
      final file = await provider.readExternalFile(
        other,
        EnvironmentExternalFileReadRequest(
          address: EnvironmentFileAddress.parse(target),
        ),
      );
      expect(file.address.render(), target);
      expect(file.text, 'ordinary text');
      expect(await File('${temp.path}/launches').readAsString(), 'PP');
    },
  );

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

  test('non-executable files and script wrappers are not launched', () async {
    await rg.writeAsString('#!/bin/sh\ntouch "${started.path}"\n');
    await expectLater(provider.describeSearch(id), throwsA(unavailable));
    expect((await Process.run('chmod', ['+x', rg.path])).exitCode, 0);
    await expectLater(provider.describeSearch(id), throwsA(unavailable));
    expect(await started.exists(), isFalse);
  });

  test(
    'an inspection error does not fall through to another installation',
    () async {
      await install();
      // ENAMETOOLONG is deterministic even when running as root.
      final broken = createProvider([
        '${temp.path}/${'x' * 4096}',
        installation.path,
      ]);
      await expectLater(
        broken.describeSearch(id),
        throwsA(
          _failure('search_inspection_failed')
              .having((e) => e.details, 'details', isEmpty)
              .having((e) => e.message, 'message', isNot(contains(temp.path))),
        ),
      );
      expect(await started.exists(), isFalse);
    },
  );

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
    await rootFile('ok').create();
    await rootFile('content').writeAsString(_content(count, complete: false));
    await rootFile('hold').create();
  }

  Future<T> afterCleanup<T>(Stream<T> results) => results
      .map((result) {
        final pid = int.parse(rootFile('started').readAsStringSync().trim());
        expect(Directory('/proc/$pid').existsSync(), isFalse);
        return result;
      })
      .single
      .timeout(const Duration(seconds: 5));

  final invalidExtraHit = throwsA(
    _failure('search_invalid_output')
        .having((e) => e.message, 'message', 'Invalid search output.')
        .having((e) => e.details, 'details', {'environmentId': id.value}),
  );

  for (final content in [false, true]) {
    final operation = content ? 'content search' : 'enumeration';
    Stream<Object> execute(
      GitBufferedProcessSupervisor supervisor,
      EnvironmentSearchProfile profile, {
      int limit = 100,
    }) => content
        ? supervisor.searchContent(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
            request: query(profile, scope: 'ok', limit: limit),
          )
        : supervisor.discoverFiles(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
            request: request(profile, limit: limit),
          );

    for (final limit in [2, 100]) {
      test(
        'the deadline kills and reaps $operation held at $limit matches',
        () async {
          await install();
          final supervisor = GitBufferedProcessSupervisor(
            searchDeadline: const Duration(seconds: 1),
            searchInstallationDirectories: [installation.path],
          );
          addTearDown(supervisor.close);
          final profile = await supervisor.describeSearch(
            environmentId: id,
            environment: environment,
            requireBinding: () => 1,
          );
          if (content) {
            await holdContent(limit);
          } else {
            await holdMatches(limit);
          }
          final rejected = expectLater(
            execute(supervisor, profile, limit: limit),
            emitsInOrder([
              emitsError(_failure('process_timed_out')),
              emitsDone,
            ]),
          );
          final pid = await waitForStart(rootFile('started'));
          await rejected.timeout(const Duration(seconds: 5));
          expect(await Directory('/proc/$pid').exists(), isFalse);
          expect(supervisor.activeExecutionCount, 0);
        },
      );
    }

    Future<void> cancelLateStart({required bool reprobe}) async {
      await install();
      await rootFile(content ? 'content' : 'files').create();
      if (content) await rootFile('ok').create();
      await rootFile('hold').create();
      final pending = Completer<Process>();
      final release = Completer<void>();
      var listening = false;
      final supervisor = GitBufferedProcessSupervisor(
        searchInstallationDirectories: [installation.path],
        startProcess:
            (
              launcher,
              argv, {
              required workingDirectory,
              required environment,
            }) async {
              expect(argv.take(2), ['--', rg.path]);
              final process = await Process.start(
                launcher,
                argv,
                workingDirectory: workingDirectory,
                environment: environment,
                includeParentEnvironment: false,
              );
              final isProbe = workingDirectory == '/';
              if (listening && isProbe == reprobe) {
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
      if (reprobe) await hold.create();
      listening = true;
      final subscription = execute(
        supervisor,
        profile,
      ).listen((_) => fail('Late result'));
      const bound = Duration(seconds: 5);
      final process = await pending.future.timeout(bound);
      final cancelling = subscription.cancel();
      expect(supervisor.activeExecutionCount, reprobe ? 2 : 1);
      release.complete();
      await cancelling.timeout(bound);
      expect(await process.exitCode.timeout(bound), isNegative);
      expect(supervisor.activeExecutionCount, 0);
      if (reprobe) expect(await rootFile('started').exists(), isFalse);
    }

    test(
      'cancellation retains ownership of a late $operation start',
      () => cancelLateStart(reprobe: false),
    );
    if (!content) {
      test(
        'cancellation retains ownership of a late re-probe start',
        () => cancelLateStart(reprobe: true),
      );
    }
  }

  test(
    'name verification rechecks liveness before delivering a name',
    () async {
      final link = await Link(
        rootFile('dangling\ufffd').path,
      ).create('missing');
      final stopped = StateError('Stopped');
      var live = true;
      final names = directChildNames(environment.root.path, () {
        if (!live) throw stopped;
      });
      await IOOverrides.runZoned(
        () => expectLater(
          names('', (_) => fail('Delivered a name after cancellation')),
          throwsA(same(stopped)),
        ),
        fseGetType: (path, followLinks) async {
          expect(path, link.path);
          expect(followLinks, isFalse);
          live = false;
          return FileSystemEntityType.link;
        },
      );
    },
  );

  test('the cumulative limit stops the names source at sibling 2049', () async {
    final parents = <String>[];
    var siblings = 0;
    await expectLater(
      searchExclusions('pkg/lib/ok', (parent, visit) async {
        parents.add(parent);
        visit(parent.isEmpty ? 'pkg' : 'lib');
        for (var i = 0; i < 1025; i++) {
          siblings++;
          visit('$i');
        }
      }),
      throwsA(_failure('search_scope_overflow')),
    );
    expect(parents, ['', 'pkg']);
    expect(siblings, 2049);
  });

  group('content search', () {
    late EnvironmentSearchProfile profile;
    late File records;
    late File action;
    late File searching;
    late File exclusions;
    setUp(() async {
      await install();
      profile = await provider.describeSearch(id);
      records = await rootFile('content').writeAsString(_content(1));
      await rootFile('ok').create();
      action = rootFile('mode');
      searching = rootFile('started');
      exclusions = File('${temp.path}/exclusions');
    });

    Future<EnvironmentContentSearchResult> search({
      int limit = environmentContentSearchLimit,
      int context = 0,
      bool all = false,
      String scope = '',
    }) => provider
        .searchContent(
          id,
          query(
            profile,
            limit: limit,
            context: context,
            includeIgnored: all,
            scope: scope,
          ),
        )
        .single;

    Future<void> checkExclusions(Set<String> escaped, {int? bytes}) async {
      final raw = await exclusions.readAsBytes();
      if (bytes != null) expect(raw, hasLength(bytes));
      final arguments = utf8.decode(raw).split('\x00');
      expect(arguments.removeLast(), isEmpty);
      expect(arguments, hasLength(escaped.length));
      expect(arguments.toSet(), {
        for (final path in escaped) '--glob=!/{$path}',
      });
    }

    test('workspace exclusions prefix only the nested siblings', () async {
      await rootFile('pkg/lib/ok').create(recursive: true);
      await rootFile('pkg/.git/HEAD').create(recursive: true);
      const top = {'PKG', '.gitignore', 'é', 'e\u0301'};
      const nested = {'LIB', '.ignore', '.rgignore', '\ufeffbom', ' a\nb '};
      for (final name in top) {
        await rootFile(name).create();
      }
      for (final name in nested) {
        await rootFile('pkg/$name').create();
      }
      await rootFile(r'pkg/a\b[*]').create();
      await Link(rootFile('pkg/alias').path).create('lib');
      await Link(rootFile('pkg/dangling\ufffd').path).create('missing');
      final fifo = await Process.run('mkfifo', [rootFile('pkg/pipe').path]);
      expect(fifo.exitCode, 0, reason: '${fifo.stderr}');
      await records.writeAsString(_content(1, name: 'pkg/lib/ok'));
      expect(
        (await search(scope: 'pkg/lib')).matches.single.path,
        'pkg/lib/ok',
      );
      await checkExclusions({
        'content',
        'ok',
        ...top,
        for (final name in nested) 'pkg/$name',
        r'pkg/a\\b\[\*\]',
        'pkg/.git',
        'pkg/alias',
        'pkg/dangling\ufffd',
        'pkg/pipe',
      });
    });

    test(
      'scope and hit validation do not require UTF-8 file contents',
      () async {
        // The fixture supplies the match; the provider only inspects the file.
        await rootFile('ok').writeAsBytes([0xff]);
        expect((await search(scope: 'ok')).matches.single.path, 'ok');
        await expectLater(
          provider.readFile(id, 'ok'),
          throwsA(_failure('invalid_utf8')),
        );
      },
    );

    test('rejects out-of-scope records for files and directories', () async {
      for (final all in [true, false]) {
        if (all) await rootFile('content-all').writeAsString(_content(1));
        expect((await search(scope: 'ok', all: all)).matches.single.path, 'ok');
      }
      await records.writeAsString(_content(1, name: 'ok/child'));
      await expectLater(
        search(scope: 'ok'),
        throwsA(_failure('search_invalid_output')),
      );
      await rootFile('ok').delete();
      await Directory(rootFile('ok').path).create();
      await records.writeAsString(_content(1, name: 'ok-other/file'));
      await expectLater(
        search(scope: 'ok'),
        throwsA(_failure('search_invalid_output')),
      );
    });

    test('rechecks the direct scope even with no matching paths', () async {
      await records.writeAsString(_content(0));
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

    for (final external in [false, true]) {
      test(
        'generated cancellation reaps a held search (external: $external)',
        () async {
          await File('${temp.path}/context').writeAsString('2');
          await records.writeAsString(_content(1, neighbors: {1, 3}));
          if (external) {
            await File('${temp.path}/cwd').writeAsString(home.path);
            await File('${home.path}/ok').create();
          }
          await rootFile('hold').create();
          final dispatcher = EnvironmentProviderServiceDispatcher(
            EnvironmentProviderServiceAdapter(provider),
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
          final fields = {
            'expectedProfileId': profile.profileId,
            'pattern': '--version',
            'limit': 1,
            'context': 2,
            'includeIgnored': false,
          };
          await send('streamOpen', {
            'method': external
                ? 'environment.searchExternalContent'
                : 'environment.searchContent',
            'payload': {
              'environmentId': id.value,
              if (external)
                'request': {
                  ...fields,
                  'scope': {'origin': 'home', 'path': 'ok'},
                }
              else ...{
                ...fields,
                'relativePath': 'ok',
              },
            },
          });
          await send('streamCredit', {'credit': 1});
          final pid = await waitForStart(searching);
          await send('streamCancel');
          expect(frames, ['streamCancelled']);
          expect(await Directory('/proc/$pid').exists(), isFalse);
        },
      );
    }

    test('split records, encoded bytes and fixed argv', () async {
      await action.writeAsString('s');
      expect((await search()).matches.single.snippet, 'é--version');
      await rootFile('content-all').writeAsString(_content(2));
      expect((await search(all: true)).matches.last.lineNumber, 2);
      expect((await search()).matches.single.path, 'ok');
    });

    test('only positive content searches pass the requested radius', () async {
      await action.writeAsString('s');
      final output = _content(1, neighbors: {1, 3, 4});
      await rootFile('content-all').writeAsString(output);
      await expectLater(
        search(all: true, context: 0),
        throwsA(_failure('search_invalid_output')),
      );
      await File('${temp.path}/context').writeAsString('5');
      final result = await search(scope: 'ok', all: true, limit: 1, context: 5);
      expect(result.context, 5);
      expect(result.matches.single.lineNumber, 2);
      expect(result.complete, isTrue);
      expect(result.contextIncomplete, isFalse);
      expect(
        result.contextLines.map((r) => (r.matchIndex, r.lineNumber, r.snippet)),
        [(0, 1, 'row 1'), (0, 3, 'row 3'), (0, 4, 'row 4')],
      );
    });

    test('checks context groups, matching-line counts and every row', () async {
      await File('${temp.path}/context').writeAsString('2');
      final valid = _content(1, neighbors: {1, 3});
      final [begin, before, hit, after, end, summary, _] = valid.split('\n');
      const count = '"matched_lines":1';
      for (final bad in [
        _content(0, neighbors: {1}),
        _content(1, neighbors: {1, 2, 3}), // too many leading rows
        _content(1, neighbors: {2, 3, 4}), // unclaimed after the last hit
        valid.replaceFirst('$before\n', ''),
        valid.replaceFirst('"line_number":3', '"line_number":4'),
        valid.replaceFirst('"line_number":2', '"line_number":1'),
        valid.replaceFirst('"absolute_offset":6', '"absolute_offset":5'),
        valid.replaceFirst('"absolute_offset":18', '"absolute_offset":17'),
        valid.replaceFirst(
          '"absolute_offset":18',
          '"absolute_offset":9223372036854775807',
        ),
        valid.replaceFirst('"absolute_offset":0', '"absolute_offset":-1'),
        valid.replaceFirst('"submatches":[]', '"submatches":null'),
        valid.replaceFirst('"submatches":[]', '"submatches":[{}]'),
        valid.replaceFirst('"type":"match"', '"type":"context"'),
        valid.replaceFirst('"type":"context"', '"type":"match"'),
        valid.replaceFirst('b2s=', base64.encode(utf8.encode('other'))),
        for (final data in [
          {'text': ''},
          {'text': 'no LF'},
          {'text': 'two\nlines'},
          {'bytes': '%%%'},
          {'bytes': 'YQ'},
          {'text': 'a', 'bytes': 'YQ=='},
        ])
          valid.replaceFirst(
            jsonEncode({'bytes': base64.encode(utf8.encode('row 1\n'))}),
            jsonEncode(data),
          ),
        valid.replaceFirst(count, '"matched_lines":3'),
        valid.replaceFirst(
          summary,
          summary.replaceFirst(count, '"matched_lines":3'),
        ),
        '$begin\n$before\n$hit\n$after\n$after\n$end\n$summary\n',
      ]) {
        expect(bad, isNot(valid));
        await records.writeAsString(bad);
        await expectLater(
          search(context: 2),
          throwsA(_failure('search_invalid_output')),
          reason: bad,
        );
      }
    });

    test(
      'validates provisional context and stops at the first valid extra',
      () async {
        await File('${temp.path}/context').writeAsString('2');
        await rootFile('hold').create();
        // Hits at 2 and 6. Row 4 is shared, row 5 only belongs to the extra.
        final valid = _content(2, neighbors: {1, 3, 4, 5}, complete: false);
        final rows = valid.split('\n');
        final provisional = rows[5];
        final extra = rows[6];
        for (final bad in [
          valid.replaceFirst(
            provisional,
            provisional.replaceFirst('b2s=', '/w=='),
          ),
          valid.replaceFirst(
            provisional,
            provisional.replaceFirst('[]', '[{}]'),
          ),
          valid.replaceFirst(
            extra,
            extra.replaceFirst('--version', '--invalid'),
          ),
          valid.replaceFirst('"line_number":6', '"line_number":9'),
          _content(2, neighbors: {1, 3, 4, 5, 6, 7}, complete: false),
        ]) {
          expect(bad, isNot(valid));
          await records.writeAsString(bad);
          await expectLater(
            search(limit: 1, context: 2),
            throwsA(_failure('search_invalid_output')),
          );
        }
        await records.writeAsString('${valid}not another record\n');
        final result = await afterCleanup(
          provider.searchContent(id, query(profile, limit: 1, context: 2)),
        );
        expect(result.truncated, isTrue);
        expect(result.matches.single.lineNumber, 2);
        expect(result.contextLines.map((r) => r.lineNumber), [1, 3, 4]);
        expect(result.contextIncomplete, isFalse);
      },
    );

    test(
      'rejects incomplete, inconsistent and malformed JSON events',
      () async {
        final valid = _content(1);
        final [begin, match, end, summary, _] = valid.split('\n');
        final extra = _content(2).split('\n')[2];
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
          '$begin\n$match\n${extra.replaceFirst('--version', '--invalid')}\n',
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
            search(limit: 1),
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
            search(limit: 1),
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

    test('a directory cannot prove an extra matching line', () async {
      await Directory(rootFile('other').path).create();
      final first = _content(1).split('\n').take(3);
      final extra = _content(1, complete: false, name: 'other');
      await records.writeAsString('${first.join('\n')}\n$extra');
      await expectLater(search(limit: 1), invalidExtraHit);
    });

    for (final limit in [2, 100]) {
      test('match ${limit + 1} permits a stop only after cleanup', () async {
        await holdContent(limit + 1);
        final result = await afterCleanup(
          provider.searchContent(id, query(profile, limit: limit)),
        );
        expect(result.matches, hasLength(limit));
        expect(result.truncated, isTrue);
      });
    }

    group('external', () {
      late Directory lib;
      late File cwd;
      late File ok;
      late File launches;
      setUp(() async {
        lib = await Directory('${home.path}/pkg/lib').create(recursive: true);
        cwd = await File('${temp.path}/cwd').writeAsString(lib.path);
        ok = await File('${lib.path}/ok').create();
        launches = File('${temp.path}/launches');
      });

      Stream<EnvironmentExternalContentSearchResult> external(
        String target, {
        bool all = false,
        int context = 0,
      }) => provider.searchExternalContent(
        id,
        EnvironmentExternalContentSearchRequest(
          expectedProfileId: profile.profileId,
          scope: EnvironmentSearchScope.parse(target),
          pattern: '--version',
          includeIgnored: all,
          limit: 1,
          context: context,
        ),
      );

      Future<void> checkLimit(Set<String> siblings, {int? bytes}) async {
        for (final name in siblings) {
          File('${lib.path}/$name').createSync();
        }
        final result = await external('~/pkg/lib/ok').single;
        expect(result.content.matches.single.path, 'pkg/lib/ok');
        expect(await launches.readAsString(), 'PPC');
        await checkExclusions(siblings, bytes: bytes);
      }

      Future<void> rejectBeforeTraversal(Matcher failure) async {
        final before = await launches.readAsString();
        await expectLater(
          external('~/pkg/lib/ok'),
          emitsInOrder([emitsError(failure), emitsDone]),
        );
        expect(await launches.readAsString(), '${before}P');
      }

      test('2048 siblings fit beside the selected file, 2049 fail', () async {
        await checkLimit({for (var i = 0; i < 2048; i++) '$i'});
        await File('${lib.path}/extra').create();
        await rejectBeforeTraversal(_failure('search_scope_overflow'));
      });

      test('65536 UTF-8 bytes including terminators fit, 65537 fail', () async {
        final names = {for (var i = 0; i < 256; i++) '$i'.padLeft(244, 'a')};
        await checkLimit(names, bytes: 65536);
        // Same character count, one more byte.
        final longer = names.first.replaceFirst('a', 'é');
        await File('${lib.path}/${names.first}').rename('${lib.path}/$longer');
        await rejectBeforeTraversal(_failure('search_scope_overflow'));
      });

      test(
        'a malformed sibling prevents traversal without disclosure',
        () async {
          await File.fromRawPath(
            Uint8List.fromList([...utf8.encode('${lib.path}/private-'), 0xff]),
          ).create();
          await rejectBeforeTraversal(
            _failure('search_traversal_failed')
                .having((e) => e.details, 'details', isEmpty)
                .having(
                  (e) => e.message,
                  'message',
                  'A scope exclusion cannot be represented literally.',
                ),
          );
          expect(await exclusions.exists(), isFalse);
        },
      );

      test(
        'walks the directory or parent with only literal sibling exclusions',
        () async {
          await File('${lib.path}/ok[*] ').create();
          await rootFile('content-all').writeAsString(_content(2));
          for (final directory in ['~/pkg/lib', lib.path]) {
            for (final target in [directory, '$directory/ok']) {
              for (final all in [false, true]) {
                final result = await external(target, all: all).single;
                expect(result.scope.render(), target);
                final hit = result.content.matches.single;
                expect(
                  result.scope.fileAddress(hit.path).render(),
                  '$directory/ok',
                );
                expect(result.content.truncated, all);
                await checkExclusions({if (target != directory) r'ok\[\*\] '});
              }
            }
          }
          // The fixture observes / but reports only a disposable file.
          await cwd.writeAsString('/');
          await records.writeAsString(_content(1, name: ok.path.substring(1)));
          final result = await external('/').single;
          expect(result.scope.render(), '/');
          expect(result.content.matches.single.path, ok.path.substring(1));
        },
      );

      test(
        'rejects wrong files and unsafe raw or overlong prefixed events',
        () async {
          await File('${lib.path}/ok-more').create();
          final invalid = throwsA(_failure('search_invalid_output'));
          for (final name in ['ok-more', 'ok/child', 'pkg/lib/ok']) {
            await records.writeAsString(_content(1, name: name));
            await expectLater(external('~/pkg/lib/ok').single, invalid);
          }
          final valid = _content(1);
          for (final bad in [
            for (final path in ['/ok', '././ok', '../ok', 'a//b', '.GiT/ok'])
              valid.replaceFirst('./ok', path),
            valid.replaceFirst('b2s=', '/w=='),
            valid.replaceFirst('./ok', r'\ud800'),
            // Only the prefix pushes this native name over the UTF-8 limit.
            _content(
              1,
              name: 'é' * (environmentDiscoveryPathByteLimit ~/ 2 - 1),
            ),
            _content(2).replaceFirst('"line_number":2', '"line_number":1'),
          ]) {
            await records.writeAsString(bad);
            await expectLater(external('~/pkg/lib').single, invalid);
          }
        },
      );

      test('checks retained and extra files at the requested origin', () async {
        await Link('${lib.path}/private').create('ok');
        final first = _content(1).split('\n').take(3).join('\n');
        final extra = _content(1, name: 'private', complete: false);
        await records.writeAsString('$first\n$extra');
        await expectLater(external('~/pkg/lib').single, invalidExtraHit);
        await expectLater(
          external(ok.path).single,
          throwsA(_failure('search_invalid_output')),
        );
        await records.writeAsString(_content(1, name: 'private'));
        await expectLater(
          external(lib.path).single,
          throwsA(_failure('path_alias_unsupported')),
        );
        await File('${temp.path}/context').writeAsString('1');
        final leading = _content(
          1,
          name: 'private',
          neighbors: {1},
          complete: false,
        );
        await records.writeAsString('$first\n$leading');
        await expectLater(
          external('~/pkg/lib', context: 1).single,
          invalidExtraHit,
        );
      });

      for (final file in [false, true]) {
        test('rejects a changed empty scope (file: $file)', () async {
          await records.writeAsString(_content(0));
          await rootFile('empty').create();
          final pause = await rootFile('hold').create();
          final result = external(file ? '~/pkg/lib/ok' : '~/pkg/lib').single;
          await waitForStart(rootFile('ready'));
          if (file) {
            await ok.delete();
            await Directory(ok.path).create();
          } else {
            await lib.rename('${lib.path}-old');
            await File(lib.path).create();
          }
          final rejected = expectLater(
            result,
            throwsA(_failure('search_scope_changed')),
          );
          await pause.delete();
          await rejected;
        });
      }

      test(
        'never exposes the home directory in diagnostics or partial results',
        () async {
          await action.writeAsString('d');
          await expectLater(
            external('~/pkg/lib/ok'),
            emitsInOrder([
              emitsError(
                _failure('search_traversal_failed').having(
                  (e) => '${e.message} ${e.details}',
                  'diagnostic',
                  isNot(contains(home.path)),
                ),
              ),
              emitsDone,
            ]),
          );
        },
      );

      test(
        'only home requires HOME; a stale binding fails before launch',
        () async {
          await started.delete();
          final stream = external('~/pkg/lib');
          provider.liveObjects.unbind(id);
          provider.liveObjects.bind(
            id,
            WorktreeEnvironment(
              environment.root,
              gitCheckout: environment.gitCheckout,
              projectRepositoryRoot: repository,
              fileEnvironment: const {},
            ),
          );
          expect(await started.exists(), isFalse);
          await expectLater(stream.single, throwsA(stale));
          expect(await started.exists(), isTrue);
          profile = await provider.describeSearch(id);
          await expectLater(
            external('~/pkg/lib').single,
            throwsA(_failure('home_unavailable')),
          );
          expect(await searching.exists(), isFalse);
          expect(
            (await external(ok.path).single).content.matches.single.path,
            ok.path.substring(1),
          );
        },
      );

      test('no late result for a retired binding', () async {
        final pause = await rootFile('hold').create();
        final result = external('~/pkg/lib/ok').single;
        await waitForStart(searching);
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, environment);
        final rejected = expectLater(
          result,
          throwsA(_failure('environment_not_live')),
        );
        await pause.delete();
        await rejected;
      });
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
      int limit = environmentFileDiscoveryLimit,
      bool includeIgnored = false,
    }) => provider
        .discoverFiles(
          id,
          request(profile, limit: limit, includeIgnored: includeIgnored),
        )
        .single;

    for (final scoped in [false, true]) {
      test(
        'generated cancellation reaps a held enumeration (scoped: $scoped)',
        () async {
          await pause.create();
          if (scoped) {
            await File('${temp.path}/cwd').writeAsString(home.path);
            await File('${home.path}/ok').create();
          }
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
          final fields = {
            'expectedProfileId': profile.profileId,
            'pattern': '**',
            'limit': 1,
            'includeIgnored': false,
          };
          await send('streamOpen', {
            'method': scoped
                ? 'environment.discoverScopedFiles'
                : 'environment.discoverFiles',
            'payload': {
              'environmentId': id.value,
              if (scoped)
                'request': {
                  ...fields,
                  'scope': {'origin': 'home', 'path': ''},
                }
              else
                ...fields,
            },
          });
          await send('streamCredit', {'credit': 1});
          final pid = await waitForStart(enumerating);
          await send('streamCancel');
          expect(frames, ['streamCancelled']);
          expect(await Directory('/proc/$pid').exists(), isFalse);
        },
      );
    }

    group('scoped', () {
      late Directory lib;
      late File cwd;
      setUp(() async {
        lib = await Directory('${home.path}/pkg/lib').create(recursive: true);
        cwd = await File('${temp.path}/cwd').writeAsString(lib.path);
        await File('${lib.path}/ok').create();
      });

      Stream<EnvironmentScopedFileDiscoveryResult> scoped({
        String directory = '~/pkg/lib',
        String pattern = '**',
        int limit = 1,
        bool all = false,
      }) => provider.discoverScopedFiles(
        id,
        EnvironmentScopedFileDiscoveryRequest(
          expectedProfileId: profile.profileId,
          scope: EnvironmentSearchScope.parse(directory),
          pattern: pattern,
          includeIgnored: all,
          limit: limit,
        ),
      );

      test('fixed launch from each traversal root, never the glob', () async {
        final absolute = await Directory('${temp.path}/-absolute').create();
        await File('${absolute.path}/ok').create();
        await File('${home.path}/ok').create();
        await rootFile('lib/ok').create(recursive: true);
        for (final (directory, expected, native, rendered) in [
          ('lib', environment.root.path, 'lib/ok', 'lib/ok'),
          ('~/pkg/lib', lib.path, 'ok', '~/pkg/lib/ok'),
          ('~/', home.path, 'ok', '~/ok'),
          (absolute.path, absolute.path, 'ok', '${absolute.path}/ok'),
          // The fixture only reports a synthetic record; it never walks /.
          ('/', '/', '${lib.path.substring(1)}/ok', '${lib.path}/ok'),
        ]) {
          await cwd.writeAsString(expected);
          await rootFile('all').writeAsString('$native\x00');
          final result = await scoped(
            directory: directory,
            pattern: '**ok',
            all: true,
          ).single;
          expect(
            result.scope.fileAddress(result.files.paths.single).render(),
            rendered,
          );
          expect(result.files.complete, isTrue);
        }
      });

      test(
        'invalid direct scopes fail before enumeration without leaking HOME',
        () async {
          await Link('${home.path}/alias').create('pkg');
          await Link('${lib.parent.path}/link').create('lib');
          await Directory('${lib.path}/.GiT/log').create(recursive: true);
          for (final (path, code) in [
            ('ok', 'search_invalid_scope'),
            ('~/pkg/lib/ok', 'search_invalid_scope'),
            ('~/pkg/lib/.GiT/log', 'search_git_metadata'),
            ('~/pkg/missing', 'not_found'),
            ('~/alias/lib', 'path_alias_unsupported'),
            ('${lib.parent.path}/link', 'path_alias_unsupported'),
          ]) {
            await expectLater(
              scoped(directory: path, all: true).single,
              throwsA(
                _failure(code).having(
                  (e) => '${e.message} ${e.details}',
                  'diagnostic',
                  isNot(contains(home.path)),
                ),
              ),
            );
          }
          await expectLater(
            scoped(pattern: '[').single,
            throwsA(_failure('search_invalid_pattern')),
          );
          expect(await enumerating.exists(), isFalse);
        },
      );

      test(
        'rejects an unwritten FIFO as scope, hit and private extra',
        () async {
          const bound = Duration(seconds: 5);
          final created = await Process.run('mkfifo', [
            '${lib.path}/private-pipe',
          ]).timeout(bound);
          expect(created.exitCode, 0, reason: created.stderr.toString());
          await expectLater(
            scoped(
              directory: '~/pkg/lib/private-pipe',
              all: true,
            ).single.timeout(bound),
            throwsA(
              _failure('search_invalid_scope').having(
                (e) => e.details,
                'details',
                {'relativePath': 'pkg/lib/private-pipe'},
              ),
            ),
          );
          expect(await enumerating.exists(), isFalse);
          await records.writeAsString('private-pipe\x00');
          await expectLater(
            scoped().single.timeout(bound),
            throwsA(_failure('not_regular_file')),
          );
          await records.writeAsString('ok\x00private-pipe\x00');
          await expectLater(scoped().single.timeout(bound), invalidExtraHit);
        },
      );

      test('unavailable HOME only prevents home discovery', () async {
        final alias = await Link('${temp.path}/link').create(home.path);
        for (final value in [null, 'relative', alias.path, '${lib.path}/ok']) {
          provider.liveObjects.unbind(id);
          provider.liveObjects.bind(
            id,
            WorktreeEnvironment(
              environment.root,
              gitCheckout: environment.gitCheckout,
              projectRepositoryRoot: repository,
              fileEnvironment: {'HOME': ?value},
            ),
          );
          profile = await provider.describeSearch(id);
          await expectLater(
            scoped().single,
            throwsA(_failure('home_unavailable')),
          );
        }
        expect(await enumerating.exists(), isFalse);
        expect((await scoped(directory: lib.path).single).files.paths, [
          '${lib.path.substring(1)}/ok',
        ]);
        await cwd.writeAsString(environment.root.path);
        expect((await scoped(directory: '').single).files.paths, ['ok']);
      });

      test(
        'rejects non-descendants and malformed records even before filtering',
        () async {
          final invalid = throwsA(_failure('search_invalid_output'));
          await cwd.writeAsString(environment.root.path);
          await rootFile('lib/ok').create(recursive: true);
          for (final bad in [
            'lib',
            'lib2/ok',
            'lib//ok',
            'lib/../ok',
            '/lib/ok',
          ]) {
            await records.writeAsString('$bad\x00');
            await expectLater(
              scoped(directory: 'lib', pattern: '*.dart').single,
              invalid,
            );
          }
          await cwd.writeAsString(lib.path);
          for (final bad in [
            '../ok\x00',
            '/ok\x00',
            './ok\x00',
            '.git/x\x00',
            'ok\x00ok\x00',
            'ok\x00partial',
          ]) {
            await records.writeAsString(bad);
            await expectLater(scoped().single, invalid);
          }
          await records.writeAsBytes([0xff, 0]);
          await expectLater(scoped().single, invalid);
        },
      );

      test(
        'bounds the full origin-relative UTF-8 name, not just the record',
        () async {
          final dir = await Directory('${home.path}/é').create();
          await cwd.writeAsString(dir.path);
          final record = 'a' * (environmentDiscoveryPathByteLimit - 2);
          await records.writeAsString('$record\x00');
          await expectLater(
            scoped(directory: '~/é', pattern: '*.dart').single,
            throwsA(_failure('search_path_overflow')),
          );
        },
      );

      test(
        'sorts only retained hits and validates the private extra hit',
        () async {
          const first = '\ufeffz.dart';
          for (final name in [first, 'b.dart', 'a.dart']) {
            await File('${lib.path}/$name').create();
          }
          const exact = '$first\x00ok\x00b.dart\x00';
          await records.writeAsString(exact);
          await action.writeAsString('s');
          final result = await scoped(pattern: '*.dart', limit: 2).single;
          expect(result.files.paths, ['pkg/lib/b.dart', 'pkg/lib/$first']);
          expect(result.files.complete, isTrue);
          await records.writeAsString('${exact}a.dart\x00');
          await pause.create();
          final capped = await afterCleanup(
            scoped(pattern: '*.dart', limit: 2),
          );
          expect(capped.files.paths, result.files.paths);
          expect(capped.files.truncated, isTrue);
          await pause.delete();
          await Link('${lib.path}/private.dart').create('a.dart');
          await records.writeAsString('${exact}private.dart\x00');
          await expectLater(
            scoped(pattern: '*.dart', limit: 2).single,
            invalidExtraHit,
          );
          await records.writeAsString('private.dart\x00');
          await expectLater(
            scoped().single,
            throwsA(_failure('path_alias_unsupported')),
          );
        },
      );

      test('rechecks an empty direct directory through settlement', () async {
        await records.writeAsString('');
        await rootFile('empty').create();
        await pause.create();
        final result = scoped().single;
        await waitForStart(rootFile('ready'));
        await lib.rename('${lib.path}-old');
        await lib.create();
        final rejected = expectLater(
          result,
          throwsA(_failure('search_scope_changed')),
        );
        await pause.delete();
        await rejected;
      });

      test(
        'home results and diagnostics never expose the native cwd',
        () async {
          final empty = await scoped(pattern: '*.dart').single;
          expect(empty.scope.render(), '~/pkg/lib');
          expect(empty.files.paths, isEmpty);
          await action.writeAsString('d');
          await expectLater(
            scoped(),
            emitsInOrder([
              emitsError(
                _failure('search_traversal_failed').having(
                  (e) => '${e.message} ${e.details}',
                  'diagnostic',
                  isNot(contains(home.path)),
                ),
              ),
              emitsDone,
            ]),
          );
        },
      );

      test('lazy re-probe rejects stale profiles before traversal', () async {
        await started.delete();
        final stream = scoped();
        await mode.writeAsString('v');
        expect(await started.exists(), isFalse);
        await expectLater(stream.single, throwsA(stale));
        expect(await started.exists(), isTrue);
        expect(await enumerating.exists(), isFalse);
      });

      test('binding retirement invalidates held external results', () async {
        await pause.create();
        final result = scoped().single;
        await waitForStart(enumerating);
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, environment);
        final rejected = expectLater(
          result,
          throwsA(_failure('environment_not_live')),
        );
        await pause.delete();
        await rejected;
      });
    });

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
          await expectLater(discover(limit: 1), invalid, reason: record);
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
          discover(limit: 1),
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

    test('a symlink cannot prove an extra matching path', () async {
      await Link(rootFile('alias').path).create('ok');
      await records.writeAsString('ok\x00alias\x00');
      await expectLater(discover(limit: 1), invalidExtraHit);
    });

    for (final limit in [2, 100]) {
      test('match ${limit + 1} stops and reaps a held enumeration', () async {
        final paths = await holdMatches(limit + 1);
        final result = await afterCleanup(
          provider.discoverFiles(id, request(profile, limit: limit)),
        );
        expect(result.paths, paths.take(limit).toList()..sort());
        expect(result.coverage, EnvironmentFileDiscoveryCoverage.matchLimit);
      });
    }
  });
}

GeneratedEnvironmentProvider _generated(
  GitWorktreeEnvironmentProvider provider,
) {
  final dispatcher = EnvironmentProviderServiceDispatcher(
    EnvironmentProviderServiceAdapter(provider),
  );
  addTearDown(dispatcher.close);
  return GeneratedEnvironmentProvider(
    providerId: provider.providerId,
    service: EnvironmentProviderServiceClient(_Channel(dispatcher)),
  );
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final EnvironmentProviderServiceDispatcher dispatcher;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    final response = await dispatcher.dispatch({
      'kind': 'request',
      'requestId': 1,
      'method': method,
      'payload': payload,
    });
    if (response['ok'] == true) return response['payload'];
    final error = response['error']! as Map;
    throw PluginRemoteFailure(
      code: error['code'] as String,
      message: error['message'] as String,
      details: Map<String, Object?>.from(error['details'] as Map),
      declaredFailureType: error['declaredFailureType'] as String?,
    );
  }
}

TypeMatcher<EnvironmentFailure> _failure(String code) =>
    isA<EnvironmentFailure>().having((error) => error.code, 'code', code);

String _content(
  int count, {
  bool complete = true,
  String name = 'ok',
  Set<int> neighbors = const {},
}) {
  final output = StringBuffer();
  void event(String type, Map<String, Object?> data) =>
      output.writeln(jsonEncode({'type': type, 'data': data}));
  final path = {'text': './$name'};
  final stats = {'matched_lines': count};
  if (count > 0 || neighbors.isNotEmpty) {
    event('begin', {'path': path});
    var offset = 0;
    for (var i = 1; i <= count + neighbors.length; i++) {
      final neighbor = neighbors.contains(i);
      final bytes = utf8.encode(neighbor ? 'row $i\n' : 'é--version\n');
      event(neighbor ? 'context' : 'match', {
        'path': {'bytes': base64.encode(utf8.encode(name))},
        'line_number': i,
        'absolute_offset': offset,
        'lines': {'bytes': base64.encode(bytes)},
        'submatches': [
          if (!neighbor)
            {
              'match': {'text': '--version'},
              'start': 2,
              'end': 11,
            },
        ],
      });
      offset += bytes.length;
    }
    if (complete) {
      event('end', {'path': path, 'binary_offset': null, 'stats': stats});
    }
  }
  if (complete) event('summary', {'stats': stats});
  return output.toString();
}
