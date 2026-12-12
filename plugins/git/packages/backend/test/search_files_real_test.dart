import 'dart:ffi';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:test/test.dart';

Future<void> main() async {
  final installation =
      Platform.environment['ADELE_TEST_RIPGREP_DIR'] ??
      await _ripgrepDirectory();
  if (installation == null) {
    const reason =
        'Requires Linux x64 and ripgrep 14.1.0+ in /usr/bin or /usr/local/bin.';
    test(
      'real ripgrep file discovery',
      () => fail(reason),
      skip: Platform.environment['ADELE_REQUIRE_RIPGREP'] == '1'
          ? false
          : reason,
    );
    return;
  }

  final id = EnvironmentId('search-files');
  late File helper;
  late Directory repository;
  late Directory checkout;
  late Directory gitDirectory;
  late String marker;
  late Directory root;
  late GitWorktreeEnvironmentProvider provider;
  late EnvironmentSearchProfile profile;

  setUpAll(() async {
    final temp = await Directory.systemTemp.createTemp('adele-rg-');
    addTearDown(() => temp.delete(recursive: true));
    final base = await temp.resolveSymbolicLinks();
    helper = File('$base/helper');
    await _run('/usr/bin/cc', [
      '-B/usr/bin/', // Locate the linker without inheriting PATH.
      'native/git_pty_helper.c',
      '-o',
      helper.path,
      '-lutil',
    ]);
    repository = await Directory('$base/repository').create();
    checkout = Directory('${repository.path}/.adele/worktrees/task');
    Future<String> git(List<String> args) =>
        _run('/usr/bin/git', ['-C', repository.path, ...args]);
    await git(['init']);
    await git([
      '-c',
      'user.name=ADELE Test',
      '-c',
      'user.email=adele@example.invalid',
      'commit',
      '--allow-empty',
      '-m',
      'Fixture',
    ]);
    await git(['worktree', 'add', '--detach', checkout.path, 'HEAD']);
    marker = await readGitWorktreeMarker(checkout);
    gitDirectory = Directory(
      await git(['-C', checkout.path, 'rev-parse', '--absolute-git-dir']),
    );
    // Neither the shared repository nor the linked checkout owns ignore rules
    // for the narrower Environment root.
    for (final (path, pattern) in [
      ('${repository.path}/.git', 'common.dart'),
      (gitDirectory.path, 'private.dart'),
    ]) {
      File('$path/info/exclude')
        ..createSync(recursive: true)
        ..writeAsStringSync('$pattern\n');
    }
  });

  setUp(() async {
    final parent = await checkout.createTemp('project ');
    addTearDown(() => parent.delete(recursive: true));
    root = await Directory('${parent.path}/scope').create();
    provider = GitWorktreeEnvironmentProvider(
      ptyHelperPath: helper.path,
      searchInstallationDirectories: [installation],
    );
    addTearDown(provider.close);
    provider.liveObjects.bind(
      id,
      WorktreeEnvironment(
        root,
        projectRepositoryRoot: repository,
        gitCheckout: (
          root: checkout,
          gitDirectory: gitDirectory,
          marker: marker,
        ),
      ),
    );
    profile = await provider.describeSearch(id);
  });

  Future<EnvironmentFileDiscoveryResult> discover(
    String pattern, {
    bool includeIgnored = false,
  }) => provider
      .discoverFiles(
        id,
        EnvironmentFileDiscoveryRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          includeIgnored: includeIgnored,
        ),
      )
      .single;

  Future<void> check(
    String pattern,
    List<String> paths, {
    bool includeIgnored = false,
    bool truncated = false,
  }) async {
    final result = await discover(pattern, includeIgnored: includeIgnored);
    expect(result.paths, [...paths]..sort(), reason: pattern);
    expect(result.truncated, truncated, reason: pattern);
    expect(result.complete, !truncated, reason: pattern);
  }

  void put(String path, [String contents = '']) {
    final file = File('${root.path}/$path')..createSync(recursive: true);
    if (contents.isNotEmpty) file.writeAsStringSync(contents);
  }

  test(
    'case-sensitive POSIX globs preserve hidden and unusual names',
    () async {
      await check('**', []);
      const direct = ['root.dart', '.hidden.dart'];
      const nested = [
        '.hidden/a.dart',
        'src/file*.dart',
        'src/fileA.dart',
        'src/space dir/line\nbreak.dart',
        'src/deep/nested/\u00e9.dart',
      ];
      for (final path in [...direct, ...nested, 'src/fileA.DART']) {
        put(path);
      }
      await check('*.dart', direct);
      // Unlike an rg -g filter, the pinned glob requires a slash after **.
      await check('**/*.dart', nested);
      await check('{*.dart,**/*.dart}', [...direct, ...nested]);
      await check('src/*.dart', ['src/file*.dart', 'src/fileA.dart']);
      await check(r'src/file\*.dart', ['src/file*.dart']);
      await check('SRC/**', []);
    },
  );

  test('nested worktree root honors only local ignore rules', () async {
    put('.gitignore', '*.g.dart\n!keep.g.dart\nout/\n');
    put('.ignore', '*other.dart\n!override.g.dart\n');
    put('.rgignore', 'rg.dart\n!override.other.dart\n');
    put('src/.gitignore', '/local.dart\n');
    File('${root.parent.path}/.gitignore').writeAsStringSync('parent.dart\n');

    const visible = [
      'src/keep.g.dart',
      'src/deep/local.dart',
      'override.g.dart',
      'override.other.dart',
      'parent.dart',
      'common.dart',
      'private.dart',
    ];
    const ignored = [
      'src/drop.g.dart',
      'out/a.dart',
      'other.dart',
      'rg.dart',
      'src/local.dart',
    ];
    for (final path in [...visible, ...ignored]) {
      put(path);
    }
    const pattern = '{*.dart,**/*.dart}';
    await check(pattern, visible);
    await check('src/local.dart', []);
    await check('.*', ['.gitignore', '.ignore', '.rgignore']);
    await check(pattern, [...visible, ...ignored], includeIgnored: true);
  });

  test(
    'does not open parent ignore files even to discard their rules',
    () async {
      // Even --no-ignore-parent can let a malformed ancestor rule fail rg.
      File('${root.parent.path}/.gitignore').writeAsStringSync('{unclosed\n');
      put('visible');
      await check('**', ['visible']);
    },
  );

  test('both modes exclude Git metadata, links and nonregular files', () async {
    const visible = [
      '.github/workflow',
      '.dart_tool/config',
      'build/output',
      'node_modules/dep/index',
      'src/live',
      ' leading and trailing ',
    ];
    for (final path in visible) {
      put(path);
    }
    put('src/.git/info/exclude', 'live\n');
    put('nested/.GiT/HEAD');
    put('module/.git', marker);
    put('.GIT');
    File('${root.parent.path}/outside').createSync();
    Link('${root.path}/outside-file').createSync('../outside');
    Link('${root.path}/outside-dir').createSync('..');
    Link('${root.path}/inside-file').createSync('src/live');
    Link('${root.path}/inside-dir').createSync('src');
    Link('${root.path}/dangling').createSync('missing');
    await _run('/usr/bin/mkfifo', ['${root.path}/pipe']);
    await check('**', visible);
    await check('**', visible, includeIgnored: true);
  });

  final unsafeIgnore = throwsA(
    isA<EnvironmentFailure>().having(
      (error) => error.code,
      'code',
      'search_unsafe_ignore',
    ),
  );

  test('local parse diagnostics cannot produce exhaustive success', () async {
    put('.ignore', '{unclosed\n');
    put('visible');
    await expectLater(
      discover('**'),
      throwsA(
        isA<EnvironmentFailure>().having(
          (e) => e.code,
          'code',
          'search_traversal_failed',
        ),
      ),
    );
  });

  test(
    'the sorted walker can inspect ignores even at pruned metadata',
    () async {
      put('visible');
      put('sub/.git/HEAD');
      await _run('/usr/bin/mkfifo', ['${root.path}/sub/.git/.ignore']);
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['visible'], includeIgnored: true);
    },
  );

  test('rejects a parent ignore FIFO before rg can open it', () async {
    await _run('/usr/bin/mkfifo', ['${root.parent.path}/.rgignore']);
    put('visible');
    await expectLater(discover('**'), unsafeIgnore);
    await check('**', ['visible'], includeIgnored: true);
  });

  for (final path in ['.gitignore', 'sub/.ignore', '.hidden/.rgignore']) {
    test('rejects symlink $path unless ignores are disabled', () async {
      final outside = File('${root.parent.path}/rules')
        ..writeAsStringSync('*.dart\n');
      Link('${root.path}/$path').createSync(outside.path, recursive: true);
      put('visible.dart');
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['visible.dart'], includeIgnored: true);
    });
  }

  for (final kind in ['FIFO', 'directory']) {
    test('rejects an ignore $kind unless ignores are disabled', () async {
      put('sub/visible');
      final path = '${root.path}/sub/.gitignore';
      if (kind == 'FIFO') {
        await _run('/usr/bin/mkfifo', [path]);
      } else {
        Directory(path).createSync();
      }
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['sub/visible'], includeIgnored: true);
    });
  }

  test(
    'only match 101 truncates the sorted first 100 traversal hits',
    () async {
      final paths = [
        'a/b/c',
        'a/b.txt',
        for (var i = 0; i < 98; i++) 'a/${i.toString().padLeft(2, '0')}',
      ];
      for (final path in paths.reversed) {
        put(path);
      }
      await check('**', paths);
      // rg walks a/ before a.txt. Only the retained paths get lexically sorted.
      put('a.txt');
      await check('**', paths, truncated: true);
    },
  );

  test('finds a late match beyond 10000 entries and 2 MiB of paths', () async {
    // One shared prefix keeps the on-disk fixture small despite the raw output.
    final dir = Directory('${root.path}/${'a' * 220}')..createSync();
    for (var i = 0; i < 10001; i++) {
      File('${dir.path}/$i').createSync();
    }
    put('z/last.dart');
    await check('**/*.dart', ['z/last.dart']);
  });
}

Future<String> _run(String executable, List<String> args) async {
  final result = await Process.run(
    executable,
    args,
    includeParentEnvironment: false,
  );
  expect(result.exitCode, 0, reason: '$executable $args: ${result.stderr}');
  return result.stdout.toString().trim();
}

// Check the system prerequisite independently so a provider failure cannot skip CI.
Future<String?> _ripgrepDirectory() async {
  if (!Platform.isLinux || Abi.current() != Abi.linuxX64) return null;
  for (final directory in ['/usr/bin', '/usr/local/bin']) {
    final rg = File('$directory/rg');
    if (!await rg.exists() || await rg.resolveSymbolicLinks() != rg.path) {
      continue;
    }
    final result = await Process.run(
      rg.path,
      ['--no-config', '--version'],
      workingDirectory: '/',
      includeParentEnvironment: false,
    );
    final version = RegExp(
      r'^ripgrep (\d+)\.(\d+)\.\d+\b',
    ).firstMatch(result.stdout.toString());
    if (result.exitCode != 0 || version == null) continue;
    final major = int.parse(version[1]!);
    if (major > 14 || major == 14 && int.parse(version[2]!) >= 1) {
      return directory;
    }
  }
  return null;
}
