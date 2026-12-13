import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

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

  Future<EnvironmentContentSearchResult> search(
    String pattern, {
    bool includeIgnored = false,
    String scope = '',
  }) => provider
      .searchContent(
        id,
        EnvironmentContentSearchRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          relativePath: scope,
          includeIgnored: includeIgnored,
        ),
      )
      .single;

  Future<void> checkContent(
    String pattern,
    List<(String, int, String)> matches, {
    bool includeIgnored = false,
    bool truncated = false,
    String scope = '',
  }) async {
    final result = await search(
      pattern,
      includeIgnored: includeIgnored,
      scope: scope,
    );
    expect(
      result.matches.map((m) => (m.path, m.lineNumber, m.snippet)),
      matches,
      reason: pattern,
    );
    expect(result.truncated, truncated, reason: pattern);
    expect(result.complete, !truncated, reason: pattern);
  }

  Future<void> checkNeedles(
    List<String> paths, {
    bool includeIgnored = false,
    String scope = '',
  }) => checkContent(
    'needle',
    [for (final path in paths.toList()..sort()) (path, 1, 'needle')],
    includeIgnored: includeIgnored,
    scope: scope,
  );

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
      put(path, 'needle');
    }
    const pattern = '{*.dart,**/*.dart}';
    await check(pattern, visible);
    await check('src/local.dart', []);
    await check('.*', ['.gitignore', '.ignore', '.rgignore']);
    await check(pattern, [...visible, ...ignored], includeIgnored: true);
    await checkNeedles(visible);
    await checkNeedles([...visible, ...ignored], includeIgnored: true);
  });

  test(
    'does not open parent ignore files even to discard their rules',
    () async {
      // Even --no-ignore-parent can let a malformed ancestor rule fail rg.
      File('${root.parent.path}/.gitignore').writeAsStringSync('{unclosed\n');
      put('visible', 'needle');
      await check('**', ['visible']);
      await checkNeedles(['visible']);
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
      put(path, 'needle');
    }
    put('src/.git/info/exclude', 'live\nneedle\n');
    put('nested/.GiT/HEAD', 'needle');
    put('module/.git', marker);
    put('.GIT', 'needle');
    File('${root.parent.path}/outside').writeAsStringSync('needle');
    Link('${root.path}/outside-file').createSync('../outside');
    Link('${root.path}/outside-dir').createSync('..');
    Link('${root.path}/inside-file').createSync('src/live');
    Link('${root.path}/inside-dir').createSync('src');
    Link('${root.path}/dangling').createSync('missing');
    await _run('/usr/bin/mkfifo', ['${root.path}/pipe']);
    for (final includeIgnored in [false, true]) {
      await check('**', visible, includeIgnored: includeIgnored);
      await checkNeedles(visible, includeIgnored: includeIgnored);
    }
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
    put('visible', 'needle');
    await expectLater(search('needle'), throwsA(isA<EnvironmentFailure>()));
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
      put('visible', 'needle');
      put('sub/.git/HEAD');
      await _run('/usr/bin/mkfifo', ['${root.path}/sub/.git/.ignore']);
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['visible'], includeIgnored: true);
      await expectLater(search('needle'), unsafeIgnore);
      await checkNeedles(['visible'], includeIgnored: true);
    },
  );

  test('rejects a parent ignore FIFO before rg can open it', () async {
    await _run('/usr/bin/mkfifo', ['${root.parent.path}/.rgignore']);
    put('visible', 'needle');
    await expectLater(discover('**'), unsafeIgnore);
    await check('**', ['visible'], includeIgnored: true);
    await expectLater(search('needle'), unsafeIgnore);
    await checkNeedles(['visible'], includeIgnored: true);
  });

  for (final path in ['.gitignore', 'sub/.ignore', '.hidden/.rgignore']) {
    test('rejects symlink $path unless ignores are disabled', () async {
      final outside = File('${root.parent.path}/rules')
        ..writeAsStringSync('*.dart\n');
      Link('${root.path}/$path').createSync(outside.path, recursive: true);
      put('visible.dart', 'needle');
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['visible.dart'], includeIgnored: true);
      await expectLater(search('needle'), unsafeIgnore);
      await expectLater(search('needle', scope: 'visible.dart'), unsafeIgnore);
      await checkNeedles(['visible.dart'], includeIgnored: true);
    });
  }

  for (final kind in ['FIFO', 'directory']) {
    test('rejects an ignore $kind unless ignores are disabled', () async {
      put('sub/visible', 'needle');
      final path = '${root.path}/sub/.gitignore';
      if (kind == 'FIFO') {
        await _run('/usr/bin/mkfifo', [path]);
      } else {
        Directory(path).createSync();
      }
      await expectLater(discover('**'), unsafeIgnore);
      await check('**', ['sub/visible'], includeIgnored: true);
      await expectLater(search('needle'), unsafeIgnore);
      await checkNeedles(['sub/visible'], includeIgnored: true);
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
    put('z/last.dart', 'needle');
    await check('**/*.dart', ['z/last.dart']);
    await checkNeedles(['z/last.dart']);
  });

  test(
    'scopes restrict the same native ignore walk, never re-include',
    () async {
      put('.gitignore', '*.gen\nblocked/\n');
      put('.ignore', '*.log\n!override.gen\n');
      put('.rgignore', 'hidden.txt\n!kept.log\n');
      put('src/.gitignore', '!keep.gen\n');
      put('src/ui/.ignore', '/local\n!hidden.txt\n');
      const visible = [
        'src/ui/keep.gen',
        'src/ui/override.gen',
        'src/ui/kept.log',
        'src/ui/deep/local',
        'src/.hidden/.file',
        'src/other',
        'src-other/peer',
        'root',
      ];
      const ignored = [
        'src/ui/drop.gen',
        'src/ui/drop.log',
        'src/ui/hidden.txt',
        'src/ui/local',
        'src/blocked/child',
      ];
      for (final path in [...visible, ...ignored]) {
        put(path, 'needle');
      }
      put('src/ui/.GiT/HEAD', 'needle');
      for (final all in [false, true]) {
        final whole = await search('needle', includeIgnored: all);
        expect(whole.complete, isTrue);
        expect(
          whole.matches.map((m) => m.path),
          unorderedEquals([...visible, if (all) ...ignored]),
        );
        for (final scope in [
          'root',
          'src',
          'src/ui',
          'src/ui/keep.gen',
          'src/ui/drop.gen',
          'src/blocked',
          'src/blocked/child',
          'src/.hidden',
          'src/.hidden/.file',
        ]) {
          await checkNeedles(
            [
              for (final m in whole.matches)
                if (m.path == scope || m.path.startsWith('$scope/')) m.path,
            ],
            scope: scope,
            includeIgnored: all,
          );
        }
      }
    },
  );

  test(
    'literal components, anchored siblings and whitespace survive glob parsing',
    () async {
      const dir = '--glob=!a [*]{b,c}\\\né';
      const names = [
        'src',
        'SRC',
        'src\n',
        'src\t',
        'src ',
        'src\u2003',
        'src-other',
        'é',
        'ê',
        'e\u0301',
        '!',
        '#',
        '--version',
        '--glob=*',
        'a*b',
        'a?b',
        'a[b]',
        'ab',
        'a{b,c}',
        r'a\b',
        'a,b',
        'a}b',
        'a{b',
        '\ufeffx',
        'line\nbreak',
      ];
      for (final name in names) {
        put(name, 'needle');
        put('$dir/$name', 'needle');
      }
      await checkNeedles([
        for (final name in names) '$dir/$name',
      ], scope: './$dir//.');
      for (final name in names) {
        await checkNeedles(['$dir/$name'], scope: '$dir/$name');
      }
      await checkNeedles(['--version'], scope: '--version');
    },
  );

  Matcher failure(String code) =>
      throwsA(isA<EnvironmentFailure>().having((e) => e.code, 'code', code));

  test(
    'rejects missing, nonregular, Git and linked scopes in both modes',
    () async {
      put('src/file', 'needle');
      put('src/.GiT/HEAD', 'needle');
      put('module/.git', marker);
      File('${root.parent.path}/external').writeAsStringSync('needle');
      Link('${root.path}/outside').createSync('../external');
      Link('${root.path}/alias').createSync('src');
      Link('${root.path}/inside').createSync('src/file');
      await _run('/usr/bin/mkfifo', ['${root.path}/pipe']);
      for (final all in [false, true]) {
        for (final (path, code) in [
          ('missing', 'not_found'),
          ('pipe', 'search_invalid_scope'),
          ('module/.git', 'search_git_metadata'),
          ('src/.GiT/HEAD', 'search_git_metadata'),
          for (final link in ['alias', 'inside', 'outside', 'alias/file'])
            (link, 'path_alias_unsupported'),
        ]) {
          await expectLater(
            search('needle', scope: path, includeIgnored: all),
            failure(code),
            reason: path,
          );
        }
      }
    },
  );

  test('ignored and empty scopes still compile the regex', () async {
    put('.ignore', 'blocked/\n');
    put('blocked/file', 'needle');
    Directory('${root.path}/empty').createSync();
    for (final scope in ['blocked', 'blocked/file', 'empty']) {
      await checkNeedles([], scope: scope);
      await expectLater(
        search('[', scope: scope),
        failure('search_invalid_pattern'),
      );
    }
  });

  test(
    'prunes earlier oversized, unreadable and dense sibling sources before matching',
    () async {
      put('a/large', '${'x' * (2 * 1024 * 1024)}needle');
      await expectLater(search('needle'), failure('search_record_overflow'));
      put('b', 'needle\n' * 200);
      put('z/a', 'needle\n' * 200);
      put('z/target', 'needle\n' * 100);
      put('b-denied', 'needle');
      await _run('/usr/bin/chmod', ['000', '${root.path}/b-denied']);
      if (!await _readable(File('${root.path}/b-denied'))) {
        await expectLater(
          search('needle', scope: 'b-denied'),
          failure('search_invalid_scope'),
        );
      }
      final first = [for (var i = 1; i <= 100; i++) ('z/target', i, 'needle')];
      await checkContent('needle', first, scope: 'z/target');
      put('z/target', 'needle\n' * 101);
      await checkContent(
        'needle',
        first,
        scope: 'z/target',
        truncated: true,
        includeIgnored: true,
      );
      await checkContent(
        'needle',
        [for (var i = 1; i <= 100; i++) ('z/a', i, 'needle')],
        scope: 'z',
        truncated: true,
      );
    },
  );

  test(
    'unrepresentable and over-budget exclusions cannot broaden the walk',
    () async {
      put('wanted', 'needle');
      final raw = File.fromRawPath(
        Uint8List.fromList([...utf8.encode('${root.path}/bad'), 0xff]),
      );
      raw.createSync();
      await expectLater(
        search('needle', scope: 'wanted'),
        failure('search_traversal_failed'),
      );
      raw.deleteSync();
      for (var i = 0; i < 2049; i++) {
        put('$i');
      }
      await expectLater(
        search('needle', scope: 'wanted'),
        failure('search_scope_overflow'),
      );
    },
  );

  test(
    'bounds escaped argument bytes independently of sibling count',
    () async {
      put('wanted', 'needle');
      for (var i = 0; i < 160; i++) {
        put('${'*' * 220}$i');
      }
      await expectLater(
        search('needle', scope: 'wanted', includeIgnored: true),
        failure('search_scope_overflow'),
      );
    },
  );

  test(
    'root search reaches source past tracked and ignored binaries',
    () async {
      put('.gitignore', 'node_modules/\n');
      final binary = [0xff, 0, ...'Widget'.codeUnits];
      for (final name in ['assets', 'node_modules']) {
        final dir = Directory('${root.path}/$name')..createSync();
        for (var i = 0; i < 40; i++) {
          File('${dir.path}/$i.png').writeAsBytesSync(binary);
        }
      }
      await _run('/usr/bin/git', ['-C', root.path, 'add', '--', 'assets']);
      put('node_modules/index.js', 'export Widget');
      put('src/app.dart', 'import "ui.dart";\nclass App extends Widget {}');
      const app = ('src/app.dart', 2, 'class App extends Widget {}');
      await checkContent('Widget', [app]);
      await checkContent('Widget', [], scope: 'assets/0.png');
      await checkContent(
        'Widget',
        [],
        scope: 'node_modules/0.png',
        includeIgnored: true,
      );
      await checkContent('Widget', [
        ('node_modules/index.js', 1, 'export Widget'),
        app,
      ], includeIgnored: true);
    },
  );

  test(
    'ripgrep regex returns each matching line once, preserving text',
    () async {
      const path = '.hidden/space :\n\u00e9.txt';
      put(path, 'FOO1\n  foo2 foo3  \r\nbar\n--version');
      await checkContent(r'foo\d+|bar', [
        (path, 2, '  foo2 foo3  '),
        (path, 3, 'bar'),
      ]);
      await checkContent(r'(?i)^foo1$', [(path, 1, 'FOO1')]);
      await checkContent('--version', [(path, 4, '--version')]);
      await checkContent('absent', []);
      for (final invalid in ['[', '(?=foo)', r'foo\nbar', 'a{100000000}']) {
        await expectLater(
          search(invalid),
          throwsA(
            isA<EnvironmentFailure>().having(
              (e) => e.code,
              'code',
              'search_invalid_pattern',
            ),
          ),
        );
      }
    },
  );

  test(
    'only line 101 truncates; retained hits sort by path then line',
    () async {
      put('a/b.txt', 'hit');
      put('a/b/c', 'hit hit\n' * 99);
      final first = [
        ('a/b.txt', 1, 'hit'),
        for (var i = 1; i <= 99; i++) ('a/b/c', i, 'hit hit'),
      ];
      await checkContent('hit', first);
      // Lexically earlier, but visited after a/ by ripgrep.
      put('a.txt', 'hit');
      await checkContent('hit', first, truncated: true);
      put('dense', 'match\n' * 101);
      await checkContent(
        'match',
        [for (var i = 1; i <= 100; i++) ('dense', i, 'match')],
        includeIgnored: true,
        truncated: true,
      );
    },
  );

  test(
    'byte records replace invalid text but never repair a filename',
    () async {
      final bytes = [0xff, ...'needle\r\n'.codeUnits];
      File('${root.path}/bytes').writeAsBytesSync(bytes);
      await checkContent('needle', [('bytes', 1, '\ufffdneedle')]);
      File.fromRawPath(
        Uint8List.fromList([...utf8.encode('${root.path}/z-'), 0xff]),
      ).writeAsStringSync('needle');
      await expectLater(
        search('needle'),
        throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            'search_invalid_output',
          ),
        ),
      );
    },
  );

  test('search reaches text beyond 16 MiB in a single file', () async {
    final line = '${'x' * 1023}\n';
    put('large', '${line * 16385}needle');
    await checkContent('needle', [('large', 16386, 'needle')]);
  });

  test('bounds each native event rather than total output', () async {
    final line = '${'x' * 40000}needle';
    put('lines', '$line\n' * 80);
    final streamed = await search('needle');
    expect(streamed.matches, hasLength(80));
    expect(streamed.matches.last.snippet, endsWith('needle'));
    put('huge', '${'x' * (2 * 1024 * 1024)}needle');
    await expectLater(
      search('needle'),
      throwsA(
        isA<EnvironmentFailure>().having(
          (e) => e.code,
          'code',
          'search_record_overflow',
        ),
      ),
    );
  });

  test(
    'long Unicode snippets surround the first match without splitting pairs',
    () async {
      final padding = '\u{1d11e}' * 600;
      put('long', '${padding}needle first ${padding}needle last');
      final snippet = (await search('needle')).matches.single.snippet;
      expect(snippet, contains('needle first'));
      expect(snippet.length, lessThanOrEqualTo(500));
      expect(snippet, isNot(contains('\ufffd')));
      expect(utf8.decode(utf8.encode(snippet)), snippet);
    },
  );
}

Future<bool> _readable(File file) async {
  try {
    await (await file.open()).close();
    return true;
  } on FileSystemException {
    return false;
  }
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
