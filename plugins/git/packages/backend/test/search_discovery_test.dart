import 'dart:ffi';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('search-one');
  final other = EnvironmentId('search-two');
  final unavailable = _failure(environmentSearchUnavailableCode);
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

  Future<void> install() async {
    final result = await Process.run('cc', [
      '-DFIXTURE="${temp.path}"',
      'test/fixtures/search_probe.c',
      '-o',
      rg.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  Future<int> waitForStart() async {
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 2)) {
      if (await started.exists()) {
        final text = await started.readAsString();
        if (text.endsWith('\n')) return int.parse(text.trim());
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    fail('The probe was not started.');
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
    await provider.close();
    final replacement = createProvider([installation.path]);
    expect(
      (await replacement.describeSearch(id)).profileId,
      isNot(first.profileId),
    );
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

  for (final invalidation in ['checkout', 'rebind', 'installation']) {
    for (final incompatible in [false, true]) {
      test(
        'fences $invalidation during probe (incompatible: $incompatible)',
        () async {
          await install();
          await hold.create();
          if (incompatible) await mode.writeAsString('i');
          final discovery = provider.describeSearch(id);
          await waitForStart();
          final String code;
          switch (invalidation) {
            case 'checkout':
              await marker.writeAsString('gitdir: /elsewhere\n');
              code = 'git_checkout_changed';
            case 'rebind':
              provider.liveObjects.unbind(id);
              provider.liveObjects.bind(
                id,
                WorktreeEnvironment(environment.root),
              );
              code = 'environment_not_live';
            default:
              await rg.delete();
              code = 'search_installation_changed';
          }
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
        final pid = await waitForStart();
        if (close) await provider.close();
        await rejected.timeout(const Duration(seconds: 5));
        expect(await Directory('/proc/$pid').exists(), isFalse);
      },
    );
  }
}

TypeMatcher<EnvironmentFailure> _failure(String code) =>
    isA<EnvironmentFailure>().having((error) => error.code, 'code', code);
