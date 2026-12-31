@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:diff_viewer_contract/diff_viewer_contract.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../app/test/support/prepared_durable_git.dart';

void main() {
  final suite = PreparedDurableGit(
    Directory.current.parent.parent.parent.parent,
  );
  setUpAll(suite.prepare);

  for (final failure in [
    'missing anchor',
    'wrong branch',
    'detached HEAD',
    'unavailable commit',
  ]) {
    test('stock Task comparison fails closed for $failure', () async {
      final source = await createGitRepository('adele-git-anchor-failure-');
      final original = await suite.start(
        MonotonicProductIdSource(seed: 'anchor'),
      );
      final project = await original.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: original.lifecycle.resolveProjectProvider(
          localDirectoryProviderId,
        ),
      );
      final created = await original.lifecycle.createTask(
        projectId: project.id,
        title: 'Retained anchor failure',
      );
      final backing = original.lifecycle.existingDatabaseForProject(project)!;
      final anchor = gitAnchor(backing, created.environment.id);
      final baseline = anchor['baseline_commit']! as String;
      final worktree = Directory.fromUri(
        source.uri.resolve(
          created.environment.providerState!['worktreeRelativePath']! as String,
        ),
      );
      final progress = File('${worktree.path}/progress.txt');
      await progress.writeAsString('Task progress.\n');
      await git(worktree, ['add', 'progress.txt']);
      await git(worktree, ['commit', '-m', 'Later Task commit']);
      await git(source, [
        'commit',
        '--allow-empty',
        '-m',
        'Later source commit',
      ]);
      final session = original.lifecycle.createSession(
        taskId: created.task.id,
        strategyId: registerGitTestStrategy(original.extensions),
      );
      final initialBranch =
          created.environment.providerState!['branch']! as String;
      if (failure == 'missing anchor') {
        backing.executePluginTransaction([
          RelationalStatement(
            sql: 'DELETE FROM adele_git_task_anchors WHERE environment_id=:id',
            parameters: {':id': created.environment.id.value},
            expectedRows: 1,
          ),
        ]);
      } else if (failure == 'wrong branch') {
        await git(worktree, ['switch', '-c', 'feature/part-2']);
        await git(worktree, ['branch', '-d', initialBranch]);
      } else if (failure == 'detached HEAD') {
        await git(worktree, ['switch', '--detach']);
      }
      final head = await git(worktree, ['rev-parse', 'HEAD']);
      await progress.writeAsString('Staged progress.\n');
      await git(worktree, ['add', 'progress.txt']);
      await progress.writeAsString('Working progress.\n');
      await File('${worktree.path}/scratch.txt').writeAsString('Notes.\n');
      await original.close();
      final ids = NoAllocationIds();
      final reopened = await suite.start(ids);
      final reopenedProject = await reopened.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: reopened.lifecycle.resolveProjectProvider(
          localDirectoryProviderId,
        ),
      );
      final retainedSession = reopened.store
          .sessionsForTask(created.task.id)
          .single;
      expect(retainedSession.id, session.id);
      final authority = reopened.store.requireSessionAuthority(
        retainedSession.id,
      );
      expect(authority.environmentId, created.environment.id);
      final restored = await reopened.lifecycle.environmentRuntime.materialize(
        authority.environmentId,
      );
      expect(restored.environment.id, created.environment.id);
      expect(
        restored.environment.providerState,
        created.environment.providerState,
      );
      expect(
        (await restored.provider.readFile(
          created.environment.id,
          'progress.txt',
        )).text,
        'Working progress.\n',
      );
      final reopenedBacking = reopened.lifecycle.existingDatabaseForProject(
        reopenedProject,
      )!;
      if (failure == 'unavailable commit') {
        // Remove the exact originally stored loose object, not a guessed HEAD.
        final object = File(
          '${source.path}/.git/objects/${baseline.substring(0, 2)}/${baseline.substring(2)}',
        );
        expect(await object.exists(), isTrue);
        await object.delete();
      }
      final unstaged = await invokeChangeSet(
        reopened,
        retainedSession,
        (client) => client.snapshotUnstaged(),
      );
      const workingFiles = ['progress.txt', 'scratch.txt'];
      expect(
        unstaged.files.map((file) => file.relativePath),
        unorderedEquals(workingFiles),
      );
      final uncommitted = await invokeChangeSet(
        reopened,
        retainedSession,
        (client) => client.snapshotUncommitted(),
      );
      expect(uncommitted.staged.files.single.relativePath, 'progress.txt');
      expect(
        uncommitted.unstaged.files.map((file) => file.relativePath),
        unorderedEquals(workingFiles),
      );
      await expectLater(
        invokeChangeSet(
          reopened,
          retainedSession,
          (client) => client.snapshotTaskChanges(),
        ),
        throwsA(
          isA<ChangeSetFailure>().having(
            (error) => error.code,
            'code',
            switch (failure) {
              'wrong branch' => 'unexpected_branch',
              'detached HEAD' => 'detached_head',
              _ => 'baseline_unavailable',
            },
          ),
        ),
      );
      expect(
        reopenedBacking
            .queryPluginRows('SELECT * FROM adele_git_task_anchors', {})
            .map((row) => row.values),
        failure == 'missing anchor' ? isEmpty : equals([anchor]),
      );
      expect(
        reopened.store.environment(created.environment.id)!.providerState,
        isNot(contains('baselineCommit')),
      );
      expect(ids.calls, 0);
      expect(await git(worktree, ['rev-parse', 'HEAD']), head);
      if (failure == 'wrong branch') {
        expect(
          (await git(worktree, ['symbolic-ref', 'HEAD'])).trim(),
          'refs/heads/feature/part-2',
        );
        expect(
          await git(worktree, ['branch', '--list', initialBranch]),
          isEmpty,
        );
      } else if (failure == 'detached HEAD') {
        expect(await git(worktree, ['branch', '--show-current']), isEmpty);
      }
      expect(
        await git(worktree, ['show', ':progress.txt']),
        'Staged progress.\n',
      );
      expect(await progress.readAsString(), 'Working progress.\n');
      expect(
        await File('${worktree.path}/scratch.txt').readAsString(),
        'Notes.\n',
      );
    });
  }
}
