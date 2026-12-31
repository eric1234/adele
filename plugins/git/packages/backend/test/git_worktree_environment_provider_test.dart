import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:git_backend/src/foreground_process.dart';
import 'package:git_backend/src/git_process_environment.dart';
import 'package:git_backend/src/git_task_anchor_schema.dart';
import 'package:test/test.dart';

void main() {
  test(
    'placement environment still strips routing without changing other variables',
    () {
      expect(
        gitProcessEnvironment(
          parentEnvironment: {
            'PATH': 'relative:/usr/bin',
            'HOME': '/fixture/home',
            'GIT_DIR': '/foreign',
            'GIT_WORK_TREE': '/foreign',
            'GIT_CONFIG_COUNT': '1',
            'GIT_CEILING_DIRECTORIES': '/fixture',
            'CUSTOM_VALUE': 'retained',
          },
        ),
        {
          'PATH': 'relative:/usr/bin',
          'HOME': '/fixture/home',
          'CUSTOM_VALUE': 'retained',
        },
      );
    },
  );

  test(
    'establishment captures a SHA-256 anchor outside provider state',
    () async {
      final container = await Directory.systemTemp.createTemp(
        'adele-git-sha256-',
      );
      addTearDown(() => container.delete(recursive: true));
      final source = await Directory('${container.path}/source').create();
      await _gitOutput(source, ['init', '--object-format=sha256']);
      await _gitOutput(source, ['config', 'user.name', 'ADELE Test']);
      await _gitOutput(source, [
        'config',
        'user.email',
        'adele@example.invalid',
      ]);
      await File('${source.path}/README.md').writeAsString('SHA-256 source\n');
      await _gitOutput(source, ['add', '.']);
      await _gitOutput(source, ['commit', '-m', 'Fixture']);
      final baseline = await _gitOutput(source, ['rev-parse', 'HEAD']);
      expect(baseline, matches(r'^[0-9a-f]{64}$'));
      final environment = _environment(
        source.uri,
        taskId: 'sha256-task',
        environmentId: 'sha256-environment',
        title: 'SHA-256',
      );
      final provider = GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      final established = await provider.establish(environment);
      _expectProviderState(environment, established.providerState);
      _expectInitialState(environment, established, baseline);
      await provider.close();
      final replacement = GitWorktreeEnvironmentProvider();
      addTearDown(replacement.close);
      final restored = await replacement.restore(
        _retainedEnvironment(environment, established.providerState),
      );
      expect(restored.providerState, established.providerState);
      expect(restored.initialState, isNull);
    },
  );

  test(
    'invalid initial plan never binds a live Environment and cleans prepared resources',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final provider = GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      final environment = _environment(
        fixture.source.uri,
        taskId: 'large-plan-task',
        environmentId: 'x' * environmentInitialStateByteLimit,
        title: 'Bounded plan',
      );
      final branches = await _branchNames(fixture.source);
      final inventory = await _gitInventory(fixture.source);
      await expectLater(
        provider.establish(environment),
        throwsA(_failureWithCode('worktree_establishment_failed')),
      );
      expect(provider.liveObjects.length, 0);
      expect(await _branchNames(fixture.source), branches);
      expect(await _gitInventory(fixture.source), inventory);
    },
  );

  test('establishes and restores Task-specific Git worktrees', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final LiveObjectRegistry<EnvironmentId, WorktreeEnvironment> liveObjects =
        LiveObjectRegistry<EnvironmentId, WorktreeEnvironment>();
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider(liveObjects: liveObjects);
    final LocalEnvironment first = _environment(
      fixture.source.uri,
      taskId: 'task-first',
      environmentId: 'environment-\tfirst',
      title: 'Build Parser Support',
    );

    final EnvironmentProviderResult firstResult = await generationA.establish(
      first,
    );
    _expectProviderState(first, firstResult.providerState);
    expect(firstResult.providerState['environmentId'], 'environment-\tfirst');
    _expectInitialState(
      first,
      firstResult,
      await _gitOutput(fixture.source, <String>['rev-parse', 'HEAD']),
    );
    final WorktreeEnvironment firstLive = liveObjects.resolve(first.id);
    final String retainedPath = firstLive.root.path;
    expect(retainedPath, isNot(fixture.source.path));
    expect(
      retainedPath,
      _worktreeRoot(fixture.source, firstResult.providerState).path,
    );
    expect(await Directory(retainedPath).exists(), isTrue);
    expect(
      (await generationA.readFile(first.id, 'README.md')).text,
      contains('fixture source'),
    );
    final EnvironmentDirectoryListing listing = await generationA.readDirectory(
      first.id,
      '',
    );
    expect(
      listing.entries.map((EnvironmentDirectoryEntry entry) => entry.name),
      containsAll(<String>['README.md', 'lib']),
    );
    final String branch = await _gitOutput(firstLive.root, <String>[
      'branch',
      '--show-current',
    ]);
    expect(branch, startsWith('adele-build-parser-support-'));

    final LocalEnvironment second = _environment(
      fixture.source.uri,
      taskId: 'task-second',
      environmentId: 'environment-second',
      title: 'Second Environment',
    );
    await generationA.establish(second);
    expect(liveObjects.length, 2);
    expect(liveObjects.resolve(second.id).root.path, isNot(retainedPath));

    await generationA.close();
    expect(liveObjects.length, 0);
    expect(await Directory(retainedPath).exists(), isTrue);

    final Environment durable = Environment(
      id: first.id,
      taskId: first.task.id,
      role: first.role,
      providerId: first.providerId,
      providerState: firstResult.providerState,
    );
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    final LocalEnvironment renamedTask = LocalEnvironment(
      project: first.task.project,
      task: Task(
        id: first.task.id,
        projectId: first.task.project.id,
        title: 'A Later Task Title',
      ),
      value: durable,
    );

    final Environment copiedState = Environment(
      id: EnvironmentId('environment-copied-state'),
      taskId: first.task.id,
      role: first.role,
      providerId: first.providerId,
      providerState: firstResult.providerState,
    );
    await expectLater(
      generationB.restore(
        LocalEnvironment(
          project: first.task.project,
          task: first.task.value,
          value: copiedState,
        ),
      ),
      throwsA(_failureWithCode('restore_environment_mismatch')),
    );

    final String sourceBranch = await _gitOutput(fixture.source, <String>[
      'branch',
      '--show-current',
    ]);
    final Environment sourceCheckoutState = Environment(
      id: first.id,
      taskId: first.task.id,
      role: first.role,
      providerId: first.providerId,
      providerState: <String, Object?>{
        ...firstResult.providerState,
        'worktreeRelativePath': '.',
        'branch': sourceBranch,
      },
    );
    await expectLater(
      generationB.restore(
        LocalEnvironment(
          project: first.task.project,
          task: first.task.value,
          value: sourceCheckoutState,
        ),
      ),
      throwsA(_failureWithCode('invalid_provider_state')),
    );

    final Environment legacyBaselineState = Environment(
      id: first.id,
      taskId: first.task.id,
      role: first.role,
      providerId: first.providerId,
      providerState: <String, Object?>{
        ...firstResult.providerState,
        'baselineCommit': 'HEAD',
      },
    );
    await expectLater(
      generationB.restore(
        LocalEnvironment(
          project: first.task.project,
          task: first.task.value,
          value: legacyBaselineState,
        ),
      ),
      throwsA(_failureWithCode('invalid_provider_state')),
    );

    final EnvironmentProviderResult restored = await generationB.restore(
      renamedTask,
    );

    expect(generationB.liveObjects.resolve(first.id).root.path, retainedPath);
    expect(restored.initialState, isNull);
    expect(
      identical(generationB.liveObjects.resolve(first.id), firstLive),
      isFalse,
    );
    expect(restored.providerState, firstResult.providerState);
    expect(
      (await generationB.readFile(first.id, 'README.md')).text,
      contains('fixture source'),
    );
    expect(
      await _gitOutput(Directory(retainedPath), <String>[
        'branch',
        '--show-current',
      ]),
      branch,
    );
  });

  test(
    'buffered execution selects exact established and restored worktrees',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final provider = GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      final environments = [
        _environment(
          fixture.source.uri,
          taskId: 'first-buffered-task',
          environmentId: 'first-buffered',
          title: 'First buffered',
        ),
        _environment(
          fixture.source.uri,
          taskId: 'second-buffered-task',
          environmentId: 'second-buffered',
          title: 'Second buffered',
        ),
      ];
      final states = <Map<String, Object?>>[];
      final roots = <String>[];
      final request = EnvironmentBufferedProcessRequest(
        program: 'git',
        arguments: ['rev-parse', '--show-toplevel'],
        relativeWorkingDirectory: '',
        timeoutSeconds: 10,
        stdinBase64: '',
      );
      for (final environment in environments) {
        states.add((await provider.establish(environment)).providerState);
        final root = provider.liveObjects.resolve(environment.id).root.path;
        roots.add(root);
        final result = await provider.runBufferedProcess(
          environment.id,
          request,
        );
        expect(result.exitCode, 0);
        expect(result.stderrBase64, '');
        expect(
          decodeEnvironmentProcessBytes(
            result.stdoutBase64,
            maximumBytes: environmentBufferedProcessStdoutLimit,
          ),
          utf8.encode('$root\n'),
        );
      }
      expect(roots[0], isNot(roots[1]));
      await provider.close();
      final restored = GitWorktreeEnvironmentProvider();
      addTearDown(restored.close);
      await restored.restore(_retainedEnvironment(environments[1], states[1]));
      final result = await restored.runBufferedProcess(
        environments[1].id,
        request,
      );
      expect(
        decodeEnvironmentProcessBytes(
          result.stdoutBase64,
          maximumBytes: environmentBufferedProcessStdoutLimit,
        ),
        utf8.encode('${roots[1]}\n'),
      );
      await expectLater(
        restored.runBufferedProcess(environments[0].id, request),
        throwsA(_failureWithCode('environment_not_live')),
      );
      expect(await Directory(roots[0]).exists(), isTrue);
      expect(await Directory(roots[1]).exists(), isTrue);
    },
  );

  test(
    'buffered execution rejects missing replaced and nearer checkout markers',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final source = await Directory(
        '${fixture.source.path}/selected/deep',
      ).create(recursive: true);
      await File('${source.path}/file').writeAsString('selected\n');
      await _gitOutput(fixture.source, ['add', '.']);
      await _gitOutput(fixture.source, ['commit', '-m', 'Scoped fixture']);
      final environment = _environment(
        source.uri,
        taskId: 'checkout-task',
        environmentId: 'checkout-environment',
        title: 'Checkout identity',
      );
      final provider = GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      final established = await provider.establish(environment);
      final root = _worktreeRoot(source, established.providerState);
      final selected = provider.liveObjects.resolve(environment.id).root;
      final marker = File('${root.path}/.git');
      final retained = await marker.readAsString();
      final launched = File('${selected.path}/launched');
      final probe = EnvironmentBufferedProcessRequest(
        program: '/bin/sh',
        arguments: ['-c', 'printf launched > launched'],
        relativeWorkingDirectory: '',
        timeoutSeconds: 5,
        stdinBase64: '',
      );
      Future<void> rejected() async {
        await expectLater(
          provider.runBufferedProcess(environment.id, probe),
          throwsA(_failureWithCode('git_checkout_changed')),
        );
        expect(await launched.exists(), isFalse);
      }

      await marker.delete();
      await rejected();
      await marker.writeAsString('gitdir: /missing/metadata\n');
      await rejected();
      await marker.writeAsString(retained);
      final markerCopy = File('${fixture.container.path}/marker-copy');
      await markerCopy.writeAsString(retained);
      await marker.delete();
      await Link(marker.path).create(markerCopy.path);
      await rejected();
      await Link(marker.path).delete();
      await marker.writeAsString(retained);
      for (final nearer in [selected, selected.parent]) {
        await _gitOutput(nearer, ['init']);
        await rejected();
        await Directory('${nearer.path}/.git').delete(recursive: true);
      }
      final admitted = await provider.runBufferedProcess(environment.id, probe);
      expect(admitted.exitCode, 0);
      expect(await launched.readAsString(), 'launched');
      await launched.delete();
      await expectLater(
        provider.runBufferedProcess(
          environment.id,
          EnvironmentBufferedProcessRequest(
            program: '/bin/rm',
            arguments: [marker.path],
            relativeWorkingDirectory: '',
            timeoutSeconds: 5,
            stdinBase64: '',
          ),
        ),
        throwsA(_failureWithCode('git_checkout_changed')),
      );
      expect(
        await marker.exists(),
        isFalse,
        reason:
            'The post-execution check fences publication, not already executed effects.',
      );
      await marker.writeAsString(retained);
      expect(
        (await provider.runBufferedProcess(environment.id, probe)).exitCode,
        0,
      );
    },
    skip: !Platform.isLinux ? 'Buffered execution is Linux-only.' : false,
  );

  test(
    'prepares independent anchors once and never replays them on restoration',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final generationA = GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final first = _environment(
        fixture.source.uri,
        taskId: 'task-baselines',
        environmentId: 'first-baseline',
        title: 'Independent baselines',
      );
      final firstResult = await generationA.establish(first);
      final firstState = firstResult.providerState;
      final firstLive = generationA.liveObjects.resolve(first.id);
      final baselineA = await _gitOutput(fixture.source, ['rev-parse', 'HEAD']);
      _expectInitialState(first, firstResult, baselineA);

      await File(
        '${firstLive.root.path}/README.md',
      ).writeAsString('Task commit\n');
      await _gitOutput(firstLive.root, ['add', 'README.md']);
      await _gitOutput(firstLive.root, ['commit', '-m', 'Task work']);
      final taskHead = await _gitOutput(firstLive.root, ['rev-parse', 'HEAD']);
      expect(taskHead, isNot(baselineA));
      _expectInitialState(first, firstResult, baselineA);

      await File(
        '${fixture.source.path}/README.md',
      ).writeAsString('New baseline\n');
      await _gitOutput(fixture.source, ['add', 'README.md']);
      await _gitOutput(fixture.source, [
        'commit',
        '-m',
        'Advance Project source',
      ]);
      final baselineB = await _gitOutput(fixture.source, ['rev-parse', 'HEAD']);
      final second = LocalEnvironment(
        project: first.task.project,
        task: first.task.value,
        value: Environment(
          id: EnvironmentId('second-baseline'),
          taskId: first.task.id,
          role: EnvironmentRole.additional,
          providerId: first.providerId,
          providerState: null,
        ),
      );
      final secondResult = await generationA.establish(second);
      final secondState = secondResult.providerState;
      final secondLive = generationA.liveObjects.resolve(second.id);
      expect(baselineB, isNot(baselineA));
      _expectInitialState(second, secondResult, baselineB);
      expect(secondState['branch'], isNot(firstState['branch']));
      _expectInitialState(first, firstResult, baselineA);
      _expectProviderState(first, firstState);
      _expectProviderState(second, secondState);

      await generationA.close();
      expect(generationA.liveObjects.contains(first.id), isFalse);
      expect(
        () => generationA.readFile(first.id, 'README.md'),
        throwsA(_failureWithCode('environment_provider_closed')),
      );
      final generationB = GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      for (final entry in [
        (first, firstState, firstLive),
        (second, secondState, secondLive),
      ]) {
        final restored = await generationB.restore(
          _retainedEnvironment(entry.$1, entry.$2),
        );
        final live = generationB.liveObjects.resolve(entry.$1.id);
        expect(restored.providerState, entry.$2);
        expect(restored.initialState, isNull);
        expect(live.root.path, entry.$3.root.path);
        expect(identical(live, entry.$3), isFalse);
      }
      expect(await _gitOutput(firstLive.root, ['rev-parse', 'HEAD']), taskHead);
      expect(
        (await generationB.readFile(first.id, 'README.md')).text,
        'Task commit\n',
      );
      expect(
        (await generationB.readFile(second.id, 'README.md')).text,
        'New baseline\n',
      );
      final created = await generationB.createTextFile(
        first.id,
        'local.txt',
        'local\n',
      );
      final replaced = await generationB.replaceExistingTextFile(
        first.id,
        'local.txt',
        'edited\n',
        created.revision,
      );
      expect(
        (await generationB.readFile(first.id, 'local.txt')).revision,
        replaced.revision,
      );
      _expectInitialState(first, firstResult, baselineA);
      _expectInitialState(second, secondResult, baselineB);
    },
  );

  test('allocates distinct resources for colliding Environment IDs', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider provider =
        GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final LocalEnvironment first = _environment(
      fixture.source.uri,
      taskId: 'task-collision-first',
      environmentId: 'environment-aaaag2vvb02tcd5ge7aj',
      title: 'Colliding Resources',
    );
    final LocalEnvironment second = _environment(
      fixture.source.uri,
      taskId: 'task-collision-second',
      environmentId: 'environment-aaaa1foa721piuycf72w',
      title: 'Colliding Resources',
    );

    final EnvironmentProviderResult firstResult = await provider.establish(
      first,
    );
    final EnvironmentProviderResult secondResult = await provider.establish(
      second,
    );
    final String firstBranch = firstResult.providerState['branch']! as String;
    final String secondBranch = secondResult.providerState['branch']! as String;
    final String firstPath = _worktreeRoot(
      fixture.source,
      firstResult.providerState,
    ).path;
    final String secondPath = _worktreeRoot(
      fixture.source,
      secondResult.providerState,
    ).path;

    expect(secondBranch, '$firstBranch-2');
    expect(secondPath, '$firstPath-2');
    expect(provider.liveObjects.length, 2);
    expect(provider.liveObjects.resolve(first.id).root.path, firstPath);
    expect(provider.liveObjects.resolve(second.id).root.path, secondPath);
    expect(
      (await provider.readFile(first.id, 'README.md')).text,
      contains('fixture source'),
    );
    expect(
      (await provider.readFile(second.id, 'README.md')).text,
      contains('fixture source'),
    );
  });

  test('restores when a tag has the provider branch name', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-branch-tag',
      environmentId: 'environment-branch-tag',
      title: 'Branch Tag Ambiguity',
    );

    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    final WorktreeEnvironment firstLive = generationA.liveObjects.resolve(
      environment.id,
    );
    final String branch = await _gitOutput(firstLive.root, <String>[
      'branch',
      '--show-current',
    ]);
    await _gitOutput(fixture.source, <String>['tag', branch, 'HEAD']);
    expect(
      await _gitOutput(firstLive.root, <String>[
        'symbolic-ref',
        '--quiet',
        '--short',
        'HEAD',
      ]),
      'heads/$branch',
    );
    await generationA.close();
    final Environment durable = Environment(
      id: environment.id,
      taskId: environment.task.id,
      role: environment.role,
      providerId: environment.providerId,
      providerState: established.providerState,
    );
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);

    await generationB.restore(
      LocalEnvironment(
        project: environment.task.project,
        task: environment.task.value,
        value: durable,
      ),
    );

    final WorktreeEnvironment restored = generationB.liveObjects.resolve(
      environment.id,
    );
    expect(
      await _gitOutput(restored.root, <String>['branch', '--show-current']),
      branch,
    );
    expect(
      (await generationB.readFile(environment.id, 'README.md')).text,
      contains('fixture source'),
    );
  });

  test(
    'preserves a trailing-space repository path across restore',
    () async {
      final ({Directory container, Directory source}) fixture =
          await _createRepository(sourceDirectoryName: 'repo ');
      addTearDown(() => fixture.container.delete(recursive: true));
      expect(fixture.source.path, endsWith(' '));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-trailing-space',
        environmentId: 'environment-trailing-space',
        title: 'Trailing Space Repository',
      );

      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      _expectProviderState(environment, established.providerState);
      expect(
        generationA.liveObjects.resolve(environment.id).root.path,
        _worktreeRoot(fixture.source, established.providerState).path,
      );
      expect(
        (await generationA.readFile(environment.id, 'README.md')).text,
        contains('fixture source'),
      );
      await generationA.close();

      final Environment durable = Environment(
        id: environment.id,
        taskId: environment.task.id,
        role: environment.role,
        providerId: environment.providerId,
        providerState: established.providerState,
      );
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await generationB.restore(
        LocalEnvironment(
          project: environment.task.project,
          task: environment.task.value,
          value: durable,
        ),
      );

      expect(
        (await generationB.readFile(environment.id, 'README.md')).text,
        contains('fixture source'),
      );
    },
    skip: Platform.isWindows
        ? 'Windows does not support trailing-space directory names.'
        : false,
  );

  test(
    'preserves a trailing-carriage-return repository path across restore',
    () async {
      final ({Directory container, Directory source}) fixture =
          await _createRepository(sourceDirectoryName: 'repo\r');
      addTearDown(() => fixture.container.delete(recursive: true));
      expect(fixture.source.path, endsWith('\r'));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-trailing-carriage-return',
        environmentId: 'environment-trailing-carriage-return',
        title: 'Trailing Carriage Return Repository',
      );

      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      _expectProviderState(environment, established.providerState);
      expect(
        generationA.liveObjects.resolve(environment.id).root.path,
        _worktreeRoot(fixture.source, established.providerState).path,
      );
      expect(
        (await generationA.readFile(environment.id, 'README.md')).text,
        contains('fixture source'),
      );
      await generationA.close();

      final Environment durable = Environment(
        id: environment.id,
        taskId: environment.task.id,
        role: environment.role,
        providerId: environment.providerId,
        providerState: established.providerState,
      );
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await generationB.restore(
        LocalEnvironment(
          project: environment.task.project,
          task: environment.task.value,
          value: durable,
        ),
      );

      expect(
        (await generationB.readFile(environment.id, 'README.md')).text,
        contains('fixture source'),
      );
    },
    skip: Platform.isWindows
        ? 'Windows does not support trailing-carriage-return directory names.'
        : false,
  );

  test('preserves a Project source subdirectory across restore', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    await File('${fixture.source.path}/outside.txt').writeAsString('outside');
    final Directory projectSource = Directory(
      '${fixture.source.path}/project-source',
    );
    await projectSource.create();
    await File('${projectSource.path}/inside.txt').writeAsString('inside');
    await _gitOutput(fixture.source, <String>['add', '.']);
    await _gitOutput(fixture.source, <String>[
      'commit',
      '-m',
      'Add scoped Project source',
    ]);
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    final LocalEnvironment environment = _environment(
      projectSource.uri,
      taskId: 'task-scoped-source',
      environmentId: 'environment-scoped-source',
      title: 'Scoped source',
    );

    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    final WorktreeEnvironment firstLive = generationA.liveObjects.resolve(
      environment.id,
    );
    _expectProviderState(
      environment,
      established.providerState,
      sourceRelativePath: 'project-source',
    );
    final Directory worktreeRoot = _worktreeRoot(
      projectSource,
      established.providerState,
    );
    expect(
      firstLive.root.path,
      '${worktreeRoot.path}${Platform.pathSeparator}project-source',
    );
    expect(
      (await generationA.readFile(environment.id, 'inside.txt')).text,
      'inside',
    );
    await expectLater(
      generationA.readFile(environment.id, 'outside.txt'),
      throwsA(_failureWithCode('not_found')),
    );
    final EnvironmentDirectoryListing listing = await generationA.readDirectory(
      environment.id,
      '',
    );
    expect(
      listing.entries.map((EnvironmentDirectoryEntry entry) => entry.name),
      <String>['inside.txt'],
    );

    await generationA.close();
    final Environment durable = Environment(
      id: environment.id,
      taskId: environment.task.id,
      role: environment.role,
      providerId: environment.providerId,
      providerState: established.providerState,
    );
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    final LocalEnvironment retained = LocalEnvironment(
      project: environment.task.project,
      task: environment.task.value,
      value: durable,
    );
    await firstLive.root.delete(recursive: true);
    await expectLater(
      generationB.restore(retained),
      throwsA(_failureWithCode('restore_source_scope_missing')),
    );
    expect(await firstLive.root.exists(), isFalse);
    final Link redirectedScope = Link(firstLive.root.path);
    await redirectedScope.create(worktreeRoot.path);
    await expectLater(
      generationB.restore(retained),
      throwsA(_failureWithCode('restore_source_scope_missing')),
    );
    await redirectedScope.delete();

    final Directory outsideScope = Directory(
      '${fixture.container.path}/outside-scope',
    );
    await outsideScope.create();
    await File('${outsideScope.path}/inside.txt').writeAsString('escaped');
    final Link escapedScope = Link(firstLive.root.path);
    await escapedScope.create(outsideScope.path);
    await expectLater(
      generationB.restore(retained),
      throwsA(_failureWithCode('restore_source_scope_missing')),
    );
    await escapedScope.delete();
    await firstLive.root.create();
    await File('${firstLive.root.path}/inside.txt').writeAsString('inside');

    await generationB.restore(retained);

    expect(
      generationB.liveObjects.resolve(environment.id).root.path,
      firstLive.root.path,
    );
    expect(
      (await generationB.readFile(environment.id, 'inside.txt')).text,
      'inside',
    );
    await expectLater(
      generationB.readFile(environment.id, 'outside.txt'),
      throwsA(_failureWithCode('not_found')),
    );
  });

  test('places storage under the canonical selected Project source', () async {
    final fixture = await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final Directory selectedSource = Directory('${fixture.source.path}/lib');
    final Link alias = Link('${fixture.container.path}/source-alias');
    await alias.create(selectedSource.path);
    final LocalEnvironment environment = _environment(
      Directory(alias.path).uri,
      taskId: 'task-canonical',
      environmentId: 'environment-canonical',
      title: 'Canonical source',
    );
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationA.close);
    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    _expectProviderState(
      environment,
      established.providerState,
      sourceRelativePath: 'lib',
    );
    final Directory worktree = _worktreeRoot(
      selectedSource,
      established.providerState,
    );
    expect(
      generationA.liveObjects.resolve(environment.id).root.path,
      '${worktree.path}/lib',
    );
    expect(
      await Directory('${selectedSource.path}/.adele/worktrees').exists(),
      isTrue,
    );
    expect(await Directory('${fixture.source.path}/.adele').exists(), isFalse);
    await generationA.close();
    await alias.delete();
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    final EnvironmentProviderResult restored = await generationB.restore(
      _retainedEnvironment(
        environment,
        established.providerState,
        sourceLocation: selectedSource.uri,
      ),
    );
    expect(restored.providerState, established.providerState);
    expect(
      (await generationB.readFile(environment.id, 'main.dart')).text,
      'void main() {}\n',
    );
  });

  for (final String scope in <String>['', 'project-source']) {
    test(
      'restores ${scope.isEmpty ? 'root' : 'scoped'} source after a branch change and repository move',
      () async {
        final fixture = await _createRepository();
        addTearDown(() => fixture.container.delete(recursive: true));
        final Directory selectedSource = scope.isEmpty
            ? fixture.source
            : Directory('${fixture.source.path}/$scope');
        if (scope.isNotEmpty) {
          await selectedSource.create();
          await File(
            '${selectedSource.path}/README.md',
          ).writeAsString('scoped source\n');
          await _gitOutput(fixture.source, <String>['add', '.']);
          await _gitOutput(fixture.source, <String>[
            'commit',
            '-m',
            'Add scoped source',
          ]);
        }
        final LocalEnvironment environment = _environment(
          selectedSource.uri,
          taskId: 'task-moved',
          environmentId: 'environment-moved',
          title: 'Moved repository',
        );
        final GitWorktreeEnvironmentProvider generationA =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationA.close);
        final EnvironmentProviderResult established = await generationA
            .establish(environment);
        final Map<String, Object?> state = Map<String, Object?>.of(
          established.providerState,
        );
        _expectProviderState(environment, state, sourceRelativePath: scope);
        final Directory oldWorktree = _worktreeRoot(selectedSource, state);
        final Directory oldLiveRoot = generationA.liveObjects
            .resolve(environment.id)
            .root;
        expect(
          oldLiveRoot.path,
          scope.isEmpty ? oldWorktree.path : '${oldWorktree.path}/$scope',
        );
        await _gitOutput(oldWorktree, ['switch', '-c', 'feature/part-2']);
        await _gitOutput(oldWorktree, [
          'branch',
          '-d',
          state['branch']! as String,
        ]);
        await _gitOutput(oldWorktree, <String>[
          'commit',
          '--allow-empty',
          '-m',
          'Advance retained branch',
        ]);
        final String retainedHead = await _gitOutput(oldWorktree, <String>[
          'rev-parse',
          'HEAD',
        ]);
        await _gitOutput(fixture.source, <String>[
          'commit',
          '--allow-empty',
          '-m',
          'Advance source branch',
        ]);
        final baseline =
            established.initialState!.inserts.single.parameters[':baseline'];
        expect(retainedHead, isNot(baseline));
        expect(
          await _gitOutput(fixture.source, <String>['rev-parse', 'HEAD']),
          isNot(baseline),
        );
        await File(
          '${oldLiveRoot.path}/README.md',
        ).writeAsString('retained uncommitted content\n');
        await generationA.createTextFile(
          environment.id,
          'untracked.txt',
          'retained untracked content\n',
        );
        await generationA.close();
        expect(generationA.liveObjects.length, 0);

        final Directory movedRepository = await fixture.source.rename(
          '${fixture.container.path}/moved repository',
        );
        final Directory movedSource = scope.isEmpty
            ? movedRepository
            : Directory('${movedRepository.path}/$scope');
        final Directory movedWorktree = _worktreeRoot(movedSource, state);
        expect(
          await Directory('${movedRepository.path}/.git').exists(),
          isTrue,
        );
        expect(await Directory('${movedSource.path}/.adele').exists(), isTrue);
        expect(await oldWorktree.exists(), isFalse);
        expect(await movedWorktree.exists(), isTrue);
        final String before = await _gitOutput(movedRepository, <String>[
          'worktree',
          'list',
          '--porcelain',
          '-z',
        ]);
        expect(
          before.split('\u0000'),
          contains('worktree ${oldWorktree.path}'),
        );
        expect(
          before.split('\u0000'),
          isNot(contains('worktree ${movedWorktree.path}')),
        );

        final GitWorktreeEnvironmentProvider generationB =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationB.close);
        final LocalEnvironment retained = _retainedEnvironment(
          environment,
          state,
          sourceLocation: movedSource.uri,
        );
        expect(retained.task.project.id, environment.task.project.id);
        expect(
          retained.task.project.sourceLocation,
          isNot(environment.task.project.sourceLocation),
        );
        final EnvironmentProviderResult restored = await generationB.restore(
          retained,
        );
        expect(restored.providerState, state);
        expect(established.providerState, state);
        expect(generationB.liveObjects.length, 1);
        expect(restored.initialState, isNull);
        expect(
          generationB.liveObjects.resolve(environment.id).root.path,
          scope.isEmpty ? movedWorktree.path : '${movedWorktree.path}/$scope',
        );
        expect(
          (await generationB.readFile(environment.id, 'README.md')).text,
          'retained uncommitted content\n',
        );
        expect(
          (await generationB.readFile(environment.id, 'untracked.txt')).text,
          'retained untracked content\n',
        );
        expect(
          await _gitOutput(movedWorktree, <String>['symbolic-ref', 'HEAD']),
          'refs/heads/feature/part-2',
        );
        expect(
          await _branchNames(movedRepository),
          isNot(contains(state['branch'])),
        );
        expect(
          await _gitOutput(movedWorktree, <String>['rev-parse', 'HEAD']),
          retainedHead,
        );
        expect(
          await _gitOutput(movedWorktree, <String>[
            'rev-parse',
            '--verify',
            '$baseline^{commit}',
          ]),
          baseline,
        );
        final String after = await _gitOutput(movedRepository, <String>[
          'worktree',
          'list',
          '--porcelain',
          '-z',
        ]);
        expect(
          after.split('\u0000'),
          contains('worktree ${movedWorktree.path}'),
        );
        expect(
          after.split('\u0000'),
          isNot(contains('worktree ${oldWorktree.path}')),
        );
        expect(await oldWorktree.exists(), isFalse);
      },
    );
  }

  test('strictly rejects malformed or unsupported provider state', () async {
    final fixture = await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationA.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-schema',
      environmentId: 'environment-schema',
      title: 'Schema validation',
    );
    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    final Map<String, Object?> state = established.providerState;
    _expectProviderState(environment, state);
    await generationA.close();
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    final Map<String, Map<String, Object?>?>
    malformed = <String, Map<String, Object?>?>{
      'absent state': null,
      'empty state': <String, Object?>{},
      for (final String field in state.keys)
        'missing $field': Map<String, Object?>.of(state)..remove(field),
      for (final String field in state.keys)
        for (final Object? value in <Object?>[
          null,
          true,
          <Object?>[],
          <String, Object?>{},
        ])
          '$field type ${value.runtimeType}': <String, Object?>{
            ...state,
            field: value,
          },
      for (final Object version in <Object>[0, 1, 3, 2.0, '2'])
        'version $version (${version.runtimeType})': <String, Object?>{
          ...state,
          'schemaVersion': version,
        },
      for (final String field in state.keys.where(
        (String field) => field != 'schemaVersion',
      ))
        '$field integer': <String, Object?>{...state, field: 2},
      for (final String field in <String>[
        'environmentId',
        'worktreeRelativePath',
        'branch',
      ])
        '$field empty': <String, Object?>{...state, field: ''},
      for (final String field in <String>[
        'sourcePath',
        'repositoryPath',
        'commonGitDirectory',
        'worktreePath',
        'baselineCommit',
        'unexpected',
      ])
        'extra $field': <String, Object?>{...state, field: fixture.source.path},
      for (final String field in <String>[
        'sourceRelativePath',
        'worktreeRelativePath',
      ])
        for (final String path in <String>[
          '/absolute/path',
          'C:/absolute/path',
          r'C:\absolute\path',
          r'\\server\share',
          '..',
          '../outside',
          'inside/../outside',
          '.',
          './inside',
          'inside/./child',
          'inside//child',
          'inside/',
          r'inside\child',
          'inside\u0000child',
        ])
          '$field path $path': <String, Object?>{...state, field: path},
      for (final String path in <String>[
        '.adele',
        '.adele/worktrees',
        '.adele/worktrees/',
        '.adele/worktrees/flat/nested',
        '.adele/other/flat',
        'other/worktrees/flat',
        '.adele/worktrees/../flat',
        '.adele/worktrees/./flat',
        '.adele//worktrees/flat',
        r'.adele\worktrees\flat',
      ])
        'worktree shape $path': <String, Object?>{
          ...state,
          'worktreeRelativePath': path,
        },
      for (final String branch in <String>[
        'HEAD',
        '-option',
        '/branch',
        'branch/',
        'branch//child',
        'branch..name',
        'branch.lock',
        'branch name',
        'branch@{1}',
        r'branch\name',
        'branch:name',
        'branch~name',
        'branch^name',
        'branch?name',
        'branch[name',
        'branch\nname',
      ])
        'branch $branch': <String, Object?>{...state, 'branch': branch},
      'legacy v1 with exact baseline': {
        ...state,
        'schemaVersion': 1,
        'baselineCommit':
            established.initialState!.inserts.single.parameters[':baseline'],
      },
    };
    final String inventory = await _gitOutput(fixture.source, <String>[
      'worktree',
      'list',
      '--porcelain',
      '-z',
    ]);
    for (final entry in malformed.entries) {
      await expectLater(
        generationB.restore(_retainedEnvironment(environment, entry.value)),
        throwsA(_failureWithCode('invalid_provider_state')),
        reason: entry.key,
      );
      expect(generationB.liveObjects.length, 0, reason: entry.key);
    }
    expect(
      await _gitOutput(fixture.source, <String>[
        'worktree',
        'list',
        '--porcelain',
        '-z',
      ]),
      inventory,
    );
    expect(
      (await generationB.restore(
        _retainedEnvironment(environment, state),
      )).providerState,
      state,
    );
  });

  test(
    'rejects a changed Project source scope without binding or relocation',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-scope-mismatch',
        environmentId: 'environment-scope-mismatch',
        title: 'Source scope mismatch',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      await generationA.close();
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await expectLater(
        generationB.restore(
          _retainedEnvironment(
            environment,
            established.providerState,
            sourceLocation: Directory('${fixture.source.path}/lib').uri,
          ),
        ),
        throwsA(_failureWithCode('restore_source_mismatch')),
      );
      expect(generationB.liveObjects.length, 0);
      expect(
        await Directory('${fixture.source.path}/lib/.adele').exists(),
        isFalse,
      );
      expect(
        await _worktreeRoot(fixture.source, established.providerState).exists(),
        isTrue,
      );
    },
  );

  test('does not recreate a missing retained worktree', () async {
    final fixture = await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationA.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-missing',
      environmentId: 'environment-missing',
      title: 'Missing worktree',
    );
    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    final Directory root = _worktreeRoot(
      fixture.source,
      established.providerState,
    );
    await generationA.close();
    await root.delete(recursive: true);
    final String inventory = await _gitOutput(fixture.source, <String>[
      'worktree',
      'list',
      '--porcelain',
      '-z',
    ]);
    final List<String> branches = await _branchNames(fixture.source);
    final GitWorktreeEnvironmentProvider generationB =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    await expectLater(
      generationB.restore(
        _retainedEnvironment(environment, established.providerState),
      ),
      throwsA(_failureWithCode('restore_worktree_missing')),
    );
    expect(generationB.liveObjects.length, 0);
    expect(await root.exists(), isFalse);
    expect(await _branchNames(fixture.source), branches);
    expect(
      await _gitOutput(fixture.source, <String>[
        'worktree',
        'list',
        '--porcelain',
        '-z',
      ]),
      inventory,
    );
  });

  for (final change in [
    'rename',
    'switch and delete',
    'sibling reuse',
    'detach',
    'paused rebase',
  ]) {
    test('restores the same edited checkout after $change', () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final generationA = GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final environment = _environment(
        fixture.source.uri,
        taskId: 'task-branch',
        environmentId: 'environment-branch',
        title: 'Follow-up work',
      );
      final state = (await generationA.establish(environment)).providerState;
      final root = _worktreeRoot(fixture.source, state);
      final original = state['branch']! as String;
      await generationA.close();
      const next = 'feature/part-2';
      if (change == 'rename') {
        await _gitOutput(root, ['branch', '-m', next]);
      } else if (change == 'detach') {
        await _gitOutput(root, ['switch', '--detach']);
      } else if (change == 'paused rebase') {
        await File('${root.path}/README.md').writeAsString('first part\n');
        await _gitOutput(root, ['commit', '-am', 'First part']);
        // Stop after replaying the commit, while Git still owns detached HEAD.
        final paused = await Process.run('git', [
          '-C',
          root.path,
          'rebase',
          '--exec',
          'false',
          'HEAD^',
        ]);
        expect(paused.exitCode, isNot(0));
      } else {
        await _gitOutput(root, ['switch', '-c', next]);
        await _gitOutput(root, ['branch', '-d', original]);
        if (change == 'sibling reuse') {
          await _gitOutput(root, [
            'worktree',
            'add',
            '-b',
            original,
            '${fixture.container.path}/sibling',
            'HEAD',
          ]);
        }
      }
      await File('${root.path}/README.md').writeAsString('unfinished work\n');
      final inventory = await _gitInventory(fixture.source);
      final branches = await _branchNames(fixture.source);
      final generationB = GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      final restored = await generationB.restore(
        _retainedEnvironment(environment, state),
      );
      expect(restored.providerState, state);
      expect(restored.initialState, isNull);
      expect(
        generationB.liveObjects.resolve(environment.id).root.path,
        root.path,
      );
      expect(
        (await generationB.readFile(environment.id, 'README.md')).text,
        'unfinished work\n',
      );
      expect(
        await _gitOutput(root, ['rev-parse', '--symbolic-full-name', 'HEAD']),
        change == 'detach' || change == 'paused rebase'
            ? 'HEAD'
            : 'refs/heads/$next',
      );
      expect(await _gitInventory(fixture.source), inventory);
      expect(await _branchNames(fixture.source), branches);
      if (change == 'paused rebase') {
        await _gitOutput(root, ['rebase', '--quit']);
      }
    });
  }

  test('does not treat an unborn HEAD as a detached commit', () async {
    final fixture = await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final environment = _environment(
      fixture.source.uri,
      taskId: 'task-unborn',
      environmentId: 'environment-unborn',
      title: 'Invalid HEAD',
    );
    final original = GitWorktreeEnvironmentProvider();
    addTearDown(original.close);
    final state = (await original.establish(environment)).providerState;
    await original.close();
    final root = _worktreeRoot(fixture.source, state);
    await _gitOutput(root, ['symbolic-ref', 'HEAD', 'refs/heads/unborn']);
    final provider = GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    await expectLater(
      provider.restore(_retainedEnvironment(environment, state)),
      throwsA(_failureWithCode('restore_worktree_mismatch')),
    );
    expect(provider.liveObjects.length, 0);
    expect(
      await _gitOutput(root, ['symbolic-ref', 'HEAD']),
      'refs/heads/unborn',
    );
  });

  for (final move in [false, true]) {
    test(
      'rejects a detached sibling marker at identical HEAD (move: $move)',
      () async {
        final fixture = await _createRepository();
        addTearDown(() => fixture.container.delete(recursive: true));
        final environment = _environment(
          fixture.source.uri,
          taskId: 'task-marker',
          environmentId: 'environment-marker',
          title: 'Checkout identity',
        );
        // Reproduce a saved v2 checkout whose metadata ID Git had to disambiguate.
        final state = <String, Object?>{
          'schemaVersion': 2,
          'environmentId': environment.id.value,
          'sourceRelativePath': '',
          'worktreeRelativePath': '.adele/worktrees/task',
          'branch': 'adele-task',
        };
        final original = _worktreeRoot(fixture.source, state);
        final sibling = Directory('${fixture.source.path}/other/task');
        for (final root in [sibling, original]) {
          await _gitOutput(fixture.source, [
            'worktree',
            'add',
            '--detach',
            root.path,
            'HEAD',
          ]);
        }
        final siblingMarker = await File('${sibling.path}/.git').readAsString();
        final source = move
            ? await fixture.source.rename('${fixture.container.path}/moved')
            : fixture.source;
        final root = _worktreeRoot(source, state);
        final marker = File('${root.path}/.git');
        final expected = await marker.readAsString();
        expect(expected, isNot(siblingMarker));
        await marker.writeAsString(siblingMarker);
        final inventory = await _gitInventory(source);
        final provider = GitWorktreeEnvironmentProvider();
        addTearDown(provider.close);
        final retained = _retainedEnvironment(
          environment,
          state,
          sourceLocation: source.uri,
        );
        await expectLater(
          provider.restore(retained),
          throwsA(_failureWithCode('restore_worktree_mismatch')),
        );
        expect(provider.liveObjects.length, 0);
        expect(await _gitInventory(source), inventory);
        expect(await marker.readAsString(), siblingMarker);

        await marker.writeAsString(expected);
        expect((await provider.restore(retained)).providerState, state);
        expect(
          provider.liveObjects.resolve(environment.id).root.path,
          root.path,
        );
        expect(await _gitOutput(root, ['branch', '--show-current']), isEmpty);
      },
    );
  }

  test('restoration does not require the original comparison commit', () async {
    final fixture = await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider generationA =
        GitWorktreeEnvironmentProvider();
    addTearDown(generationA.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-baseline',
      environmentId: 'environment-baseline',
      title: 'Missing baseline',
    );
    final EnvironmentProviderResult established = await generationA.establish(
      environment,
    );
    final baseline =
        established.initialState!.inserts.single.parameters[':baseline']!
            as String;
    final root = generationA.liveObjects.resolve(environment.id).root;
    final replacement = await _gitOutput(root, [
      'commit-tree',
      'HEAD^{tree}',
      '-m',
      'Independent root',
    ]);
    await _gitOutput(root, ['reset', '--hard', replacement]);
    await _gitOutput(fixture.source, ['reset', '--hard', replacement]);
    await generationA.close();
    await File(
      '${fixture.source.path}/.git/objects/${baseline.substring(0, 2)}/${baseline.substring(2)}',
    ).delete();
    final generationB = GitWorktreeEnvironmentProvider();
    addTearDown(generationB.close);
    final restored = await generationB.restore(
      _retainedEnvironment(environment, established.providerState),
    );
    expect(restored.providerState, established.providerState);
    expect(restored.initialState, isNull);
    expect(
      (await generationB.readFile(environment.id, 'README.md')).text,
      contains('fixture source'),
    );
  });

  test(
    'rejects a retained path linked to a different common repository',
    () async {
      final fixture = await _createRepository();
      final foreign = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      addTearDown(() => foreign.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-foreign',
        environmentId: 'environment-foreign',
        title: 'Different repository',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      final Directory root = _worktreeRoot(
        fixture.source,
        established.providerState,
      );
      await generationA.close();
      await root.delete(recursive: true);
      await _gitOutput(foreign.source, <String>[
        'worktree',
        'add',
        '-b',
        established.providerState['branch']! as String,
        root.path,
      ]);
      final String inventory = await _gitOutput(fixture.source, <String>[
        'worktree',
        'list',
        '--porcelain',
        '-z',
      ]);
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await expectLater(
        generationB.restore(
          _retainedEnvironment(environment, established.providerState),
        ),
        throwsA(_failureWithCode('restore_worktree_mismatch')),
      );
      expect(generationB.liveObjects.length, 0);
      expect(
        await _gitOutput(fixture.source, <String>[
          'worktree',
          'list',
          '--porcelain',
          '-z',
        ]),
        inventory,
      );
      expect(
        await _gitOutput(root, <String>['rev-parse', '--git-common-dir']),
        '${foreign.source.path}/.git',
      );
    },
  );

  test(
    'repair preflight does not repoint another same-repository branch',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-repair-alias',
        environmentId: 'environment-repair-alias',
        title: 'Repair alias',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      final Directory oldRoot = _worktreeRoot(
        fixture.source,
        established.providerState,
      );
      await generationA.close();
      final Directory moved = await fixture.source.rename(
        '${fixture.container.path}/moved',
      );
      final Directory expectedRoot = _worktreeRoot(
        moved,
        established.providerState,
      );
      final File candidateGitfile = File('${expectedRoot.path}/.git');
      final String retainedMarker = await candidateGitfile.readAsString();
      final Directory sibling = Directory('${fixture.container.path}/branch-b');
      await _gitOutput(moved, <String>[
        'worktree',
        'add',
        '-b',
        'branch-b',
        sibling.path,
      ]);
      final String siblingMarker = await File(
        '${sibling.path}/.git',
      ).readAsString();
      final String siblingMetadata = await _gitOutput(moved, <String>[
        'rev-parse',
        '--resolve-git-dir',
        '${sibling.path}/.git',
      ]);
      expect(
        await _gitOutput(sibling, <String>['rev-parse', 'HEAD']),
        established.initialState!.inserts.single.parameters[':baseline'],
      );
      await candidateGitfile.writeAsString(siblingMarker);
      final String inventory = await _gitInventory(moved);
      expect(await oldRoot.exists(), isFalse);
      expect(inventory.split('\u0000'), contains('worktree ${oldRoot.path}'));

      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      final LocalEnvironment retained = _retainedEnvironment(
        environment,
        established.providerState,
        sourceLocation: moved.uri,
      );
      await expectLater(
        generationB.restore(retained),
        throwsA(_failureWithCode('restore_worktree_mismatch')),
      );
      expect(generationB.liveObjects.length, 0);
      expect(await _gitInventory(moved), inventory);
      expect(await candidateGitfile.readAsString(), siblingMarker);
      expect(await File('${sibling.path}/.git').readAsString(), siblingMarker);
      expect(
        await _gitOutput(moved, <String>[
          'rev-parse',
          '--resolve-git-dir',
          '${sibling.path}/.git',
        ]),
        siblingMetadata,
      );
      expect(
        await _gitOutput(sibling, <String>['symbolic-ref', 'HEAD']),
        'refs/heads/branch-b',
      );

      await candidateGitfile.writeAsString(retainedMarker);
      expect(
        (await generationB.restore(retained)).providerState,
        established.providerState,
      );
      expect(
        await _gitOutput(sibling, <String>['symbolic-ref', 'HEAD']),
        'refs/heads/branch-b',
      );
    },
  );

  test(
    'repair preflight rejects foreign metadata without loading malformed foreign config',
    () async {
      final fixture = await _createRepository();
      final foreign = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      addTearDown(() => foreign.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-repair-foreign',
        environmentId: 'environment-repair-foreign',
        title: 'Foreign repair metadata',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      final Directory oldRoot = _worktreeRoot(
        fixture.source,
        established.providerState,
      );
      await generationA.close();
      final Directory moved = await fixture.source.rename(
        '${fixture.container.path}/moved',
      );
      final Directory expectedRoot = _worktreeRoot(
        moved,
        established.providerState,
      );
      final Directory foreignCheckout = Directory(
        '${foreign.container.path}/linked',
      );
      await _gitOutput(foreign.source, <String>[
        'worktree',
        'add',
        '-b',
        'foreign-branch',
        foreignCheckout.path,
      ]);
      final String marker = await File(
        '${foreignCheckout.path}/.git',
      ).readAsString();
      final File candidateGitfile = File('${expectedRoot.path}/.git');
      await candidateGitfile.writeAsString(marker);
      final String metadata = await _gitOutput(moved, <String>[
        'rev-parse',
        '--resolve-git-dir',
        candidateGitfile.path,
      ]);
      final String inventory = await _gitInventory(moved);
      final String foreignInventory = await _gitInventory(foreign.source);
      final File foreignConfig = File('${foreign.source.path}/.git/config');
      final String validConfig = await foreignConfig.readAsString();
      final String brokenConfig = '$validConfig\n[invalid section\n';
      await foreignConfig.writeAsString(brokenConfig);
      final ProcessResult foreignProbe = await Process.run('git', <String>[
        '-C',
        foreignCheckout.path,
        'rev-parse',
        '--git-common-dir',
      ]);
      expect(foreignProbe.exitCode, isNot(0));
      expect(
        await _gitOutput(moved, <String>[
          'rev-parse',
          '--resolve-git-dir',
          candidateGitfile.path,
        ]),
        metadata,
      );
      expect(await oldRoot.exists(), isFalse);
      expect(inventory.split('\u0000'), contains('worktree ${oldRoot.path}'));

      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await expectLater(
        generationB.restore(
          _retainedEnvironment(
            environment,
            established.providerState,
            sourceLocation: moved.uri,
          ),
        ),
        throwsA(_failureWithCode('restore_worktree_mismatch')),
      );
      expect(generationB.liveObjects.length, 0);
      expect(await candidateGitfile.readAsString(), marker);
      expect(await File('${foreignCheckout.path}/.git').readAsString(), marker);
      expect(await foreignConfig.readAsString(), brokenConfig);
      expect(
        await _gitOutput(moved, <String>[
          'rev-parse',
          '--resolve-git-dir',
          candidateGitfile.path,
        ]),
        metadata,
      );
      expect(await _gitInventory(moved), inventory);
      await foreignConfig.writeAsString(validConfig);
      expect(await _gitInventory(foreign.source), foreignInventory);
      expect(
        await _gitOutput(foreignCheckout, <String>['symbolic-ref', 'HEAD']),
        'refs/heads/foreign-branch',
      );
    },
  );

  for (final String replacement in <String>[
    'foreign checkout',
    'checkout symlink',
    'gitfile symlink',
  ]) {
    test(
      'repair preflight preserves another registration reused by a $replacement',
      () async {
        final fixture = await _createRepository();
        final foreign = await _createRepository();
        addTearDown(() => fixture.container.delete(recursive: true));
        addTearDown(() => foreign.container.delete(recursive: true));
        final GitWorktreeEnvironmentProvider generationA =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationA.close);
        final LocalEnvironment environment = _environment(
          fixture.source.uri,
          taskId: 'task-repair-sibling',
          environmentId: 'environment-repair-sibling',
          title: 'Repair sibling',
        );
        final EnvironmentProviderResult established = await generationA
            .establish(environment);
        final Directory oldRoot = _worktreeRoot(
          fixture.source,
          established.providerState,
        );
        final Directory sibling = Directory(
          '${fixture.container.path}/other-registration',
        );
        await _gitOutput(fixture.source, <String>[
          'worktree',
          'add',
          '-b',
          'other-branch',
          sibling.path,
        ]);
        await generationA.close();
        final Directory moved = await fixture.source.rename(
          '${fixture.container.path}/moved',
        );
        final Directory expectedRoot = _worktreeRoot(
          moved,
          established.providerState,
        );
        final File candidateGitfile = File('${expectedRoot.path}/.git');
        final String candidateMarker = await candidateGitfile.readAsString();
        if (replacement != 'gitfile symlink') {
          await sibling.rename('${fixture.container.path}/saved-sibling');
        }
        final Directory foreignCheckout = replacement == 'foreign checkout'
            ? sibling
            : Directory('${foreign.container.path}/linked');
        await _gitOutput(foreign.source, <String>[
          'worktree',
          'add',
          '-b',
          'foreign-branch',
          foreignCheckout.path,
        ]);
        if (replacement == 'checkout symlink') {
          await Link(sibling.path).create(foreignCheckout.path);
        } else if (replacement == 'gitfile symlink') {
          await File('${sibling.path}/.git').delete();
          await Link(
            '${sibling.path}/.git',
          ).create('${foreignCheckout.path}/.git');
        }
        final String foreignMarker = await File(
          '${foreignCheckout.path}/.git',
        ).readAsString();
        final String foreignMetadata = await _gitOutput(moved, <String>[
          'rev-parse',
          '--resolve-git-dir',
          '${foreignCheckout.path}/.git',
        ]);
        final String inventory = await _gitInventory(moved);
        final String foreignInventory = await _gitInventory(foreign.source);
        expect(await oldRoot.exists(), isFalse);
        expect(
          inventory.split('\u0000'),
          containsAll(<String>[
            'worktree ${oldRoot.path}',
            'worktree ${sibling.path}',
          ]),
        );

        final GitWorktreeEnvironmentProvider generationB =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationB.close);
        await expectLater(
          generationB.restore(
            _retainedEnvironment(
              environment,
              established.providerState,
              sourceLocation: moved.uri,
            ),
          ),
          throwsA(_failureWithCode('restore_worktree_mismatch')),
        );
        expect(generationB.liveObjects.length, 0);
        expect(await candidateGitfile.readAsString(), candidateMarker);
        expect(
          await File('${foreignCheckout.path}/.git').readAsString(),
          foreignMarker,
        );
        expect(
          await File('${sibling.path}/.git').readAsString(),
          foreignMarker,
        );
        expect(await _gitInventory(moved), inventory);
        expect(await _gitInventory(foreign.source), foreignInventory);
        expect(
          await _gitOutput(moved, <String>[
            'rev-parse',
            '--resolve-git-dir',
            '${foreignCheckout.path}/.git',
          ]),
          foreignMetadata,
        );
        if (replacement == 'checkout symlink') {
          expect(await Link(sibling.path).target(), foreignCheckout.path);
        } else if (replacement == 'gitfile symlink') {
          expect(
            await Link('${sibling.path}/.git').target(),
            '${foreignCheckout.path}/.git',
          );
        }
      },
    );
  }

  for (final String siblingKind in <String>[
    'branch',
    'detached',
    'ambiguous detached',
  ]) {
    test('repair preflight handles live $siblingKind siblings', () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      await _gitOutput(fixture.source, <String>['checkout', '--detach']);
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-repair-live',
        environmentId: 'environment-repair-live',
        title: 'Repair with live sibling',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      final Directory oldRoot = _worktreeRoot(
        fixture.source,
        established.providerState,
      );
      await generationA.close();
      final Directory moved = await fixture.source.rename(
        '${fixture.container.path}/moved',
      );
      final Directory expectedRoot = _worktreeRoot(
        moved,
        established.providerState,
      );
      final File candidateGitfile = File('${expectedRoot.path}/.git');
      final String candidateMarker = await candidateGitfile.readAsString();
      final Directory sibling = Directory(
        '${fixture.container.path}/live-sibling',
      );
      await _gitOutput(moved, <String>[
        'worktree',
        'add',
        if (siblingKind == 'branch') ...<String>['-b', 'live-sibling'] else
          '--detach',
        sibling.path,
      ]);
      if (siblingKind == 'ambiguous detached') {
        await _gitOutput(moved, <String>[
          'worktree',
          'add',
          '--detach',
          '${fixture.container.path}/duplicate-sibling',
        ]);
      }
      final String siblingMarker = await File(
        '${sibling.path}/.git',
      ).readAsString();
      final String siblingMetadata = await _gitOutput(moved, <String>[
        'rev-parse',
        '--resolve-git-dir',
        '${sibling.path}/.git',
      ]);
      final String inventory = await _gitInventory(moved);
      final String siblingRegistration = inventory
          .split('\u0000\u0000')
          .singleWhere(
            (String entry) =>
                entry.startsWith('worktree ${sibling.path}\u0000'),
          );
      await File(
        '${sibling.path}/README.md',
      ).writeAsString('uncommitted sibling content');
      expect(await oldRoot.exists(), isFalse);
      expect(inventory.split('\u0000'), contains('worktree ${oldRoot.path}'));

      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      final LocalEnvironment retained = _retainedEnvironment(
        environment,
        established.providerState,
        sourceLocation: moved.uri,
      );
      if (siblingKind == 'ambiguous detached') {
        await expectLater(
          generationB.restore(retained),
          throwsA(_failureWithCode('restore_worktree_conflict')),
        );
        expect(generationB.liveObjects.length, 0);
        expect(await _gitInventory(moved), inventory);
        expect(await candidateGitfile.readAsString(), candidateMarker);
      } else {
        expect(
          (await generationB.restore(retained)).providerState,
          established.providerState,
        );
        expect(
          generationB.liveObjects.resolve(environment.id).root.path,
          expectedRoot.path,
        );
        expect(
          (await generationB.readFile(environment.id, 'README.md')).text,
          'fixture source\n',
        );
        final String after = await _gitInventory(moved);
        expect(
          after.split('\u0000'),
          contains('worktree ${expectedRoot.path}'),
        );
        expect(
          after.split('\u0000'),
          isNot(contains('worktree ${oldRoot.path}')),
        );
        expect(after.split('\u0000\u0000'), contains(siblingRegistration));
      }
      expect(await File('${sibling.path}/.git').readAsString(), siblingMarker);
      expect(
        await File('${sibling.path}/README.md').readAsString(),
        'uncommitted sibling content',
      );
      expect(
        await _gitOutput(moved, <String>[
          'rev-parse',
          '--resolve-git-dir',
          '${sibling.path}/.git',
        ]),
        siblingMetadata,
      );
      expect(
        await _gitOutput(sibling, <String>[
          'rev-parse',
          '--symbolic-full-name',
          'HEAD',
        ]),
        siblingKind == 'branch' ? 'refs/heads/live-sibling' : 'HEAD',
      );
    });
  }

  test(
    'rejects a copied repository while the old registered worktree exists',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-copy',
        environmentId: 'environment-copy',
        title: 'Copy conflict',
      );
      final EnvironmentProviderResult established = await generationA.establish(
        environment,
      );
      final Directory original = _worktreeRoot(
        fixture.source,
        established.providerState,
      );
      await generationA.close();
      final Directory copiedSource = Directory(
        '${fixture.container.path}/copied-source',
      );
      await _copyDirectory(fixture.source, copiedSource);
      final Directory copied = _worktreeRoot(
        copiedSource,
        established.providerState,
      );
      final String inventory = await _gitOutput(copiedSource, <String>[
        'worktree',
        'list',
        '--porcelain',
        '-z',
      ]);
      expect(inventory.split('\u0000'), contains('worktree ${original.path}'));
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      await expectLater(
        generationB.restore(
          _retainedEnvironment(
            environment,
            established.providerState,
            sourceLocation: copiedSource.uri,
          ),
        ),
        throwsA(_failureWithCode('restore_worktree_conflict')),
      );
      expect(generationB.liveObjects.length, 0);
      expect(await original.exists(), isTrue);
      expect(await copied.exists(), isTrue);
      expect(
        await File('${copied.path}/.git').readAsString(),
        await File('${original.path}/.git').readAsString(),
      );
      expect(
        await _gitOutput(copiedSource, <String>[
          'worktree',
          'list',
          '--porcelain',
          '-z',
        ]),
        inventory,
      );
    },
  );

  for (final String component in <String>['.adele', '.adele/worktrees']) {
    for (final String kind in <String>[
      'internal symlink',
      'escaping symlink',
      'file',
    ]) {
      test('creation rejects $kind at storage $component', () async {
        final fixture = await _createRepository();
        addTearDown(() => fixture.container.delete(recursive: true));
        final String path = '${fixture.source.path}/$component';
        await Directory(path).parent.create(recursive: true);
        final Directory target = Directory(
          kind == 'internal symlink'
              ? '${fixture.source.path}/redirected-storage'
              : '${fixture.container.path}/outside-storage',
        );
        await target.create();
        if (kind == 'file') {
          await File(path).writeAsString('do not replace');
        } else {
          await Link(path).create(target.path);
        }
        final List<String> branches = await _branchNames(fixture.source);
        final GitWorktreeEnvironmentProvider provider =
            GitWorktreeEnvironmentProvider();
        addTearDown(provider.close);
        await expectLater(
          provider.establish(
            _environment(
              fixture.source.uri,
              taskId: 'task-storage',
              environmentId: 'environment-storage',
              title: 'Storage confinement',
            ),
          ),
          throwsA(_failureWithCode('invalid_worktree_storage')),
        );
        expect(provider.liveObjects.length, 0);
        expect(await _branchNames(fixture.source), branches);
        expect(await target.list().toList(), isEmpty);
        if (kind == 'file') {
          expect(await File(path).readAsString(), 'do not replace');
        }
      });
    }
  }

  for (final String component in <String>[
    '.adele',
    '.adele/worktrees',
    'root',
  ]) {
    for (final String kind in <String>[
      'internal symlink',
      'escaping symlink',
      'file',
    ]) {
      test('restore rejects $kind at storage $component', () async {
        final fixture = await _createRepository();
        addTearDown(() => fixture.container.delete(recursive: true));
        final GitWorktreeEnvironmentProvider generationA =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationA.close);
        final LocalEnvironment environment = _environment(
          fixture.source.uri,
          taskId: 'task-storage',
          environmentId: 'environment-storage',
          title: 'Storage confinement',
        );
        final EnvironmentProviderResult established = await generationA
            .establish(environment);
        await generationA.close();
        final Directory storage = component == 'root'
            ? _worktreeRoot(fixture.source, established.providerState)
            : Directory('${fixture.source.path}/$component');
        final Directory target = await storage.rename(
          kind == 'internal symlink'
              ? '${fixture.source.path}/redirected-storage'
              : '${fixture.container.path}/outside-storage',
        );
        if (kind == 'file') {
          await File(storage.path).writeAsString('do not replace');
        } else {
          await Link(storage.path).create(target.path);
        }
        final String inventory = await _gitOutput(fixture.source, <String>[
          'worktree',
          'list',
          '--porcelain',
          '-z',
        ]);
        final GitWorktreeEnvironmentProvider generationB =
            GitWorktreeEnvironmentProvider();
        addTearDown(generationB.close);
        await expectLater(
          generationB.restore(
            _retainedEnvironment(environment, established.providerState),
          ),
          throwsA(_failureWithCode('invalid_worktree_storage')),
        );
        expect(generationB.liveObjects.length, 0);
        expect(await target.exists(), isTrue);
        expect(
          await _gitOutput(fixture.source, <String>[
            'worktree',
            'list',
            '--porcelain',
            '-z',
          ]),
          inventory,
        );
        if (kind == 'file') {
          expect(await File(storage.path).readAsString(), 'do not replace');
        }
      });
    }
  }

  test(
    'creation skips a symbolic-link worktree name without following it',
    () async {
      final fixture = await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      final GitWorktreeEnvironmentProvider generationA =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationA.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-root-alias',
        environmentId: 'environment-root-alias',
        title: 'Root alias',
      );
      final EnvironmentProviderResult first = await generationA.establish(
        environment,
      );
      await generationA.close();
      final Directory root = _worktreeRoot(fixture.source, first.providerState);
      await _gitOutput(fixture.source, <String>[
        'worktree',
        'remove',
        root.path,
      ]);
      await _gitOutput(fixture.source, <String>[
        'branch',
        '-D',
        first.providerState['branch']! as String,
      ]);
      final Directory outside = Directory('${fixture.container.path}/outside')
        ..createSync();
      await Link(root.path).create(outside.path);
      final GitWorktreeEnvironmentProvider generationB =
          GitWorktreeEnvironmentProvider();
      addTearDown(generationB.close);
      final EnvironmentProviderResult second = await generationB.establish(
        environment,
      );
      expect(
        _worktreeRoot(fixture.source, second.providerState).path,
        '${root.path}-2',
      );
      expect(
        await FileSystemEntity.type(root.path, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(await outside.list().toList(), isEmpty);
    },
  );

  test(
    'uses a flat branch and removes its branch after checkout failure',
    () async {
      final ({Directory container, Directory source}) fixture =
          await _createRepository();
      addTearDown(() => fixture.container.delete(recursive: true));
      await File(
        '${fixture.source.path}/.gitattributes',
      ).writeAsString('required.txt filter=adele-required\n');
      await File(
        '${fixture.source.path}/required.txt',
      ).writeAsString('filtered content\n');
      await _gitOutput(fixture.source, <String>['add', '.']);
      await _gitOutput(fixture.source, <String>[
        'commit',
        '-m',
        'Add required filter fixture',
      ]);
      await _gitOutput(fixture.source, <String>['branch', 'adele', 'HEAD']);
      await _gitOutput(fixture.source, <String>[
        'config',
        'filter.adele-required.clean',
        'cat',
      ]);
      await _gitOutput(fixture.source, <String>[
        'config',
        'filter.adele-required.smudge',
        'false',
      ]);
      await _gitOutput(fixture.source, <String>[
        'config',
        'filter.adele-required.required',
        'true',
      ]);
      final GitWorktreeEnvironmentProvider provider =
          GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      final LocalEnvironment environment = _environment(
        fixture.source.uri,
        taskId: 'task-checkout-failure',
        environmentId: 'environment-checkout-failure',
        title: 'Checkout Failure',
      );

      await expectLater(
        provider.establish(environment),
        throwsA(_failureWithCode('worktree_establishment_failed')),
      );
      final List<String> afterFailure = await _branchNames(fixture.source);
      expect(afterFailure, contains('adele'));
      expect(
        afterFailure.where(
          (String branch) => branch.startsWith('adele-checkout-failure-'),
        ),
        isEmpty,
      );

      await _gitOutput(fixture.source, <String>[
        'config',
        'filter.adele-required.smudge',
        'cat',
      ]);
      await provider.establish(environment);
      final WorktreeEnvironment live = provider.liveObjects.resolve(
        environment.id,
      );
      final String branch = await _gitOutput(live.root, <String>[
        'branch',
        '--show-current',
      ]);
      expect(branch, startsWith('adele-checkout-failure-'));
      expect(await _branchNames(fixture.source), contains('adele'));
      expect(
        (await provider.readFile(environment.id, 'required.txt')).text,
        contains('filtered content'),
      );
    },
  );

  test('rejects unsupported and unusable Project sources clearly', () async {
    final Directory nonGit = await Directory.systemTemp.createTemp(
      'adele-git-environment-non-git-',
    );
    addTearDown(() => nonGit.delete(recursive: true));
    final GitWorktreeEnvironmentProvider provider =
        GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);

    await expectLater(
      provider.establish(
        _environment(
          const _RelativeFileUri(),
          taskId: 'task-relative-file',
          environmentId: 'environment-relative-file',
          title: 'Relative file source',
        ),
      ),
      throwsA(_failureWithCode('invalid_source_uri')),
    );
    await expectLater(
      provider.establish(
        _environment(
          Uri.parse('https://example.com/repository.git'),
          taskId: 'task-https',
          environmentId: 'environment-https',
          title: 'Remote source',
        ),
      ),
      throwsA(_failureWithCode('unsupported_source_scheme')),
    );
    await expectLater(
      provider.establish(
        _environment(
          nonGit.uri,
          taskId: 'task-non-git',
          environmentId: 'environment-non-git',
          title: 'Non Git source',
        ),
      ),
      throwsA(_failureWithCode('invalid_git_source')),
    );
  });

  test('serves bounded confined file and directory reads', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider provider =
        GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-filesystem',
      environmentId: 'environment-filesystem',
      title: 'Filesystem checks',
    );
    await provider.establish(environment);
    final Directory root = provider.liveObjects.resolve(environment.id).root;
    await File('${root.path}/zeta.txt').writeAsString('zeta');
    await File('${root.path}/alpha.txt').writeAsString('alpha');
    await Directory('${root.path}/nested').create();
    await File('${root.path}/nested/inside.txt').writeAsString('inside');
    await Link(
      '${root.path}/inside-link.txt',
    ).create('${root.path}/nested/inside.txt');
    final File outside = File('${fixture.container.path}/outside.txt');
    await outside.writeAsString('outside');
    await Link('${root.path}/outside-link.txt').create(outside.path);
    final Directory outsideDirectory = Directory(
      '${fixture.container.path}/outside-directory',
    );
    await outsideDirectory.create();
    await Link(
      '${root.path}/outside-directory-link',
    ).create(outsideDirectory.path);
    await File('${root.path}/invalid.bin').writeAsBytes(<int>[0xff]);
    await File(
      '${root.path}/large.txt',
    ).writeAsBytes(List<int>.filled(maximumEnvironmentFileBytes + 1, 0x61));
    if (!Platform.isWindows) {
      await File(
        '${root.path}/literal\\name.txt',
      ).writeAsString('literal backslash');
      await File('${root.path}/C:notes.txt').writeAsString('drive-shaped name');
    }

    expect(
      (await provider.readFile(environment.id, 'nested/./inside.txt')).text,
      'inside',
    );
    await expectLater(
      provider.readFile(environment.id, 'inside-link.txt'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      provider.readFile(environment.id, '../outside.txt'),
      throwsA(_failureWithCode('invalid_path')),
    );
    await expectLater(
      provider.readFile(environment.id, outside.absolute.path),
      throwsA(_failureWithCode('invalid_path')),
    );
    await expectLater(
      provider.readFile(environment.id, 'outside-link.txt'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      provider.readDirectory(environment.id, 'outside-directory-link'),
      throwsA(_failureWithCode('outside_root')),
    );
    await expectLater(
      provider.readFile(environment.id, 'invalid.bin'),
      throwsA(_failureWithCode('invalid_utf8')),
    );
    await expectLater(
      provider.readFile(environment.id, 'large.txt'),
      throwsA(_failureWithCode('file_too_large')),
    );

    final EnvironmentDirectoryListing listing = await provider.readDirectory(
      environment.id,
      '',
    );
    final List<String> names = listing.entries
        .map((EnvironmentDirectoryEntry entry) => entry.name)
        .toList();
    expect(names, orderedEquals(<String>[...names]..sort()));
    expect(
      listing.entries
          .singleWhere(
            (EnvironmentDirectoryEntry entry) => entry.name == 'nested',
          )
          .kind,
      EnvironmentDirectoryEntryKind.directory,
    );
    expect(
      listing.entries
          .singleWhere(
            (EnvironmentDirectoryEntry entry) =>
                entry.name == 'inside-link.txt',
          )
          .kind,
      EnvironmentDirectoryEntryKind.other,
    );
    if (!Platform.isWindows) {
      final EnvironmentDirectoryEntry backslashEntry = listing.entries
          .singleWhere(
            (EnvironmentDirectoryEntry entry) =>
                entry.name == 'literal\\name.txt',
          );
      expect(backslashEntry.relativePath, 'literal\\name.txt');
      expect(
        (await provider.readFile(
          environment.id,
          backslashEntry.relativePath,
        )).text,
        'literal backslash',
      );
      final EnvironmentDirectoryEntry driveShapedEntry = listing.entries
          .singleWhere(
            (EnvironmentDirectoryEntry entry) => entry.name == 'C:notes.txt',
          );
      expect(driveShapedEntry.relativePath, 'C:notes.txt');
      expect(
        (await provider.readFile(
          environment.id,
          driveShapedEntry.relativePath,
        )).text,
        'drive-shaped name',
      );
    }

    final Directory many = Directory('${root.path}/many');
    await many.create();
    for (int index = 0; index <= maximumEnvironmentDirectoryEntries; index++) {
      await File('${many.path}/$index').writeAsString('');
    }
    await expectLater(
      provider.readDirectory(environment.id, 'many'),
      throwsA(_failureWithCode('directory_too_large')),
    );
  });

  test('conditionally replaces existing text files by revision', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider provider =
        GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-conditional-replacement',
      environmentId: 'environment-conditional-replacement',
      title: 'Conditional replacement',
    );
    await provider.establish(environment);
    final Directory root = provider.liveObjects.resolve(environment.id).root;

    final EnvironmentTextFile first = await provider.readFile(
      environment.id,
      'README.md',
    );
    const String replacement = 'unchanged first line\noriginal\n';
    final EnvironmentTextFileReplacement replaced = await provider
        .replaceExistingTextFile(
          environment.id,
          'README.md',
          replacement,
          first.revision,
        );
    final EnvironmentTextFile second = await provider.readFile(
      environment.id,
      'README.md',
    );
    expect(second.text, replacement);
    expect(second.revision, '829fdfd714778f59');
    expect(replaced.revision, second.revision);
    expect(second.revision, isNot(first.revision));

    const String external = 'unchanged first line\nexternal\n';
    await File('${root.path}/README.md').writeAsString(external);
    await expectLater(
      provider.replaceExistingTextFile(
        environment.id,
        'README.md',
        'stale replacement\n',
        second.revision,
      ),
      throwsA(_failureWithCode('revision_conflict')),
    );
    expect(await File('${root.path}/README.md').readAsString(), external);
  });

  test('replace and delete require the exact whole-file revision', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-revision-',
    );
    addTearDown(() => root.delete(recursive: true));
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final File file = File('${root.path}/target.txt');
    // The UTF-8 BOM is part of the original bytes but not the decoded text.
    final bytes = utf8.encode('\ufefforiginal\n');
    await file.writeAsBytes(bytes);
    final String revision = (await environment.readFile('target.txt')).revision;
    expect(revision, 'cfdfa276be8d487e');
    expect((await environment.readFile('target.txt')).revision, revision);

    for (final mismatch in <String>[
      revision.substring(0, 15),
      'cfdfa276be8d487ea7d12b7498540ef919d5eca226b49b315082f03ca3d80e1e',
      'cfdfa276be8d487f',
      revision.toUpperCase(),
      ' $revision ',
    ]) {
      await expectLater(
        environment.replaceExistingTextFile('target.txt', 'new', mismatch),
        throwsA(_failureWithCode(environmentRevisionConflictCode)),
        reason: 'replace with "$mismatch"',
      );
      expect(await file.readAsBytes(), bytes);
      await expectLater(
        environment.deleteExistingTextFile('target.txt', mismatch),
        throwsA(_failureWithCode(environmentRevisionConflictCode)),
        reason: 'delete with "$mismatch"',
      );
      expect(await file.readAsBytes(), bytes);
    }
  });

  test('creates new bounded UTF-8 files under existing directories', () async {
    final ({Directory container, Directory source}) fixture =
        await _createRepository();
    addTearDown(() => fixture.container.delete(recursive: true));
    final GitWorktreeEnvironmentProvider provider =
        GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final LocalEnvironment environment = _environment(
      fixture.source.uri,
      taskId: 'task-create-file',
      environmentId: 'environment-create-file',
      title: 'Create files',
    );
    await provider.establish(environment);
    final Directory root = provider.liveObjects.resolve(environment.id).root;

    final EnvironmentTextFileCreation creation = await provider.createTextFile(
      environment.id,
      'lib/new-file.txt',
      'created \u{1f642}\n',
    );
    final EnvironmentTextFile created = await provider.readFile(
      environment.id,
      'lib/new-file.txt',
    );
    final EnvironmentTextFileCreation emptyCreation = await provider
        .createTextFile(environment.id, 'lib/empty.txt', '');
    final EnvironmentTextFile empty = await provider.readFile(
      environment.id,
      'lib/empty.txt',
    );

    expect(created.text, 'created \u{1f642}\n');
    expect(created.sizeBytes, 13);
    expect(created.revision, 'a00554296b9e70fe');
    expect(created.revision, creation.revision);
    expect(empty.text, isEmpty);
    expect(empty.sizeBytes, 0);
    expect(empty.revision, 'e3b0c44298fc1c14');
    expect(empty.revision, emptyCreation.revision);
    expect(
      await root
          .list(recursive: true)
          .where(
            (FileSystemEntity entity) =>
                _entityName(entity.path).startsWith('.adele-creation-'),
          )
          .toList(),
      isEmpty,
    );
  });

  test('create never replaces existing or indirect paths', () async {
    final Directory container = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-create-guards-',
    );
    addTearDown(() => container.delete(recursive: true));
    final Directory root = Directory('${container.path}/root');
    await root.create();
    final File existing = File('${root.path}/existing.txt');
    await existing.writeAsString('existing');
    final Directory existingDirectory = Directory('${root.path}/directory');
    await existingDirectory.create();
    final File parentFile = File('${root.path}/parent-file');
    await parentFile.writeAsString('parent');
    final File outside = File('${container.path}/outside.txt');
    await outside.writeAsString('outside');
    final Link terminalAlias = Link('${root.path}/terminal-alias.txt');
    await terminalAlias.create(outside.path);
    final Directory realDirectory = Directory('${root.path}/real-directory');
    await realDirectory.create();
    final Link parentAlias = Link('${root.path}/parent-alias');
    await parentAlias.create(realDirectory.path);
    final WorktreeEnvironment environment = WorktreeEnvironment(root);

    await expectLater(
      environment.createTextFile('existing.txt', 'replacement'),
      throwsA(_failureWithCode(environmentFileAlreadyExistsCode)),
    );
    await expectLater(
      environment.createTextFile('directory', 'replacement'),
      throwsA(_failureWithCode(environmentFileAlreadyExistsCode)),
    );
    await expectLater(
      environment.createTextFile('terminal-alias.txt', 'replacement'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      environment.createTextFile('missing/new.txt', 'created'),
      throwsA(_failureWithCode('not_found')),
    );
    await expectLater(
      environment.createTextFile('parent-file/new.txt', 'created'),
      throwsA(_failureWithCode('not_directory')),
    );
    await expectLater(
      environment.createTextFile('parent-alias/new.txt', 'created'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      environment.createTextFile('../outside.txt', 'escaped'),
      throwsA(_failureWithCode('invalid_path')),
    );
    await expectLater(
      environment.createTextFile(
        'oversized.txt',
        'a' * (maximumEnvironmentFileBytes + 1),
      ),
      throwsA(_failureWithCode('file_too_large')),
    );

    expect(await existing.readAsString(), 'existing');
    expect(await outside.readAsString(), 'outside');
    expect(await Directory('${root.path}/missing').exists(), isFalse);
    expect(await File('${root.path}/oversized.txt').exists(), isFalse);
    expect(
      await FileSystemEntity.type(terminalAlias.path, followLinks: false),
      FileSystemEntityType.link,
    );
  });

  test('serializes duplicate create without allowing overwrite', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-create-concurrency-',
    );
    addTearDown(() => root.delete(recursive: true));
    final WorktreeEnvironment environment = WorktreeEnvironment(root);

    final List<Object> outcomes = await Future.wait<Object>(<Future<Object>>[
      environment
          .createTextFile('target.txt', 'creation A')
          .then<Object>((EnvironmentTextFileCreation value) => value)
          .catchError((Object error) => error),
      environment
          .createTextFile('target.txt', 'creation B')
          .then<Object>((EnvironmentTextFileCreation value) => value)
          .catchError((Object error) => error),
    ]);

    expect(outcomes.whereType<EnvironmentTextFileCreation>(), hasLength(1));
    expect(
      outcomes.whereType<EnvironmentFailure>().single.code,
      environmentFileAlreadyExistsCode,
    );
    expect(
      await File('${root.path}/target.txt').readAsString(),
      anyOf('creation A', 'creation B'),
    );
  });

  test('conditionally deletes only direct current UTF-8 files', () async {
    final Directory container = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-delete-',
    );
    addTearDown(() => container.delete(recursive: true));
    final Directory root = Directory('${container.path}/root');
    await root.create();
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final File deleted = File('${root.path}/deleted.txt');
    await deleted.writeAsString('delete me');
    final String deletedRevision = (await environment.readFile(
      'deleted.txt',
    )).revision;

    await environment.deleteExistingTextFile('deleted.txt', deletedRevision);

    expect(await deleted.exists(), isFalse);
    await expectLater(
      environment.readFile('deleted.txt'),
      throwsA(_failureWithCode('not_found')),
    );

    final File stale = File('${root.path}/stale.txt');
    await stale.writeAsString('observed');
    final String staleRevision = (await environment.readFile(
      'stale.txt',
    )).revision;
    await stale.writeAsString('external change');
    await expectLater(
      environment.deleteExistingTextFile('stale.txt', staleRevision),
      throwsA(_failureWithCode(environmentRevisionConflictCode)),
    );
    expect(await stale.readAsString(), 'external change');

    final Directory directory = Directory('${root.path}/directory');
    await directory.create();
    await expectLater(
      environment.deleteExistingTextFile('directory', 'opaque'),
      throwsA(_failureWithCode('not_regular_file')),
    );
    await expectLater(
      environment.deleteExistingTextFile('missing.txt', 'opaque'),
      throwsA(_failureWithCode('not_found')),
    );

    final File aliasTarget = File('${root.path}/alias-target.txt');
    await aliasTarget.writeAsString('alias target');
    final Link alias = Link('${root.path}/alias.txt');
    await alias.create(aliasTarget.path);
    await expectLater(
      environment.deleteExistingTextFile('alias.txt', 'opaque'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    expect(await aliasTarget.readAsString(), 'alias target');
    expect(
      await FileSystemEntity.type(alias.path, followLinks: false),
      FileSystemEntityType.link,
    );

    final Directory realDirectory = Directory('${root.path}/real-directory');
    await realDirectory.create();
    final File nestedTarget = File('${realDirectory.path}/target.txt');
    await nestedTarget.writeAsString('nested target');
    final Link parentAlias = Link('${root.path}/parent-alias');
    await parentAlias.create(realDirectory.path);
    await expectLater(
      environment.deleteExistingTextFile('parent-alias/target.txt', 'opaque'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    expect(await nestedTarget.readAsString(), 'nested target');

    final File oversized = File('${root.path}/oversized.txt');
    await oversized.writeAsBytes(
      List<int>.filled(maximumEnvironmentFileBytes + 1, 0x61),
    );
    await expectLater(
      environment.deleteExistingTextFile('oversized.txt', 'opaque'),
      throwsA(_failureWithCode('file_too_large')),
    );
    expect(await oversized.exists(), isTrue);
    await expectLater(
      environment.deleteExistingTextFile('../outside.txt', 'opaque'),
      throwsA(_failureWithCode('invalid_path')),
    );
  });

  test('serializes duplicate and cross-kind mutations', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-mutation-coordination-',
    );
    addTearDown(() => root.delete(recursive: true));
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final File duplicateDelete = File('${root.path}/duplicate-delete.txt');
    await duplicateDelete.writeAsString('delete once');
    final String deleteRevision = (await environment.readFile(
      'duplicate-delete.txt',
    )).revision;

    final List<Object?> deleteOutcomes =
        await Future.wait<Object?>(<Future<Object?>>[
          environment
              .deleteExistingTextFile('duplicate-delete.txt', deleteRevision)
              .then<Object?>((_) => null)
              .catchError((Object error) => error),
          environment
              .deleteExistingTextFile('duplicate-delete.txt', deleteRevision)
              .then<Object?>((_) => null)
              .catchError((Object error) => error),
        ]);
    expect(
      deleteOutcomes.where((Object? value) => value == null),
      hasLength(1),
    );
    expect(
      deleteOutcomes.whereType<EnvironmentFailure>().single.code,
      'not_found',
    );

    const String emptyRevision = 'e3b0c44298fc1c14';
    final Future<EnvironmentTextFileCreation> create = environment
        .createTextFile('create-delete.txt', '');
    final Future<void> delete = environment.deleteExistingTextFile(
      'create-delete.txt',
      emptyRevision,
    );
    await create;
    await delete;
    expect(await File('${root.path}/create-delete.txt').exists(), isFalse);

    final File replaceDelete = File('${root.path}/replace-delete.txt');
    await replaceDelete.writeAsString('initial');
    final String replacementRevision = (await environment.readFile(
      'replace-delete.txt',
    )).revision;
    final Future<EnvironmentTextFileReplacement> replacement = environment
        .replaceExistingTextFile(
          'replace-delete.txt',
          'replacement',
          replacementRevision,
        );
    final Future<void> staleDelete = environment.deleteExistingTextFile(
      'replace-delete.txt',
      replacementRevision,
    );
    await replacement;
    await expectLater(
      staleDelete,
      throwsA(_failureWithCode(environmentRevisionConflictCode)),
    );
    expect(await replaceDelete.readAsString(), 'replacement');
  });

  test('serializes concurrent conditional replacements', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-concurrency-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File file = File('${root.path}/target.txt');
    await file.writeAsString('initial');
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final String revision = (await environment.readFile('target.txt')).revision;

    final List<Object> outcomes = await Future.wait<Object>(<Future<Object>>[
      environment
          .replaceExistingTextFile('target.txt', 'replacement A', revision)
          .then<Object>((EnvironmentTextFileReplacement value) => value)
          .catchError((Object error) => error),
      environment
          .replaceExistingTextFile('target.txt', 'replacement B', revision)
          .then<Object>((EnvironmentTextFileReplacement value) => value)
          .catchError((Object error) => error),
    ]);

    expect(outcomes.whereType<EnvironmentTextFileReplacement>(), hasLength(1));
    expect(
      outcomes.whereType<EnvironmentFailure>().single.code,
      'revision_conflict',
    );
    final String finalText = await file.readAsString();
    expect(finalText, anyOf('replacement A', 'replacement B'));
    final EnvironmentTextFileReplacement winner = outcomes
        .whereType<EnvironmentTextFileReplacement>()
        .single;
    expect(
      (await environment.readFile('target.txt')).revision,
      winner.revision,
    );
  });

  test('rejects terminal symbolic-link file aliases', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-terminal-alias-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File file = File('${root.path}/target.txt');
    await file.writeAsString('initial');
    final Link alias = Link('${root.path}/target-alias.txt');
    await alias.create(file.path);
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final String revision = (await environment.readFile('target.txt')).revision;

    await expectLater(
      environment.readFile('target-alias.txt'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      environment.replaceExistingTextFile(
        'target-alias.txt',
        'replacement',
        revision,
      ),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    expect(await file.readAsString(), 'initial');
    expect(
      await FileSystemEntity.type(alias.path, followLinks: false),
      FileSystemEntityType.link,
    );
  });

  test('rejects symbolic-link parent aliases', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-parent-alias-',
    );
    addTearDown(() => root.delete(recursive: true));
    final Directory realDirectory = Directory('${root.path}/real-directory');
    await realDirectory.create();
    final File file = File('${realDirectory.path}/target.txt');
    await file.writeAsString('initial');
    final Link aliasDirectory = Link('${root.path}/alias-directory');
    await aliasDirectory.create(realDirectory.path);
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final String revision = (await environment.readFile(
      'real-directory/target.txt',
    )).revision;

    await expectLater(
      environment.readFile('alias-directory/target.txt'),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      environment.replaceExistingTextFile(
        'alias-directory/target.txt',
        'replacement',
        revision,
      ),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    expect(await file.readAsString(), 'initial');
    expect(
      await FileSystemEntity.type(aliasDirectory.path, followLinks: false),
      FileSystemEntityType.link,
    );
  });

  test(
    'staged replacement preserves POSIX file permissions',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'adele-worktree-environment-permissions-',
      );
      addTearDown(() => root.delete(recursive: true));
      final File file = File('${root.path}/executable.sh');
      await file.writeAsString('#!/bin/sh\nexit 0\n');
      final int permissions = int.parse('751', radix: 8);
      final ProcessResult chmod = await Process.run('chmod', <String>[
        permissions.toRadixString(8),
        file.path,
      ]);
      expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
      final WorktreeEnvironment environment = WorktreeEnvironment(root);
      final String revision = (await environment.readFile(
        'executable.sh',
      )).revision;

      await environment.replaceExistingTextFile(
        'executable.sh',
        '#!/bin/sh\nexit 1\n',
        revision,
      );

      expect((await file.stat()).mode & 0x1ff, permissions);
      expect(await file.readAsString(), '#!/bin/sh\nexit 1\n');
      expect(
        await root
            .list()
            .where(
              (FileSystemEntity entity) =>
                  _entityName(entity.path).startsWith('.adele-replacement-'),
            )
            .toList(),
        isEmpty,
      );
    },
    skip: Platform.isWindows
        ? 'Windows does not expose POSIX permission bits.'
        : false,
  );

  test('confines and bounds conditional replacement', () async {
    final Directory container = await Directory.systemTemp.createTemp(
      'adele-worktree-environment-mutation-',
    );
    addTearDown(() => container.delete(recursive: true));
    final Directory root = Directory('${container.path}/root');
    await root.create();
    final File target = File('${root.path}/target.txt');
    await target.writeAsString('inside');
    final File outside = File('${container.path}/outside.txt');
    await outside.writeAsString('outside');
    await Link('${root.path}/outside-link.txt').create(outside.path);
    final WorktreeEnvironment environment = WorktreeEnvironment(root);
    final String revision = (await environment.readFile('target.txt')).revision;

    await expectLater(
      environment.replaceExistingTextFile(
        '../outside.txt',
        'escaped',
        revision,
      ),
      throwsA(_failureWithCode('invalid_path')),
    );
    await expectLater(
      environment.replaceExistingTextFile(
        'outside-link.txt',
        'escaped',
        'opaque',
      ),
      throwsA(_failureWithCode('path_alias_unsupported')),
    );
    await expectLater(
      environment.replaceExistingTextFile('missing.txt', 'created', 'opaque'),
      throwsA(_failureWithCode('not_found')),
    );
    await expectLater(
      environment.replaceExistingTextFile(
        'target.txt',
        'a' * (maximumEnvironmentFileBytes + 1),
        revision,
      ),
      throwsA(_failureWithCode('file_too_large')),
    );

    expect(await outside.readAsString(), 'outside');
    expect(await target.readAsString(), 'inside');
    expect(await File('${root.path}/missing.txt').exists(), isFalse);
  });

  group(
    'shell commands',
    () {
      for (final selection in [
        (shell: '/bin/bash', dialect: 'bash'),
        (shell: '/bin/sh', dialect: 'posix'),
      ]) {
        test(
          '${selection.shell} preserves raw shell syntax and exit data',
          () async {
            final fixture = await _createProcessFixture(
              shellEnvironment: {
                'SHELL': selection.shell,
                'PATH': '/usr/bin:/bin',
              },
            );
            final root = fixture.provider.liveObjects
                .resolve(fixture.environment.id)
                .root;
            final profile = await fixture.provider.describeShell(
              fixture.environment.id,
            );
            expect(profile.dialect, selection.dialect);
            expect(
              await File(profile.interpreter).resolveSymbolicLinks(),
              await File(selection.shell).resolveSymbolicLinks(),
            );
            final events = await fixture.provider
                .runShellCommand(
                  fixture.environment.id,
                  EnvironmentShellCommandRequest(
                    command: r'''
literal='spaces ; $(touch should-not-run) * [literal] "double"'
printf '%s\n' "$literal" > 'shell output.txt'
printf 'alpha\nbeta\n' | while IFS= read -r line; do printf '<%s>' "$line"; done
printf '\n'
false && printf not-run
false || printf 'recovered\n'
printf 'first\n' > 'chain.txt' && printf 'second\n' >> 'chain.txt'
printf 'stderr-only\n' >&2
exit 23
''',
                    expectedProfileId: profile.profileId,
                    relativeWorkingDirectory: '',
                    timeoutSeconds: 5,
                  ),
                )
                .toList();

            expect(
              _outputText(
                events,
                stream: EnvironmentProcessOutputStream.stdout,
              ),
              '<alpha><beta>\nrecovered\n',
            );
            expect(
              _outputText(
                events,
                stream: EnvironmentProcessOutputStream.stderr,
              ),
              'stderr-only\n',
            );
            expect(
              await File('${root.path}/shell output.txt').readAsString(),
              'spaces ; \$(touch should-not-run) * [literal] "double"\n',
            );
            expect(
              await File('${root.path}/chain.txt').readAsString(),
              'first\nsecond\n',
            );
            expect(await File('${root.path}/should-not-run').exists(), isFalse);
            expect(events.last.kind, EnvironmentProcessEventKind.completed);
            expect(
              _completion(events).termination,
              EnvironmentProcessTermination.exited,
            );
            expect(_completion(events).exitCode, 23);
            expect(_completion(events).stdoutTruncated, isFalse);
            expect(_completion(events).stderrTruncated, isFalse);
            for (final exitCode in [126, 127]) {
              final exited = await fixture.provider
                  .runShellCommand(
                    fixture.environment.id,
                    EnvironmentShellCommandRequest(
                      command: 'exit $exitCode',
                      expectedProfileId: profile.profileId,
                      relativeWorkingDirectory: '',
                      timeoutSeconds: 5,
                    ),
                  )
                  .toList();
              expect(
                _completion(exited).termination,
                EnvironmentProcessTermination.exited,
              );
              expect(_completion(exited).exitCode, exitCode);
            }
            expect(
              (await fixture.provider.describeShell(
                fixture.environment.id,
              )).profileId,
              profile.profileId,
            );
          },
        );
      }

      test('only absent SHELL selects /bin/sh independently of PATH', () async {
        final fixture = await _createProcessFixture(
          shellEnvironment: {'PATH': '/adele-no-shell-search-directory'},
        );
        final profile = await fixture.provider.describeShell(
          fixture.environment.id,
        );
        expect(profile.dialect, 'posix');
        expect(
          await File(profile.interpreter).resolveSymbolicLinks(),
          await File('/bin/sh').resolveSymbolicLinks(),
        );
        final events = await fixture.provider
            .runShellCommand(
              fixture.environment.id,
              EnvironmentShellCommandRequest(
                command: 'printf fallback',
                expectedProfileId: profile.profileId,
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            )
            .toList();
        expect(_outputText(events), 'fallback');
        expect(_completion(events).exitCode, 0);
      });

      test(
        'resolves literal SHELL through PATH at the Environment root',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': 'chosen-shell', 'PATH': 'shell-bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          await Directory('${root.path}/shell-bin').create();
          await Link('${root.path}/shell-bin/chosen-shell').create('/bin/bash');
          final nested = await Directory(
            '${root.path}/nested/shell-bin',
          ).create(recursive: true);
          await Link(
            '${nested.path}/chosen-shell',
          ).create(Platform.resolvedExecutable);
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          expect(profile.dialect, 'bash');
          expect(
            await File(profile.interpreter).resolveSymbolicLinks(),
            await File('/bin/bash').resolveSymbolicLinks(),
          );
          final events = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command:
                      r'''values=('one two' 'three'); [[ -n "$BASH_VERSION" ]] && printf '<%s>' "${values[@]}"''',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: 'nested',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(events), '<one two><three>');
          expect(_completion(events).exitCode, 0);
        },
      );

      test('Bash selected through a sh alias retains POSIX mode', () async {
        final fixture = await _createProcessFixture(
          shellEnvironment: {'SHELL': './sh', 'PATH': '/usr/bin:/bin'},
        );
        final root = fixture.provider.liveObjects
            .resolve(fixture.environment.id)
            .root;
        await Link('${root.path}/sh').create('/bin/bash');
        final profile = await fixture.provider.describeShell(
          fixture.environment.id,
        );
        expect(profile.dialect, 'posix');
        final events = await fixture.provider
            .runShellCommand(
              fixture.environment.id,
              EnvironmentShellCommandRequest(
                command: 'shopt -oq posix && printf posix',
                expectedProfileId: profile.profileId,
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            )
            .toList();
        expect(_outputText(events), 'posix');
        expect(_completion(events).exitCode, 0);
      });

      for (final selection in [
        (name: 'empty', shell: ''),
        (name: 'whitespace', shell: '   '),
        (name: 'missing', shell: '/adele-missing-shell'),
        (name: 'not in PATH', shell: 'bash'),
        (name: 'command instead of executable', shell: '/bin/bash -c'),
        (name: 'unsupported', shell: Platform.resolvedExecutable),
        (name: 'nonexecutable', shell: './bash'),
      ]) {
        test(
          '${selection.name} SHELL fails without fallback or command effects',
          () async {
            final fixture = await _createProcessFixture(
              shellEnvironment: {
                'SHELL': selection.shell,
                'PATH': '/adele-no-shell-search-directory',
              },
            );
            final root = fixture.provider.liveObjects
                .resolve(fixture.environment.id)
                .root;
            if (selection.name == 'nonexecutable') {
              await File(
                '${root.path}/bash',
              ).writeAsString('#!/bin/sh\nprintf unexpected\n');
            }
            await expectLater(
              fixture.provider.describeShell(fixture.environment.id),
              throwsA(_failureWithCode(environmentShellUnavailableCode)),
            );
            await expectLater(
              fixture.provider.runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf spawned > shell-spawned.txt',
                  expectedProfileId: 'unavailable-profile',
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              ),
              emitsInOrder([
                emitsError(_failureWithCode(environmentShellUnavailableCode)),
                emitsDone,
              ]),
            );
            expect(
              await File('${root.path}/shell-spawned.txt').exists(),
              isFalse,
            );
          },
        );
      }

      for (final executable in [
        (name: 'plain executable text', header: ''),
        (
          name: 'missing shebang interpreter',
          header: '#!/adele-missing-interpreter\n',
        ),
        (name: 'script with native shebang interpreter', header: '#!/bin/sh\n'),
      ]) {
        test(
          '${executable.name} is unavailable without shell substitution',
          () async {
            final fixture = await _createProcessFixture(
              shellEnvironment: {'SHELL': './bash', 'PATH': '/usr/bin:/bin'},
            );
            final root = fixture.provider.liveObjects
                .resolve(fixture.environment.id)
                .root;
            final shell = File('${root.path}/bash');
            await shell.writeAsString(
              '${executable.header}printf substituted > substituted-shell.txt\n',
            );
            final chmod = await Process.run('chmod', ['700', shell.path]);
            expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
            await expectLater(
              fixture.provider.describeShell(fixture.environment.id),
              throwsA(_failureWithCode(environmentShellUnavailableCode)),
            );
            await expectLater(
              fixture.provider.runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf unexpected',
                  expectedProfileId: 'unavailable-profile',
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              ),
              emitsError(_failureWithCode(environmentShellUnavailableCode)),
            );
            expect(
              await File('${root.path}/substituted-shell.txt').exists(),
              isFalse,
            );
          },
        );
      }

      test(
        'rejects a shell script backed by an executable plain-text interpreter',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': './bash', 'PATH': '/usr/bin:/bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final interpreter = File(
            '${fixture.container.path}/plain-interpreter',
          );
          await interpreter.writeAsString(
            'printf interpreter > script-backed-shell.txt\n',
          );
          final shell = File('${root.path}/bash');
          await shell.writeAsString(
            '#!${interpreter.path}\nprintf substituted > script-backed-shell.txt\n',
          );
          final chmod = await Process.run('chmod', [
            '700',
            interpreter.path,
            shell.path,
          ]);
          expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
          await expectLater(
            fixture.provider.describeShell(fixture.environment.id),
            throwsA(_failureWithCode(environmentShellUnavailableCode)),
          );
          await expectLater(
            fixture.provider.runShellCommand(
              fixture.environment.id,
              EnvironmentShellCommandRequest(
                command: 'printf unexpected',
                expectedProfileId: 'unavailable-profile',
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            ),
            emitsInOrder([
              emitsError(_failureWithCode(environmentShellUnavailableCode)),
              emitsDone,
            ]),
          );
          expect(
            await File('${root.path}/script-backed-shell.txt').exists(),
            isFalse,
          );
        },
      );

      test(
        'snapshots shell configuration and changes profiles with provider generation',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/bash', 'PATH': '/usr/bin:/bin'},
          );
          final originalEnvironment = Map<String, String>.of(
            fixture.shellEnvironment!,
          );
          fixture.shellEnvironment!.addAll({
            'SHELL': '/bin/sh',
            'PATH': '/adele-changed-path',
            'HOME': '${fixture.container.path}/changed-home',
          });
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          expect(profile.dialect, 'bash');
          final events = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command:
                      r'''test -n "$BASH_VERSION" && printf '%s\n%s\n' "$HOME" "$PATH"''',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(
            _outputText(events),
            '${originalEnvironment['HOME']}\n${originalEnvironment['PATH']}\n',
          );
          expect(_completion(events).exitCode, 0);
          expect(
            (await fixture.provider.describeShell(
              fixture.environment.id,
            )).profileId,
            profile.profileId,
          );

          final replacement = GitWorktreeEnvironmentProvider(
            liveObjects: fixture.provider.liveObjects,
            shellEnvironment: originalEnvironment,
          );
          addTearDown(replacement.close);
          final replacementProfile = await replacement.describeShell(
            fixture.environment.id,
          );
          expect(replacementProfile.interpreter, profile.interpreter);
          expect(replacementProfile.dialect, profile.dialect);
          expect(replacementProfile.profileId, isNot(profile.profileId));
          await expectLater(
            replacement.runShellCommand(
              fixture.environment.id,
              EnvironmentShellCommandRequest(
                command: 'printf stale > stale-generation.txt',
                expectedProfileId: profile.profileId,
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            ),
            emitsError(_failureWithCode(environmentShellProfileChangedCode)),
          );
          final root = replacement.liveObjects
              .resolve(fixture.environment.id)
              .root;
          expect(
            await File('${root.path}/stale-generation.txt').exists(),
            isFalse,
          );
          final fresh = await replacement
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf fresh',
                  expectedProfileId: replacementProfile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(fresh), 'fresh');
          expect(_completion(fresh).exitCode, 0);
        },
      );

      test(
        'rejects another Environment profile in the same provider generation',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/bash', 'PATH': '/usr/bin:/bin'},
          );
          final second = _environment(
            fixture.environment.task.project.sourceLocation,
            taskId: 'task-other-shell',
            environmentId: 'environment-other-shell',
            title: 'Other shell Environment',
          );
          await fixture.provider.establish(second);
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final secondProfile = await fixture.provider.describeShell(second.id);
          expect(secondProfile.interpreter, profile.interpreter);
          expect(secondProfile.dialect, profile.dialect);
          expect(secondProfile.profileId, isNot(profile.profileId));
          await expectLater(
            fixture.provider.runShellCommand(
              second.id,
              EnvironmentShellCommandRequest(
                command: 'printf foreign > foreign-profile.txt',
                expectedProfileId: profile.profileId,
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            ),
            emitsInOrder([
              emitsError(_failureWithCode(environmentShellProfileChangedCode)),
              emitsDone,
            ]),
          );
          final root = fixture.provider.liveObjects.resolve(second.id).root;
          expect(
            await File('${root.path}/foreign-profile.txt').exists(),
            isFalse,
          );
          final events = await fixture.provider
              .runShellCommand(
                second.id,
                EnvironmentShellCommandRequest(
                  command: 'printf own-profile',
                  expectedProfileId: secondProfile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(events), 'own-profile');
          expect(_completion(events).exitCode, 0);
        },
      );

      test(
        'does not load interactive login or injected Bash startup files',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {
              'SHELL': '/bin/bash',
              'PATH': '/usr/bin:/bin',
              'BASH_ENV': 'injected-startup',
              'ENV': 'injected-startup',
              'GIT_DIR': '/foreign-git-directory',
            },
          );
          final home = fixture.shellEnvironment!['HOME']!;
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          for (final path in [
            '$home/.bashrc',
            '$home/.bash_profile',
            '${root.path}/injected-startup',
          ]) {
            await File(path).writeAsString('printf startup-loaded\nexit 91\n');
          }
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final events = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command:
                      r'''printf '%s\n%s\n%s\n' "${BASH_ENV-unset}" "${ENV-unset}" "${GIT_DIR-unset}"''',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(events), 'unset\nunset\nunset\n');
          expect(_completion(events).exitCode, 0);
        },
      );

      test(
        'revalidates shell retargeting executable mode changes and deletion',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {
              'SHELL': './chosen-shell',
              'PATH': '/usr/bin:/bin',
            },
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final link = await Link(
            '${root.path}/chosen-shell',
          ).create('/bin/bash');
          final replacementDirectory = await Directory(
            '${fixture.container.path}/replacement-shell',
          ).create();
          final replacement = await File(
            '/bin/bash',
          ).copy('${replacementDirectory.path}/bash');
          final chmod = await Process.run('chmod', ['700', replacement.path]);
          expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final stale = fixture.provider.runShellCommand(
            fixture.environment.id,
            EnvironmentShellCommandRequest(
              command: 'printf stale > stale-shell.txt',
              expectedProfileId: profile.profileId,
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          );
          await link.update(replacement.path);
          await expectLater(
            stale,
            emitsError(_failureWithCode(environmentShellProfileChangedCode)),
          );
          expect(await File('${root.path}/stale-shell.txt').exists(), isFalse);
          final changed = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          expect(changed.profileId, isNot(profile.profileId));
          final fresh = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf retargeted',
                  expectedProfileId: changed.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(fresh), 'retargeted');
          expect(_completion(fresh).exitCode, 0);

          final changedMode = await Process.run('chmod', [
            '500',
            replacement.path,
          ]);
          expect(
            changedMode.exitCode,
            0,
            reason: changedMode.stderr.toString(),
          );
          await expectLater(
            fixture.provider.runShellCommand(
              fixture.environment.id,
              EnvironmentShellCommandRequest(
                command: 'printf stale > stale-mode.txt',
                expectedProfileId: changed.profileId,
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            ),
            emitsError(_failureWithCode(environmentShellProfileChangedCode)),
          );
          expect(await File('${root.path}/stale-mode.txt').exists(), isFalse);
          final modeProfile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          expect(modeProfile.profileId, isNot(changed.profileId));
          expect(modeProfile.interpreter, changed.interpreter);
          expect(modeProfile.dialect, changed.dialect);
          final modeEvents = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf fresh-mode',
                  expectedProfileId: modeProfile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .toList();
          expect(_outputText(modeEvents), 'fresh-mode');
          expect(_completion(modeEvents).exitCode, 0);

          final deleted = fixture.provider.runShellCommand(
            fixture.environment.id,
            EnvironmentShellCommandRequest(
              command: 'printf deleted > deleted-shell.txt',
              expectedProfileId: modeProfile.profileId,
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          );
          await link.delete();
          await expectLater(
            fixture.provider.describeShell(fixture.environment.id),
            throwsA(_failureWithCode(environmentShellUnavailableCode)),
          );
          await expectLater(
            deleted,
            emitsError(_failureWithCode(environmentShellUnavailableCode)),
          );
          expect(
            await File('${root.path}/deleted-shell.txt').exists(),
            isFalse,
          );
        },
      );

      test(
        'confines root nested and aliased working directories before launch',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final nested = await Directory('${root.path}/nested-shell').create();
          await Link('${root.path}/inside-link').create(nested.path);
          final outside = await Directory(
            '${fixture.container.path}/outside-shell',
          ).create();
          await Link('${root.path}/outside-link').create(outside.path);
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          for (final location in [
            (relative: '', expected: root.path),
            (relative: './nested-shell//', expected: nested.path),
            (relative: 'inside-link', expected: nested.path),
          ]) {
            final events = await fixture.provider
                .runShellCommand(
                  fixture.environment.id,
                  EnvironmentShellCommandRequest(
                    command: 'pwd -P',
                    expectedProfileId: profile.profileId,
                    relativeWorkingDirectory: location.relative,
                    timeoutSeconds: 5,
                  ),
                )
                .toList();
            expect(_outputText(events), '${location.expected}\n');
            expect(_completion(events).exitCode, 0);
          }
          for (final invalid in [
            (path: '..', code: 'invalid_path'),
            (path: root.path, code: 'invalid_path'),
            (path: 'outside-link', code: 'outside_root'),
            (path: 'missing-directory', code: 'not_found'),
            (path: 'README.md', code: 'not_directory'),
          ]) {
            await expectLater(
              fixture.provider.runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: r'''printf spawned > "$HOME/cwd-spawned"''',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: invalid.path,
                  timeoutSeconds: 5,
                ),
              ),
              emitsError(_failureWithCode(invalid.code)),
            );
          }
          expect(
            await File(
              '${fixture.shellEnvironment!['HOME']}/cwd-spawned',
            ).exists(),
            isFalse,
          );
        },
      );

      test(
        'closes stdin to EOF instead of leaving a shell read blocked',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final events = await fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command:
                      'if IFS= read -r value; then exit 41; fi; printf eof',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 2,
                ),
              )
              .toList()
              .timeout(const Duration(seconds: 5));
          expect(_outputText(events), 'eof');
          expect(
            _completion(events).termination,
            EnvironmentProcessTermination.exited,
          );
          expect(_completion(events).exitCode, 0);
        },
      );

      test(
        'is lazy and rejects a mismatched expected profile without execution',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final marker = File('${root.path}/lazy-shell.txt');
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final stream = fixture.provider.runShellCommand(
            fixture.environment.id,
            EnvironmentShellCommandRequest(
              command: 'printf listened > lazy-shell.txt',
              expectedProfileId: profile.profileId,
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(await marker.exists(), isFalse);
          final events = await stream.toList();
          expect(await marker.readAsString(), 'listened');
          expect(_completion(events).exitCode, 0);

          final stale = fixture.provider.runShellCommand(
            fixture.environment.id,
            EnvironmentShellCommandRequest(
              command: 'printf overwritten > lazy-shell.txt',
              expectedProfileId: 'not-the-observed-profile',
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          );
          await expectLater(
            stale,
            emitsInOrder([
              emitsError(_failureWithCode(environmentShellProfileChangedCode)),
              emitsDone,
            ]),
          );
          expect(await marker.readAsString(), 'listened');
        },
      );

      test(
        'close fences an in-flight shell description before publication',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/bash', 'PATH': '/usr/bin:/bin'},
          );
          final discovery = fixture.provider.describeShell(
            fixture.environment.id,
          );
          final rejected = expectLater(
            discovery,
            throwsA(_failureWithCode('process_provider_closed')),
          );
          await fixture.provider.close().timeout(const Duration(seconds: 5));
          await rejected.timeout(const Duration(seconds: 5));
          expect(fixture.provider.liveObjects.length, 0);
        },
      );

      test(
        'close prevents an unlistened shell command from starting later',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final marker = File('${root.path}/deferred-shell.txt');
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final stream = fixture.provider.runShellCommand(
            fixture.environment.id,
            EnvironmentShellCommandRequest(
              command: 'printf started > deferred-shell.txt',
              expectedProfileId: profile.profileId,
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          );
          await fixture.provider.close().timeout(const Duration(seconds: 5));
          expect(await marker.exists(), isFalse);
          await expectLater(
            stream,
            emitsInOrder([
              emitsError(_failureWithCode('process_provider_closed')),
              emitsDone,
            ]),
          ).timeout(const Duration(seconds: 5));
          expect(await marker.exists(), isFalse);
          expect(fixture.provider.liveObjects.length, 0);
        },
      );

      test(
        'immediate subscription cancellation prevents shell command effects',
        () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final root = fixture.provider.liveObjects
              .resolve(fixture.environment.id)
              .root;
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final events = <EnvironmentProcessEvent>[];
          final failures = <Object>[];
          final subscription = fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  command: 'printf started > cancelled-shell.txt',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: 5,
                ),
              )
              .listen(events.add, onError: failures.add);
          addTearDown(subscription.cancel);
          await subscription.cancel().timeout(const Duration(seconds: 5));
          expect(events, isEmpty);
          expect(failures, isEmpty);
          expect(
            await File('${root.path}/cancelled-shell.txt').exists(),
            isFalse,
          );
        },
      );

      for (final stop in ['timeout', 'cancellation', 'shutdown']) {
        test('$stop terminates and reaps the owned shell and child', () async {
          final fixture = await _createProcessFixture(
            shellEnvironment: {'SHELL': '/bin/sh', 'PATH': '/usr/bin:/bin'},
          );
          final profile = await fixture.provider.describeShell(
            fixture.environment.id,
          );
          final started = Completer<void>();
          final done = Completer<void>();
          final events = <EnvironmentProcessEvent>[];
          final failures = <Object>[];
          final text = StringBuffer();
          final pids = <int>[];
          addTearDown(() {
            for (final pid in pids) {
              Process.killPid(pid, ProcessSignal.sigkill);
            }
          });
          final subscription = fixture.provider
              .runShellCommand(
                fixture.environment.id,
                EnvironmentShellCommandRequest(
                  // As in the direct timeout test, a native leader reaps its child
                  // after TERM without spending the deadline on Dart JIT startup.
                  command:
                      r'''sleep 300 & child=$!; trap 'wait "$child"; exit 0' TERM; printf 'owned:%s:%s\n' "$$" "$child"; wait "$child"''',
                  expectedProfileId: profile.profileId,
                  relativeWorkingDirectory: '',
                  timeoutSeconds: stop == 'timeout' ? 1 : 20,
                ),
              )
              .listen(
                (event) {
                  events.add(event);
                  if (event.output case final output?) {
                    text.write(output.text);
                    final match = RegExp(
                      r'owned:(\d+):(\d+)\n',
                    ).firstMatch(text.toString());
                    if (match != null && !started.isCompleted) {
                      pids.addAll([int.parse(match[1]!), int.parse(match[2]!)]);
                      started.complete();
                    }
                  }
                },
                onError: failures.add,
                onDone: done.complete,
              );
          addTearDown(subscription.cancel);
          await started.future.timeout(const Duration(seconds: 5));
          if (stop == 'timeout') {
            await done.future.timeout(const Duration(seconds: 10));
            expect(
              _completion(events).termination,
              EnvironmentProcessTermination.timedOut,
            );
            expect(_completion(events).exitCode, isNull);
          } else if (stop == 'cancellation') {
            await subscription.cancel().timeout(const Duration(seconds: 5));
            expect(events.every((event) => event.completed == null), isTrue);
          } else {
            await fixture.provider.close().timeout(const Duration(seconds: 5));
            await done.future.timeout(const Duration(seconds: 5));
            expect(fixture.provider.liveObjects.length, 0);
            expect(events.every((event) => event.completed == null), isTrue);
          }
          expect(failures, isEmpty);
          for (final pid in pids) {
            expect(await Directory('/proc/$pid').exists(), isFalse);
          }
          pids.clear();
        });
      }
    },
    skip: !Platform.isLinux ? 'Shell execution is Linux-only.' : false,
  );

  test(
    'streams direct argv stdout stderr ordering and nonzero exits',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();

      final List<EnvironmentProcessEvent> stdoutEvents = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['stdout'], timeoutSeconds: 601),
          )
          .toList();
      final List<EnvironmentProcessOutput> stdoutOutput = _outputs(
        stdoutEvents,
      );
      expect(
        stdoutOutput
            .where(
              (EnvironmentProcessOutput output) =>
                  output.stream == EnvironmentProcessOutputStream.stdout,
            )
            .map((EnvironmentProcessOutput output) => output.text)
            .join(),
        'stdout-one|stdout-two',
      );
      expect(stdoutOutput, hasLength(greaterThanOrEqualTo(2)));
      expect(stdoutEvents.last.kind, EnvironmentProcessEventKind.completed);
      expect(_completion(stdoutEvents).exitCode, 0);

      final List<EnvironmentProcessEvent> interleaved = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['interleaved']),
          )
          .toList();
      expect(
        _outputs(interleaved).map(
          (EnvironmentProcessOutput output) =>
              '${output.stream.name}:${output.text}',
        ),
        <String>[
          'stdout:out-one|',
          'stderr:err-one|',
          'stdout:out-two|',
          'stderr:err-two',
        ],
      );

      const String literal = r'spaces ; $(not-run) * [literal]';
      final List<EnvironmentProcessEvent> literalEvents = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['literal', literal]),
          )
          .toList();
      expect(_outputText(literalEvents).trim(), literal);

      final List<EnvironmentProcessEvent> nonzero = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['exit', '23'], timeoutSeconds: 1800),
          )
          .toList();
      expect(
        _completion(nonzero).termination,
        EnvironmentProcessTermination.exited,
      );
      expect(_completion(nonzero).exitCode, 23);

      await expectLater(
        fixture.provider.runForegroundProcess(
          fixture.environment.id,
          EnvironmentForegroundProcessRequest(
            program: 'adele-executable-that-does-not-exist',
            arguments: const <String>[],
            relativeWorkingDirectory: '',
            timeoutSeconds: 5,
          ),
        ),
        emitsError(_failureWithCode('process_executable_not_found')),
      );
      final File notExecutable = File(
        '${fixture.container.path}/not-executable',
      );
      await notExecutable.writeAsString('#!/bin/sh\nexit 0\n');
      await expectLater(
        fixture.provider.runForegroundProcess(
          fixture.environment.id,
          EnvironmentForegroundProcessRequest(
            program: notExecutable.path,
            arguments: const <String>[],
            relativeWorkingDirectory: '',
            timeoutSeconds: 5,
          ),
        ),
        emitsError(_failureWithCode('process_start_failed')),
      );
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'uses effective executable access instead of aggregate mode bits',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final File ownerDenied = File(
        '${fixture.container.path}/owner-denied-executable',
      );
      await ownerDenied.writeAsString('#!/bin/sh\nprintf unexpected\n');
      final ProcessResult chmod = await Process.run('chmod', <String>[
        '001',
        ownerDenied.path,
      ]);
      expect(chmod.exitCode, 0, reason: chmod.stderr.toString());

      await expectLater(
        fixture.provider.runForegroundProcess(
          fixture.environment.id,
          EnvironmentForegroundProcessRequest(
            program: ownerDenied.path,
            arguments: const <String>[],
            relativeWorkingDirectory: '',
            timeoutSeconds: 5,
          ),
        ),
        emitsError(_failureWithCode('process_start_failed')),
      );

      final List<EnvironmentProcessEvent> executable = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['stdout']),
          )
          .toList();
      expect(_completion(executable).exitCode, 0);
    },
    skip: !Platform.isLinux
        ? 'Foreground execution is Linux-only.'
        : _runningAsRoot
        ? 'Root effective-execute semantics differ.'
        : false,
  );

  test(
    'confines root nested and symbolic-link process working directories',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final Directory root = fixture.provider.liveObjects
          .resolve(fixture.environment.id)
          .root;
      final Directory nested = Directory('${root.path}/nested-process')
        ..createSync();
      final Link insideAlias = Link('${root.path}/inside-directory-link')
        ..createSync(nested.path);
      final Directory outside = Directory(
        '${fixture.container.path}/outside-process',
      )..createSync();
      final Link outsideAlias = Link('${root.path}/outside-directory-link')
        ..createSync(outside.path);

      Future<String> cwd(String relativeWorkingDirectory) async => _outputText(
        await fixture.provider
            .runForegroundProcess(
              fixture.environment.id,
              fixture.request(<String>[
                'cwd',
              ], relativeWorkingDirectory: relativeWorkingDirectory),
            )
            .toList(),
      ).trim();

      expect(await cwd(''), root.path);
      expect(await cwd('./nested-process//'), nested.path);
      expect(await cwd('inside-directory-link'), nested.path);

      final File marker = File('${fixture.container.path}/spawned.txt');
      for (final ({String path, String code}) invalid
          in <({String path, String code})>[
            (path: '..', code: 'invalid_path'),
            (path: root.absolute.path, code: 'invalid_path'),
            (path: 'outside-directory-link', code: 'outside_root'),
          ]) {
        await expectLater(
          fixture.provider.runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>[
              'spawn-marker',
              marker.path,
            ], relativeWorkingDirectory: invalid.path),
          ),
          emitsError(_failureWithCode(invalid.code)),
        );
      }
      expect(await marker.exists(), isFalse);
      expect(await insideAlias.exists(), isTrue);
      expect(await outsideAlias.exists(), isTrue);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'times out and terminates the owned process tree',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();

      // A native fixture avoids spending the one-second execution timeout on
      // Dart JIT startup. The leader reaps its child after the group receives TERM.
      final List<EnvironmentProcessEvent> events = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            EnvironmentForegroundProcessRequest(
              program: '/bin/sh',
              arguments: [
                '-c',
                r'''sleep 300 & child=$!; trap 'wait "$child"; exit 0' TERM; printf 'owned:%s:%s\n' "$$" "$child"; wait "$child"''',
              ],
              relativeWorkingDirectory: '',
              timeoutSeconds: 1,
            ),
          )
          .toList();

      final match = RegExp(
        r'owned:(\d+):(\d+)\n',
      ).firstMatch(_outputText(events));
      expect(match, isNotNull);
      final pids = [int.parse(match![1]!), int.parse(match[2]!)];
      addTearDown(() {
        for (final pid in pids) {
          Process.killPid(pid, ProcessSignal.sigkill);
        }
      });
      expect(
        _completion(events).termination,
        EnvironmentProcessTermination.timedOut,
      );
      expect(_completion(events).exitCode, isNull);
      for (final pid in pids) {
        expect(await Directory('/proc/$pid').exists(), isFalse);
      }
      pids.clear();
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'stream cancellation terminates the owned process tree',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final File sentinel = File(
        '${fixture.container.path}/cancellation-sentinel',
      );
      final Completer<void> started = Completer<void>();
      late final StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['sentinel-parent', sentinel.path]),
          )
          .listen((EnvironmentProcessEvent event) {
            if (event.output?.text.contains('started') ?? false) {
              started.complete();
            }
          });

      await started.future;
      await subscription.cancel();
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await sentinel.exists(), isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'continuously delivers all output beyond old limits and replaces malformed UTF-8',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final List<EnvironmentProcessEvent> bounded = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['bounded-output']),
          )
          .toList();
      final String stdoutText = _outputText(
        bounded,
        stream: EnvironmentProcessOutputStream.stdout,
      );
      final String stderrText = _outputText(
        bounded,
        stream: EnvironmentProcessOutputStream.stderr,
      );

      expect(stdoutText, '${'H' * 600000}${'M' * 600000}${'T' * 600000}');
      expect(stderrText, '${'E' * 600000}${'D' * 600000}${'R' * 600000}');
      expect(
        _outputs(
          bounded,
        ).every((output) => output.text.length <= environmentProcessTextLimit),
        isTrue,
      );
      expect(_completion(bounded).stdoutTruncated, isFalse);
      expect(_completion(bounded).stderrTruncated, isFalse);
      expect(_completion(bounded).exitCode, 0);

      final List<EnvironmentProcessEvent> malformed = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['malformed-output']),
          )
          .toList();
      expect(_outputText(malformed), '\ufffda');
      expect(_completion(malformed).stdoutTruncated, isFalse);

      final List<EnvironmentProcessEvent> nulOutput = await fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['nul-output']),
          )
          .toList();
      expect(_outputText(nulOutput), '\u0000a');
      expect(_completion(nulOutput).exitCode, 0);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'streams partial unicode and control text before exit without duplicate tail',
    () async {
      final fixture = await _createProcessFixture();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final connection = server.first;
      final first = Completer<void>();
      final middle = Completer<void>();
      final done = Completer<void>();
      final events = <EnvironmentProcessEvent>[];
      final text = StringBuffer();
      final expectedMiddle =
          'A\u{1f600}\x1b[31m\r\x00\ufffd${'U' * 16383}\u{1f600}${'L' * 1200000}';
      fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request([
              'unicode-probe',
              '${server.port}',
            ], timeoutSeconds: 20),
          )
          .listen(
            (event) {
              events.add(event);
              if (event.output case final output?) {
                text.write(output.text);
                expect(
                  output.text.length,
                  lessThanOrEqualTo(environmentProcessTextLimit),
                );
                if (!first.isCompleted) first.complete();
                if (text.length == expectedMiddle.length &&
                    !middle.isCompleted) {
                  middle.complete();
                }
              }
            },
            onError: done.completeError,
            onDone: done.complete,
          );
      final socket = await connection.timeout(const Duration(seconds: 5));
      addTearDown(socket.destroy);
      await first.future.timeout(const Duration(seconds: 5));
      expect(text.toString(), 'A');
      socket.add([1]);
      await middle.future.timeout(const Duration(seconds: 5));
      expect(text.toString(), expectedMiddle);
      expect(events.every((event) => event.completed == null), isTrue);
      socket.add([2]);
      await done.future.timeout(const Duration(seconds: 5));
      expect(text.toString(), '$expectedMiddle\ufffd');
      expect(_completion(events).exitCode, 23);
      expect(_completion(events).stdoutTruncated, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'paused reads bound both pipes and resume fairly without output loss',
    () async {
      final fixture = await _createProcessFixture();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final connection = server.first;
      final first = Completer<void>();
      final done = Completer<void>();
      const total = 12 * 1024 * 1024;
      int stdoutCount = 0;
      int stderrCount = 0;
      int? firstStderrAtStdout;
      int? firstFloodStdoutAtStderr;
      EnvironmentProcessCompleted? completion;
      late StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request([
              'flood-probe',
              '${server.port}',
            ], timeoutSeconds: 30),
          )
          .listen(
            (event) {
              if (event.output case final output?) {
                if (!first.isCompleted) {
                  expect(output.text, 'ready');
                  subscription.pause();
                  first.complete();
                  return;
                }
                if (output.stream == EnvironmentProcessOutputStream.stdout) {
                  firstFloodStdoutAtStderr ??= stderrCount;
                  stdoutCount += output.text.length;
                  expect(output.text, 'O' * output.text.length);
                } else {
                  firstStderrAtStdout ??= stdoutCount;
                  stderrCount += output.text.length;
                  expect(output.text, 'E' * output.text.length);
                }
              }
              completion = event.completed ?? completion;
            },
            onError: done.completeError,
            onDone: done.complete,
          );
      addTearDown(subscription.cancel);
      final socket = await connection.timeout(const Duration(seconds: 5));
      addTearDown(socket.destroy);
      final flushed = Completer<void>();
      socket.listen((_) {
        if (!flushed.isCompleted) flushed.complete();
      });
      await first.future.timeout(const Duration(seconds: 5));
      socket.add([1]);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        flushed.isCompleted,
        isFalse,
        reason:
            'The paused pipe must block a producer beyond the admitted-read bound.',
      );
      expect(stdoutCount + stderrCount, 0);
      subscription.resume();
      await flushed.future.timeout(const Duration(seconds: 15));
      await done.future.timeout(const Duration(seconds: 5));
      expect(stdoutCount, total);
      expect(stderrCount, total);
      expect(firstStderrAtStdout, lessThan(total));
      expect(firstFloodStdoutAtStderr, lessThan(total));
      expect(completion!.exitCode, 0);
      expect(completion!.stdoutTruncated, isFalse);
      expect(completion!.stderrTruncated, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'finite admitted backlog drains beyond the hard grace with full String accounting',
    () async {
      final fixture = await _createProcessFixture();
      final clock = _ManualDrainClock();
      final supervisor = GitForegroundProcessSupervisor(
        maximumEventCharacters: 256,
        drainClock: clock,
      );
      addTearDown(supervisor.close);
      final done = Completer<void>();
      var next = Completer<void>();
      final text = StringBuffer();
      final failures = <Object>[];
      final expected = 'prefix:${'x' * 4082}:suffix';
      EnvironmentProcessCompleted? completion;
      late StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = supervisor
          .run(
            environmentId: fixture.environment.id,
            environment: fixture.provider.liveObjects.resolve(
              fixture.environment.id,
            ),
            request: EnvironmentForegroundProcessRequest(
              program: '/bin/sh',
              arguments: [
                '-c',
                r'''printf '%s' "$1"; exit 23''',
                'probe',
                expected,
              ],
              relativeWorkingDirectory: '',
              timeoutSeconds: 10,
            ),
          )
          .listen(
            (event) {
              if (event.output case final output?) {
                text.write(output.text);
                subscription.pause();
                next.complete();
              }
              completion = event.completed ?? completion;
            },
            onError: failures.add,
            onDone: done.complete,
          );
      addTearDown(subscription.cancel);
      await next.future.timeout(const Duration(seconds: 5));
      await clock.started.future.timeout(const Duration(seconds: 5));
      for (
        var delivered = 256;
        delivered <= expected.length;
        delivered += 256
      ) {
        expect(text.length, delivered);
        expect(completion, isNull);
        expect(
          supervisor.pendingOutputCharacters,
          delivered == expected.length ? 0 : expected.length,
          reason: 'Emitted prefixes still belong to the admitted String.',
        );
        clock.elapse(const Duration(milliseconds: 900));
        next = Completer<void>();
        subscription.resume();
        if (delivered < expected.length) {
          await next.future.timeout(const Duration(seconds: 5));
        }
      }
      await done.future.timeout(const Duration(seconds: 5));
      expect(clock.elapsed, greaterThan(const Duration(seconds: 10)));
      expect(failures, isEmpty);
      expect(text.toString(), expected);
      expect(supervisor.pendingOutputCharacters, 0);
      expect(completion!.exitCode, 23);
      expect(completion!.stdoutTruncated, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'normal exit survives a downstream pause beyond the idle grace',
    () async {
      final fixture = await _createProcessFixture();
      final clock = _ManualDrainClock();
      final supervisor = GitForegroundProcessSupervisor(drainClock: clock);
      addTearDown(supervisor.close);
      final first = Completer<void>();
      final done = Completer<void>();
      final events = <EnvironmentProcessEvent>[];
      Object? failure;
      late StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = supervisor
          .run(
            environmentId: fixture.environment.id,
            environment: fixture.provider.liveObjects.resolve(
              fixture.environment.id,
            ),
            request: EnvironmentForegroundProcessRequest(
              program: '/bin/sh',
              arguments: ['-c', 'printf partial; exit 23'],
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          )
          .listen(
            (event) {
              events.add(event);
              if (!first.isCompleted) {
                subscription.pause();
                first.complete();
              }
            },
            onError: (Object error) {
              failure = error;
            },
            onDone: done.complete,
          );
      addTearDown(subscription.cancel);
      await first.future.timeout(const Duration(seconds: 5));
      await clock.started.future.timeout(const Duration(seconds: 5));
      clock.elapse(const Duration(seconds: 2));
      expect(done.isCompleted, isFalse);
      subscription.resume();
      await done.future.timeout(const Duration(seconds: 2));
      expect(failure, isNull);
      expect(_outputText(events), 'partial');
      expect(_completion(events).exitCode, 23);
      expect(_completion(events).stdoutTruncated, isFalse);
      expect(_completion(events).stderrTruncated, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  for (final noisy in [false, true]) {
    test(
      'escaped unfinished pipe holder fails at the ${noisy ? 'hard' : 'idle'} readable-time deadline',
      () async {
        final fixture = await _createProcessFixture();
        final clock = _ManualDrainClock();
        final supervisor = GitForegroundProcessSupervisor(drainClock: clock);
        addTearDown(supervisor.close);
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        final connection = server.first;
        final events = <EnvironmentProcessEvent>[];
        final failures = <Object>[];
        final done = Completer<void>();
        var output = Completer<void>();
        late StreamSubscription<EnvironmentProcessEvent> subscription;
        subscription = supervisor
            .run(
              environmentId: fixture.environment.id,
              environment: fixture.provider.liveObjects.resolve(
                fixture.environment.id,
              ),
              request: fixture.request([
                'escaped-pipe-parent',
                '${server.port}',
              ], timeoutSeconds: 20),
            )
            .listen(
              (event) {
                events.add(event);
                if (event.output != null) {
                  subscription.pause();
                  output.complete();
                }
              },
              onError: failures.add,
              onDone: done.complete,
            );
        addTearDown(subscription.cancel);
        final socket = await connection.timeout(const Duration(seconds: 5));
        addTearDown(socket.destroy);
        final peerLines = StreamIterator(
          socket
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter()),
        );
        addTearDown(peerLines.cancel);
        expect(await peerLines.moveNext(), isTrue);
        final escapedPid = int.parse(peerLines.current);
        addTearDown(() => Process.killPid(escapedPid, ProcessSignal.sigkill));
        await clock.started.future.timeout(const Duration(seconds: 5));
        await clock.whenReading.timeout(const Duration(seconds: 5));
        if (noisy) {
          for (var i = 0; i < 11; i++) {
            clock.elapse(const Duration(milliseconds: 900));
            expect(failures, isEmpty);
            output = Completer<void>();
            socket.add([1]);
            await output.future.timeout(const Duration(seconds: 5));
            clock.elapse(const Duration(seconds: 2));
            expect(failures, isEmpty);
            subscription.resume();
            await clock.whenReading.timeout(const Duration(seconds: 5));
          }
          clock.elapse(const Duration(milliseconds: 100));
        } else {
          clock.elapse(const Duration(seconds: 1));
        }
        await done.future.timeout(const Duration(seconds: 5));
        expect(events.every((event) => event.completed == null), isTrue);
        expect(failures, hasLength(1));
        expect(failures.single, _failureWithCode('process_output_incomplete'));
        final details = (failures.single as EnvironmentFailure).details;
        expect(details['outputIncomplete'], isTrue);
        expect(details['termination'], 'exited');
        expect(details['exitCode'], 23);
        expect(details['stdoutTruncated'], isTrue);
        expect(supervisor.pendingOutputCharacters, 0);
      },
      skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
    );
  }

  test(
    'hard admitted-read overflow fails explicitly and preserves exit evidence',
    () async {
      final fixture = await _createProcessFixture();
      final supervisor = GitForegroundProcessSupervisor(
        maximumPendingOutputCharacters: 1,
      );
      addTearDown(supervisor.close);
      await expectLater(
        supervisor
            .run(
              environmentId: fixture.environment.id,
              environment: fixture.provider.liveObjects.resolve(
                fixture.environment.id,
              ),
              request: EnvironmentForegroundProcessRequest(
                program: '/bin/sh',
                arguments: ['-c', 'printf overflow; exit 23'],
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            )
            .toList(),
        throwsA(
          _failureWithCode('process_output_overflow')
              .having(
                (error) => error.details['outputIncomplete'],
                'incomplete',
                true,
              )
              .having(
                (error) => error.details['exitCode'],
                'exit evidence',
                isA<int>(),
              ),
        ),
      );
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'timeout interrupts blocked output without waiting for consumer credit',
    () async {
      final fixture = await _createProcessFixture();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final connection = server.first;
      final first = Completer<void>();
      final done = Completer<void>();
      int? pid;
      Object? failure;
      late StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            EnvironmentForegroundProcessRequest(
              program: '/bin/bash',
              arguments: [
                '-c',
                'exec 3<>/dev/tcp/127.0.0.1/${server.port}; '
                    r'printf "%s\n" "$$"; exec /usr/bin/yes x',
              ],
              relativeWorkingDirectory: '',
              timeoutSeconds: 1,
            ),
          )
          .listen(
            (event) {
              if (!first.isCompleted) {
                pid = int.parse(event.output!.text.split('\n').first);
                subscription.pause();
                first.complete();
              } else {
                fail(
                  'No output or completion is allowed after failed paused drain.',
                );
              }
            },
            onError: (Object error) {
              failure = error;
            },
            onDone: done.complete,
          );
      addTearDown(subscription.cancel);
      final socket = await connection.timeout(const Duration(seconds: 5));
      addTearDown(socket.destroy);
      final terminated = socket.drain<void>();
      await first.future.timeout(const Duration(seconds: 5));
      // Process death closes its independent control socket while output credit
      // is still withheld. No wall-clock wait stands in for cleanup evidence.
      await terminated.timeout(const Duration(seconds: 5));
      expect(await Directory('/proc/$pid').exists(), isFalse);
      subscription.resume();
      await done.future.timeout(const Duration(seconds: 2));
      expect(failure, _failureWithCode('process_output_incomplete'));
      expect(
        (failure! as EnvironmentFailure).details['termination'],
        'timedOut',
      );
      expect(
        (failure! as EnvironmentFailure).details['outputIncomplete'],
        isTrue,
      );
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  for (final shutdown in [false, true]) {
    test(
      '${shutdown ? 'shutdown' : 'cancellation'} interrupts a paused post-exit backlog',
      () async {
        final fixture = await _createProcessFixture();
        final clock = _ManualDrainClock();
        final supervisor = GitForegroundProcessSupervisor(
          maximumEventCharacters: 2,
          drainClock: clock,
        );
        addTearDown(supervisor.close);
        final first = Completer<void>();
        late StreamSubscription<EnvironmentProcessEvent> subscription;
        subscription = supervisor
            .run(
              environmentId: fixture.environment.id,
              environment: fixture.provider.liveObjects.resolve(
                fixture.environment.id,
              ),
              request: EnvironmentForegroundProcessRequest(
                program: '/bin/sh',
                arguments: ['-c', 'printf partial; exit 23'],
                relativeWorkingDirectory: '',
                timeoutSeconds: 5,
              ),
            )
            .listen((event) {
              expect(event.output!.text, 'pa');
              subscription.pause();
              first.complete();
            });
        addTearDown(subscription.cancel);
        await first.future.timeout(const Duration(seconds: 5));
        await clock.started.future.timeout(const Duration(seconds: 5));
        expect(supervisor.pendingOutputCharacters, 7);
        await (shutdown ? supervisor.close() : subscription.cancel()).timeout(
          const Duration(seconds: 2),
        );
        expect(supervisor.pendingOutputCharacters, 0);
      },
      skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
    );
  }

  test(
    'cancellation interrupts a blocked pipe without consumer resume',
    () async {
      final fixture = await _createProcessFixture();
      final first = Completer<void>();
      int? pid;
      late StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            EnvironmentForegroundProcessRequest(
              program: '/bin/sh',
              arguments: ['-c', r'printf "%s\n" "$$"; exec /usr/bin/yes x'],
              relativeWorkingDirectory: '',
              timeoutSeconds: 20,
            ),
          )
          .listen((event) {
            if (!first.isCompleted) {
              pid = int.parse(event.output!.text.split('\n').first);
              subscription.pause();
              first.complete();
            }
          });
      await first.future;
      await subscription.cancel().timeout(const Duration(seconds: 2));
      expect(await Directory('/proc/$pid').exists(), isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'provider close terminates active foreground process trees',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final File sentinel = File('${fixture.container.path}/close-sentinel');
      final Completer<void> started = Completer<void>();
      final Completer<void> streamDone = Completer<void>();
      fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            fixture.request(<String>['sentinel-parent', sentinel.path]),
          )
          .listen((EnvironmentProcessEvent event) {
            if (event.output?.text.contains('started') ?? false) {
              started.complete();
            }
          }, onDone: streamDone.complete);

      await started.future;
      await fixture.provider.close();
      await streamDone.future;
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(await sentinel.exists(), isFalse);
      expect(fixture.provider.liveObjects.length, 0);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'provider close is independent of a paused stream consumer',
    () async {
      final _ProcessFixture fixture = await _createProcessFixture();
      final Completer<void> firstOutput = Completer<void>();
      int? pid;
      late final StreamSubscription<EnvironmentProcessEvent> subscription;
      subscription = fixture.provider
          .runForegroundProcess(
            fixture.environment.id,
            EnvironmentForegroundProcessRequest(
              program: '/bin/sh',
              arguments: ['-c', r'printf "%s\n" "$$"; exec /usr/bin/yes x'],
              relativeWorkingDirectory: '',
              timeoutSeconds: 20,
            ),
          )
          .listen((EnvironmentProcessEvent event) {
            if (!firstOutput.isCompleted && event.output != null) {
              subscription.pause();
              pid = int.parse(event.output!.text.split('\n').first);
              firstOutput.complete();
            }
          });

      await firstOutput.future;
      await fixture.provider.close().timeout(const Duration(seconds: 2));
      expect(await Directory('/proc/$pid').exists(), isFalse);
      await subscription.cancel();
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );
}

List<EnvironmentProcessOutput> _outputs(List<EnvironmentProcessEvent> events) =>
    events
        .where(
          (EnvironmentProcessEvent event) =>
              event.kind == EnvironmentProcessEventKind.output,
        )
        .map((EnvironmentProcessEvent event) => event.output!)
        .toList();

String _outputText(
  List<EnvironmentProcessEvent> events, {
  EnvironmentProcessOutputStream? stream,
}) => _outputs(events)
    .where(
      (EnvironmentProcessOutput output) =>
          stream == null || output.stream == stream,
    )
    .map((EnvironmentProcessOutput output) => output.text)
    .join();

EnvironmentProcessCompleted _completion(List<EnvironmentProcessEvent> events) =>
    events
        .singleWhere(
          (EnvironmentProcessEvent event) =>
              event.kind == EnvironmentProcessEventKind.completed,
        )
        .completed!;

final class _ProcessFixture {
  const _ProcessFixture({
    required this.container,
    required this.provider,
    required this.environment,
    required this.helper,
    this.shellEnvironment,
  });

  final Directory container;
  final GitWorktreeEnvironmentProvider provider;
  final LocalEnvironment environment;
  final File helper;
  final Map<String, String>? shellEnvironment;

  EnvironmentForegroundProcessRequest request(
    List<String> arguments, {
    String relativeWorkingDirectory = '',
    int timeoutSeconds = 5,
  }) => EnvironmentForegroundProcessRequest(
    program: Platform.resolvedExecutable,
    arguments: <String>[helper.path, ...arguments],
    relativeWorkingDirectory: relativeWorkingDirectory,
    timeoutSeconds: timeoutSeconds,
  );
}

Future<_ProcessFixture> _createProcessFixture({
  Map<String, String>? shellEnvironment,
}) async {
  final ({Directory container, Directory source}) repository =
      await _createRepository();
  addTearDown(() => repository.container.delete(recursive: true));
  if (shellEnvironment != null) {
    final home = await Directory(
      '${repository.container.path}/shell-home',
    ).create();
    shellEnvironment = {'HOME': home.path, ...shellEnvironment};
  }
  final GitWorktreeEnvironmentProvider provider =
      GitWorktreeEnvironmentProvider(shellEnvironment: shellEnvironment);
  addTearDown(provider.close);
  final LocalEnvironment environment = _environment(
    repository.source.uri,
    taskId: 'task-process',
    environmentId: 'environment-process',
    title: 'Foreground process',
  );
  await provider.establish(environment);
  final File helper = File('${repository.container.path}/process_helper.dart');
  await helper.writeAsString(r'''
import 'dart:async';
import 'dart:io';

Future<void> main(List<String> arguments) async {
  switch (arguments.first) {
    case 'stdout':
      stdout.write('stdout-one|');
      await stdout.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stdout.write('stdout-two');
      await stdout.flush();
      return;
    case 'interleaved':
      stdout.write('out-one|');
      await stdout.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stderr.write('err-one|');
      await stderr.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stdout.write('out-two|');
      await stdout.flush();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      stderr.write('err-two');
      await stderr.flush();
      return;
    case 'literal':
      stdout.writeln(arguments[1]);
      await stdout.flush();
      return;
    case 'exit':
      exit(int.parse(arguments[1]));
    case 'cwd':
      stdout.writeln(Directory.current.resolveSymbolicLinksSync());
      await stdout.flush();
      return;
    case 'spawn-marker':
      await File(arguments[1]).writeAsString('spawned');
      return;
    case 'sentinel-parent':
      await Process.start(Platform.resolvedExecutable, <String>[
        Platform.script.toFilePath(),
        'sentinel-child',
        arguments[1],
      ]);
      stdout.write('started');
      await stdout.flush();
      await Future<void>.delayed(const Duration(seconds: 20));
      return;
    case 'sentinel-child':
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      await File(arguments[1]).writeAsString('survived');
      return;
    case 'bounded-output':
      stdout.write('H' * 600000);
      stdout.write('M' * 600000);
      stdout.write('T' * 600000);
      stderr.write('E' * 600000);
      stderr.write('D' * 600000);
      stderr.write('R' * 600000);
      await Future.wait<void>(<Future<void>>[stdout.flush(), stderr.flush()]);
      return;
    case 'malformed-output':
      stdout.add(<int>[0xff, 0x61]);
      await stdout.flush();
      return;
    case 'unicode-probe':
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, int.parse(arguments[1]));
      final commands = StreamIterator(socket);
      stdout.add([0x41, 0xf0, 0x9f]);
      await stdout.flush();
      await commands.moveNext();
      stdout.add([0x98, 0x80, 0x1b, 0x5b, 0x33, 0x31, 0x6d, 0x0d, 0, 0xff]);
      stdout.write('${'U' * 16383}\u{1f600}${'L' * 1200000}');
      await stdout.flush();
      await commands.moveNext();
      stdout.add([0xe2]);
      await stdout.flush();
      await commands.cancel();
      socket.destroy();
      exitCode = 23;
      return;
    case 'flood-probe':
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, int.parse(arguments[1]));
      final commands = StreamIterator(socket);
      stdout.write('ready');
      await stdout.flush();
      await commands.moveNext();
      Future<void> flood(IOSink sink, String character) async {
        for (var i = 0; i < 192; i++) {
          sink.write(character * 65536);
          await sink.flush();
        }
      }
      await Future.wait([flood(stdout, 'O'), flood(stderr, 'E')]);
      socket.add([1]);
      await socket.flush();
      await commands.cancel();
      socket.destroy();
      return;
    case 'escaped-pipe-parent':
      final ready = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final connected = ready.first;
      await Process.start('/usr/bin/setsid', [
        '--', Platform.resolvedExecutable, Platform.script.toFilePath(),
        'escaped-pipe-writer', arguments[1], '${ready.port}',
      ], mode: ProcessStartMode.inheritStdio);
      (await connected).destroy();
      await ready.close();
      exit(23);
    case 'escaped-pipe-writer':
      (await Socket.connect(InternetAddress.loopbackIPv4, int.parse(arguments[2]))).destroy();
      final socket = await Socket.connect(InternetAddress.loopbackIPv4, int.parse(arguments[1]));
      socket.writeln(pid);
      await socket.flush();
      await for (final _ in socket) {
        stdout.write('tick');
        await stdout.flush();
      }
      return;
    case 'nul-output':
      stdout.add(<int>[0x00, 0x61]);
      await stdout.flush();
      return;
    default:
      throw ArgumentError.value(arguments.first);
  }
}
''');
  return _ProcessFixture(
    container: repository.container,
    provider: provider,
    environment: environment,
    helper: helper,
    shellEnvironment: shellEnvironment,
  );
}

TypeMatcher<EnvironmentFailure> _failureWithCode(String code) =>
    isA<EnvironmentFailure>().having(
      (EnvironmentFailure failure) => failure.code,
      'code',
      code,
    );

final class _ManualDrainClock extends GitForegroundProcessDrainClock {
  Duration _elapsed = Duration.zero;
  final started = Completer<void>();
  final _timers = <_ManualDrainTimer>[];
  Completer<void>? _reading;

  @override
  Duration get elapsed {
    if (!started.isCompleted) started.complete();
    return _elapsed;
  }

  Future<void> get whenReading => _timers.any((timer) => timer.isActive)
      ? Future<void>.value()
      : (_reading ??= Completer<void>()).future;

  @override
  Timer schedule(Duration delay, void Function() callback) {
    if (!started.isCompleted) started.complete();
    final timer = _ManualDrainTimer(_elapsed + delay, callback);
    _timers.add(timer);
    _reading?.complete();
    _reading = null;
    return timer;
  }

  void elapse(Duration duration) {
    final end = _elapsed + duration;
    while (true) {
      _timers.removeWhere((timer) => !timer.isActive);
      _timers.sort((a, b) => a.due.compareTo(b.due));
      if (_timers.isEmpty || _timers.first.due > end) break;
      final timer = _timers.removeAt(0);
      _elapsed = timer.due;
      timer.fire();
    }
    _elapsed = end;
  }
}

final class _ManualDrainTimer implements Timer {
  _ManualDrainTimer(this.due, this.callback);

  final Duration due;
  final void Function() callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick = 1;
    callback();
  }
}

final bool _runningAsRoot =
    Platform.isLinux &&
    Process.runSync('id', const <String>['-u']).stdout.toString().trim() == '0';

void _expectProviderState(
  LocalEnvironment environment,
  Map<String, Object?> state, {
  String sourceRelativePath = '',
}) {
  expect(
    state.keys,
    unorderedEquals(<String>[
      'schemaVersion',
      'environmentId',
      'sourceRelativePath',
      'worktreeRelativePath',
      'branch',
    ]),
  );
  expect(state['schemaVersion'], allOf(isA<int>(), 2));
  expect(state['environmentId'], environment.id.value);
  expect(state['sourceRelativePath'], sourceRelativePath);
  expect(
    state['worktreeRelativePath'],
    matches(r'^\.adele/worktrees/[a-z0-9-]+$'),
  );
  expect(state['branch'], isA<String>());
}

void _expectInitialState(
  LocalEnvironment environment,
  EnvironmentProviderResult result,
  String baseline,
) {
  final initial = result.initialState!;
  expect(initial.schema, gitTaskAnchorSchema);
  expect(initial.inserts, hasLength(1));
  final insert = initial.inserts.single;
  expect(
    insert.sql,
    'INSERT INTO adele_git_task_anchors (environment_id,baseline_commit,expected_branch_ref) VALUES (:environment,:baseline,:branch)',
  );
  expect(insert.parameters, {
    ':environment': environment.id.value,
    ':baseline': baseline,
    ':branch': 'refs/heads/${result.providerState['branch']}',
  });
  expect(insert.expectedRows, 1);
}

Directory _worktreeRoot(Directory projectSource, Map<String, Object?> state) =>
    Directory(
      <String>[
        projectSource.path,
        ...(state['worktreeRelativePath']! as String).split('/'),
      ].join(Platform.pathSeparator),
    );

LocalEnvironment _retainedEnvironment(
  LocalEnvironment original,
  Map<String, Object?>? state, {
  Uri? sourceLocation,
}) => LocalEnvironment(
  project: Project(
    id: original.task.project.id,
    sourceLocation: sourceLocation ?? original.task.project.sourceLocation,
  ),
  task: original.task.value,
  value: Environment(
    id: original.id,
    taskId: original.task.id,
    role: original.role,
    providerId: original.providerId,
    providerState: state,
  ),
);

Future<void> _copyDirectory(Directory source, Directory target) async {
  await target.create();
  await for (final FileSystemEntity entity in source.list(followLinks: false)) {
    final String destination =
        '${target.path}${Platform.pathSeparator}${_entityName(entity.path)}';
    if (entity is Directory) {
      await _copyDirectory(entity, Directory(destination));
    } else if (entity is File) {
      await entity.copy(destination);
    } else if (entity is Link) {
      await Link(destination).create(await entity.target());
    }
  }
}

LocalEnvironment _environment(
  Uri sourceLocation, {
  required String taskId,
  required String environmentId,
  required String title,
}) {
  final Project project = Project(
    id: ProjectId('project-$taskId'),
    sourceLocation: sourceLocation,
  );
  final Task task = Task(
    id: TaskId(taskId),
    projectId: project.id,
    title: title,
  );
  return LocalEnvironment(
    project: project,
    task: task,
    value: Environment(
      id: EnvironmentId(environmentId),
      taskId: task.id,
      role: EnvironmentRole.primary,
      providerId: ProviderId(gitWorktreeEnvironmentProviderId),
      providerState: null,
    ),
  );
}

Future<({Directory container, Directory source})> _createRepository({
  String sourceDirectoryName = 'source',
}) async {
  final Directory container = await Directory.systemTemp.createTemp(
    'adele-git-environment-',
  );
  final Directory source = Directory(
    '${container.path}${Platform.pathSeparator}$sourceDirectoryName',
  );
  await source.create();
  await _gitOutput(source, <String>['init']);
  await _gitOutput(source, <String>['config', 'user.name', 'ADELE Test']);
  await _gitOutput(source, <String>[
    'config',
    'user.email',
    'adele@example.invalid',
  ]);
  await Directory('${source.path}/lib').create();
  await File('${source.path}/README.md').writeAsString('fixture source\n');
  await File('${source.path}/lib/main.dart').writeAsString('void main() {}\n');
  await _gitOutput(source, <String>['add', '.']);
  await _gitOutput(source, <String>['commit', '-m', 'Initial fixture']);
  return (container: container, source: source);
}

Future<String> _gitOutput(Directory directory, List<String> arguments) async {
  final ProcessResult result = await Process.run('git', <String>[
    '-C',
    directory.path,
    ...arguments,
  ]);
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout.toString().trim();
}

Future<String> _gitInventory(Directory repository) =>
    _gitOutput(repository, <String>['worktree', 'list', '--porcelain', '-z']);

Future<List<String>> _branchNames(Directory repository) async =>
    (await _gitOutput(repository, <String>[
      'for-each-ref',
      '--format=%(refname:short)',
      'refs/heads',
    ])).split('\n').where((String branch) => branch.isNotEmpty).toList();

String _entityName(String path) => path.split(Platform.pathSeparator).last;

// `Uri.parse('file:relative/repository')` canonicalizes to a root URI before
// the provider receives it. This fixture exercises a genuinely relative
// decoded file path without adding a production test seam.
final class _RelativeFileUri implements Uri {
  const _RelativeFileUri();

  @override
  bool get hasScheme => true;

  @override
  String get path => 'relative/repository';

  @override
  String get scheme => 'file';

  @override
  String toFilePath({bool? windows}) => 'relative/repository';

  @override
  String toString() => 'file:relative/repository';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
