@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../app/test/support/prepared_durable_git.dart';
import '../../../../../app/test/support/prepared_git_search.dart';

void main() {
  test(
    'stock Git searches its own checkout without a PTY helper',
    () async {
      final suite = PreparedDurableGit(
        Directory.current.parent.parent.parent.parent,
      );
      final checkout = await createGitRepository('adele-self-development-');
      await Directory('${checkout.path}/lib').create();
      await File(
        '${checkout.path}/.gitignore',
      ).writeAsString('ignored.txt\n.dart_tool/\n');
      await File(
        '${checkout.path}/lib/item.txt',
      ).writeAsString('needle in lib\n');
      await git(checkout, ['add', '.gitignore', 'lib']);
      await git(checkout, ['commit', '-m', 'Search inputs']);
      // The running host and both backends live inside the Project being opened.
      await suite.prepare(
        artifactRoot: await Directory(
          '${checkout.path}/.dart_tool/adele/desktop-plugins/snapshots',
        ).create(recursive: true),
      );

      Future<Project> open(AdeleRuntime runtime) =>
          runtime.lifecycle.openProject(
            sourceLocation: checkout.uri,
            provider: runtime.lifecycle.resolveProjectProvider(
              localDirectoryProviderId,
            ),
          );

      final runtime = await suite.start(
        MonotonicProductIdSource(seed: 'search'),
      );
      final project = await open(runtime);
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
      expect((await open(restarted)).id, project.id);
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
    },
    skip: stockSearchSkipReason,
  );
}

Matcher _failure(String code) =>
    isA<EnvironmentFailure>().having((failure) => failure.code, 'code', code);
