@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../app/test/support/prepared_durable_git.dart';

void main() {
  final required = Platform.environment['ADELE_REQUIRE_RIPGREP'] == '1';
  if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
    test(
      'stock search requires Linux x64',
      () => fail('Unsupported platform'),
      skip: !required,
    );
    return;
  }
  final suite = PreparedDurableGit(
    Directory.current.parent.parent.parent.parent,
  );
  late Directory checkout;
  late File helper;
  setUpAll(() async {
    checkout = await createGitRepository('adele-self-development-');
    for (final input in [
      'tools/git_pty_artifact.dart',
      'tools/desktop_artifact_cache.dart',
      'plugins/git/packages/backend/native/git_pty_helper.c',
      'plugins/git/packages/backend/native/search_launch.h',
    ]) {
      final destination = File.fromUri(checkout.uri.resolve(input));
      await destination.parent.create(recursive: true);
      await File.fromUri(
        suite.repository.uri.resolve(input),
      ).copy(destination.path);
    }
    await Directory('${checkout.path}/lib').create();
    await File(
      '${checkout.path}/.gitignore',
    ).writeAsString('ignored.txt\n.dart_tool/\n');
    await File(
      '${checkout.path}/lib/item.txt',
    ).writeAsString('needle in lib\n');
    await git(checkout, ['add', '.gitignore', 'lib']);
    await git(checkout, ['commit', '-m', 'Search inputs']);
    await suite.prepare(checkout: checkout);
    final deployment = suite.deployment;
    expect(
      deployment.installations.path,
      startsWith(
        '${checkout.path}/.dart_tool/adele/desktop-plugins/snapshots/',
      ),
    );
    final startup =
        jsonDecode(await deployment.arguments.readAsString()) as Map;
    final args = (startup[gitPluginId] as List).cast<String>();
    helper = File(args.first.substring('--pty-helper='.length));
    expect(helper.path, isNot(startsWith('${checkout.path}/')));
    expect(await helper.resolveSymbolicLinks(), helper.path);
  });

  Future<Project> open(AdeleRuntime runtime, Directory source) =>
      runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: runtime.lifecycle.resolveProjectProvider(
          localDirectoryProviderId,
        ),
      );

  test('prepared stock Git can search its own preparation checkout', () async {
    if (!required &&
        ![
          '/usr/bin/rg',
          '/usr/local/bin/rg',
        ].any((path) => File(path).existsSync())) {
      markTestSkipped(
        'Requires a compatible direct system ripgrep installation.',
      );
      return;
    }
    final runtime = await suite.start(MonotonicProductIdSource(seed: 'search'));
    final project = await open(runtime, checkout);
    final created = await runtime.lifecycle.createTask(
      projectId: project.id,
      title: 'Self development',
    );
    final id = created.environment.id;
    final live = await runtime.lifecycle.environmentRuntime.materialize(id);
    expect(live.provider, isA<GeneratedEnvironmentProvider>());
    final task = Directory.fromUri(
      checkout.uri.resolve(
        created.environment.providerState!['worktreeRelativePath']! as String,
      ),
    );
    await File('${task.path}/seed.txt').writeAsString('needle in Task\n');
    await File(
      '${task.path}/lib/ignored.txt',
    ).writeAsString('needle ignored\n');
    await File(
      '${checkout.path}/project.txt',
    ).writeAsString('needle outside Task\n');

    // Request only search facets, not arbitrary process or filesystem authority.
    final session = runtime.lifecycle.createSession(
      taskId: created.task.id,
      strategyId: registerGitTestStrategy(runtime.extensions),
    );
    final context = SessionModelToolHostContext(
      sessionId: session.id,
      environmentRuntime: runtime.lifecycle.environmentRuntime,
    );
    final description = await context
        .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
    final search = await context
        .requireHostService<AuthorizedEnvironmentSearchFacet>();
    final profile = await description.describeSearch();
    expect(profile.engine, 'ripgrep');
    if (Platform.environment['GITHUB_ACTIONS'] == 'true') {
      expect(profile.version, '14.1.1');
    }
    final files = EnvironmentFileDiscoveryRequest(
      expectedProfileId: profile.profileId,
      pattern: '**',
    );
    expect((await search.discoverFiles(files).single).paths, [
      '.gitignore',
      'lib/item.txt',
      'seed.txt',
    ]);
    EnvironmentContentSearchRequest query(
      EnvironmentSearchProfile profile, [
      String scope = '',
    ]) => EnvironmentContentSearchRequest(
      expectedProfileId: profile.profileId,
      pattern: 'needle',
      relativePath: scope,
    );
    final root = await search.searchContent(query(profile)).single;
    expect(root.matches.map((match) => match.path), [
      'lib/item.txt',
      'seed.txt',
    ]);
    final scoped = await search.searchContent(query(profile, 'lib')).single;
    expect(scoped.matches.single.path, 'lib/item.txt');
    await runtime.close();
    expect(live.validateBinding, throwsA(isA<ProviderUnavailable>()));

    final restarted = await suite.start(NoAllocationIds());
    expect((await open(restarted, checkout)).id, project.id);
    final restored = await restarted.lifecycle.environmentRuntime.materialize(
      id,
    );
    expect(
      restored.environment.providerState,
      created.environment.providerState,
    );
    final next = restored.provider as GeneratedEnvironmentProvider;
    final current = await next.describeSearch(id);
    expect(current.profileId, isNot(profile.profileId));
    await expectLater(
      next.discoverFiles(id, files).single,
      throwsA(_failure(environmentSearchProfileChangedCode)),
    );
    final persisted = await next
        .searchContent(id, query(current, 'seed.txt'))
        .single;
    expect(persisted.matches.single.snippet, 'needle in Task');
  });

  test(
    'peer shutdown retains the helper; missing or replaced bytes disable only helper operations',
    () async {
      final terminal = EnvironmentTerminalRequest(
        launchKind: EnvironmentTerminalLaunchKind.explicitProgram,
        program: '/usr/bin/true',
        arguments: const [],
        relativeWorkingDirectory: '',
        dimensions: EnvironmentTerminalDimensions(columns: 80, rows: 24),
      );
      final source = await createGitRepository('adele-helper-lifetime-');
      final runtime = await suite.start(
        MonotonicProductIdSource(seed: 'terminal'),
      );
      final peer = await suite.start(NoAllocationIds());
      await peer.close();
      final project = await open(runtime, source);
      final created = await runtime.lifecycle.createTask(
        projectId: project.id,
        title: 'Terminal',
      );
      final id = created.environment.id;
      final live = await runtime.lifecycle.environmentRuntime.materialize(id);
      final provider = live.provider as GeneratedEnvironmentProvider;
      expect(
        (await provider.openTerminal(id, terminal).last).completed!.exitCode,
        0,
      );
      final saved = await helper.rename('${helper.path}.saved');
      addTearDown(() => saved.rename(helper.path));
      for (final missing in [true, false]) {
        if (!missing) {
          await saved.copy(helper.path);
          // Still a working native executable, but no longer the prepared bytes.
          await helper.writeAsBytes([0], mode: FileMode.append);
        }
        await expectLater(
          provider.describeSearch(id),
          throwsA(_failure(environmentSearchUnavailableCode)),
        );
        await expectLater(
          provider.openTerminal(id, terminal).first,
          throwsA(_failure(environmentTerminalUnavailableCode)),
        );
        expect(
          (await provider.readFile(id, 'seed.txt')).text,
          'Original source commit.\n',
        );
      }
      final another = await runtime.lifecycle.createTask(
        projectId: project.id,
        title: 'No helper',
      );
      expect(another.environment.id, isNot(id));
    },
  );
}

Matcher _failure(String code) =>
    isA<EnvironmentFailure>().having((failure) => failure.code, 'code', code);
