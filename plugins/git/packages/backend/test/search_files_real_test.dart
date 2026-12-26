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
  late Directory repository;
  late Directory checkout;
  late Directory gitDirectory;
  late String marker;
  late Directory root;
  late Directory home;
  late GitWorktreeEnvironmentProvider provider;
  late EnvironmentSearchProfile profile;

  setUpAll(() async {
    final temp = await Directory.systemTemp.createTemp('adele-rg-');
    addTearDown(() => temp.delete(recursive: true));
    final base = await temp.resolveSymbolicLinks();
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
    home = await Directory('${parent.path}/home').create();
    provider = GitWorktreeEnvironmentProvider(
      searchInstallationDirectories: [installation],
    );
    addTearDown(provider.close);
    provider.liveObjects.bind(
      id,
      WorktreeEnvironment(
        root,
        fileEnvironment: {'HOME': home.path},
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
    int limit = environmentFileDiscoveryLimit,
    bool includeIgnored = false,
  }) => provider
      .discoverFiles(
        id,
        EnvironmentFileDiscoveryRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          limit: limit,
          includeIgnored: includeIgnored,
        ),
      )
      .single;

  Future<void> check(
    String pattern,
    List<String> paths, {
    int limit = environmentFileDiscoveryLimit,
    bool includeIgnored = false,
    bool truncated = false,
  }) async {
    final result = await discover(
      pattern,
      limit: limit,
      includeIgnored: includeIgnored,
    );
    expect(result.limit, limit, reason: pattern);
    expect(result.paths, [...paths]..sort(), reason: pattern);
    expect(result.truncated, truncated, reason: pattern);
    expect(result.complete, !truncated, reason: pattern);
  }

  Future<EnvironmentScopedFileDiscoveryResult> scoped(
    String directory,
    String pattern, {
    int limit = environmentFileDiscoveryLimit,
    bool includeIgnored = false,
  }) async {
    final scope = EnvironmentSearchScope.parse(directory);
    final result = await provider
        .discoverScopedFiles(
          id,
          EnvironmentScopedFileDiscoveryRequest(
            expectedProfileId: profile.profileId,
            scope: scope,
            pattern: pattern,
            includeIgnored: includeIgnored,
            limit: limit,
          ),
        )
        .single;
    expect(result.scope.origin, scope.origin);
    expect(result.scope.path, scope.path);
    expect(result.files.limit, limit);
    return result;
  }

  Future<EnvironmentContentSearchResult> search(
    String pattern, {
    int limit = environmentContentSearchLimit,
    int context = 0,
    bool includeIgnored = false,
    String scope = '',
  }) => provider
      .searchContent(
        id,
        EnvironmentContentSearchRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          limit: limit,
          context: context,
          relativePath: scope,
          includeIgnored: includeIgnored,
        ),
      )
      .single;

  Future<EnvironmentExternalContentSearchResult> external(
    String target, {
    String pattern = 'needle',
    int limit = environmentContentSearchLimit,
    int context = 0,
    bool includeIgnored = false,
  }) async {
    final scope = EnvironmentSearchScope.parse(target);
    final result = await provider
        .searchExternalContent(
          id,
          EnvironmentExternalContentSearchRequest(
            expectedProfileId: profile.profileId,
            scope: scope,
            pattern: pattern,
            limit: limit,
            context: context,
            includeIgnored: includeIgnored,
          ),
        )
        .single;
    expect(result.scope.origin, scope.origin);
    expect(result.scope.path, scope.path);
    expect(result.content.limit, limit);
    expect(result.content.context, context);
    return result;
  }

  // Run both traversals over the same source. Context must never displace,
  // re-center or reorder a hit, or change the evidence for matchLimit.
  Future<EnvironmentContentSearchResult> withContext({
    int context = 2,
    int limit = environmentContentSearchLimit,
    String scope = '',
    bool includeIgnored = false,
    bool truncated = false,
    bool incomplete = false,
  }) async {
    Future<EnvironmentContentSearchResult> run(int radius) async {
      if (scope.startsWith('/') || scope.startsWith('~/')) {
        return (await external(
          scope,
          limit: limit,
          context: radius,
          includeIgnored: includeIgnored,
        )).content;
      }
      return search(
        'needle',
        scope: scope,
        limit: limit,
        context: radius,
        includeIgnored: includeIgnored,
      );
    }

    final zero = await run(0);
    expect(zero.context, 0);
    expect(zero.contextLines, isEmpty);
    expect(zero.contextIncomplete, isFalse);
    final result = await run(context);
    expect(result.context, context);
    expect(result.limit, limit);
    expect(result.coverage, zero.coverage);
    expect(result.truncated, truncated);
    expect(result.contextIncomplete, incomplete);
    expect(
      result.matches.map((m) => (m.path, m.lineNumber, m.snippet)),
      zero.matches.map((m) => (m.path, m.lineNumber, m.snippet)),
    );
    return result;
  }

  Future<void> checkContent(
    String pattern,
    List<(String, int, String)> matches, {
    int limit = environmentContentSearchLimit,
    bool includeIgnored = false,
    bool truncated = false,
    String scope = '',
  }) async {
    final result = await search(
      pattern,
      limit: limit,
      includeIgnored: includeIgnored,
      scope: scope,
    );
    expect(result.limit, limit, reason: pattern);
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
    for (final all in [false, true]) {
      for (final limit in [1, 100]) {
        final legacy = await discover(
          pattern,
          limit: limit,
          includeIgnored: all,
        );
        final result = await scoped(
          '.',
          pattern,
          limit: limit,
          includeIgnored: all,
        );
        expect(result.files.paths, legacy.paths);
        expect(result.files.coverage, legacy.coverage);
      }
    }
  });

  test('workspace prefixes are literal and not part of the glob', () async {
    const dir = r'~/--sdk [*]?{a,b}\%2Fé';
    const direct = ['.hidden.dart', 'a.dart'];
    const nested = ['src/a.dart', '~/.nested.dart'];
    for (final name in [...direct, ...nested, 'b.DART']) {
      put('$dir/$name');
    }
    put('0/before.dart');
    put('~/--first.dart');
    put('${dir}2/sibling.dart');
    for (final (pattern, expected) in [
      ('*.dart', direct),
      ('**/*.dart', nested),
      ('{*.dart,**/*.dart}', [...direct, ...nested]),
    ]) {
      final result = await scoped('./$dir//.', pattern, limit: expected.length);
      expect(result.files.complete, isTrue);
      expect(result.files.paths, [for (final name in expected) '$dir/$name']);
      for (final path in result.files.paths) {
        expect(result.scope.fileAddress(path).render(), './$path');
      }
    }
  });

  test(
    'workspace discovery prunes siblings but keeps ancestor ignores',
    () async {
      put('.gitignore', 'blocked/\n*.gen.dart\n');
      put('pkg/.ignore', 'above.dart\n!local.gen.dart\n');
      put('pkg/lib/.rgignore', 'drop.dart\n');
      put('a/.ignore', '{unclosed\n'); // Entering this sibling would fail.
      put('pkg/earlier/first.dart');
      put('pkg/lib2/sibling.dart');
      put('pkg/blocked/hidden.dart');
      const visible = ['pkg/lib/local.gen.dart'];
      const ignored = [
        'pkg/lib/above.dart',
        'pkg/lib/drop.dart',
        'pkg/lib/other.gen.dart',
      ];
      for (final name in [...visible, ...ignored]) {
        put(name);
      }
      for (final all in [false, true]) {
        final expected = [...visible, if (all) ...ignored]..sort();
        final result = await scoped(
          'pkg/lib',
          '*.dart',
          limit: expected.length,
          includeIgnored: all,
        );
        expect(result.files.paths, expected);
        expect(result.files.complete, isTrue);
        final blocked = await scoped(
          'pkg/blocked',
          '*.dart',
          includeIgnored: all,
        );
        expect(blocked.files.paths, [if (all) 'pkg/blocked/hidden.dart']);
        expect(blocked.files.complete, isTrue);
      }
    },
  );

  test(
    'external traversal applies only local and nested ignore rules',
    () async {
      put('.rgignore', '*.dart\n');
      put('pkg/lib/workspace.dart');
      const dir = r'pkg/--lib [*]{a,b}\%2Fé';
      for (final (parent, origin, name) in [
        (home, '~', 'home.dart'),
        (
          Directory('${root.parent.path}/absolute'),
          '${root.parent.path}/absolute',
          'absolute.dart',
        ),
      ]) {
        final target = Directory('${parent.path}/$dir')
          ..createSync(recursive: true);
        File('${parent.path}/.ignore').writeAsStringSync('pkg/\n*.dart\n');
        File('${target.parent.path}/.rgignore').writeAsStringSync('*.dart\n');
        File('${target.path}/.gitignore').writeAsStringSync('*.gen.dart\n');
        File(
          '${target.path}/.ignore',
        ).writeAsStringSync('*.tmp.dart\n!keep.gen.dart\n');
        File(
          '${target.path}/.rgignore',
        ).writeAsStringSync('!keep.tmp.dart\nrg.dart\n');
        final visible = [
          name,
          '.hidden.dart',
          'keep.gen.dart',
          'keep.tmp.dart',
          'src/keep.gen.dart',
          '~/literal.dart',
        ];
        const ignored = [
          'drop.gen.dart',
          'drop.tmp.dart',
          'rg.dart',
          'src/nested.dart',
        ];
        for (final child in [...visible, ...ignored, '.GiT/secret.dart']) {
          File('${target.path}/$child')
            ..createSync(recursive: true)
            ..writeAsBytesSync([0xff, ...'needle'.codeUnits]);
        }
        File('${target.path}/src/.ignore').writeAsStringSync('/nested.dart\n');
        Link('${target.path}/link.dart').createSync(name);
        Link('${target.path}/alias').createSync('src');
        for (final all in [false, true]) {
          final result = await scoped(
            '$origin/$dir',
            '{*.dart,**/*.dart}',
            includeIgnored: all,
          );
          final expected = [...visible, if (all) ...ignored]..sort();
          expect(result.files.complete, isTrue);
          expect(result.files.paths, [
            for (final file in expected) '${result.scope.path}/$file',
          ]);
          expect(
            result.files.paths.map(
              (path) => result.scope.fileAddress(path).render(),
            ),
            [for (final file in expected) '$origin/$dir/$file'],
          );
          final found = await external('$origin/$dir', includeIgnored: all);
          expect(found.content.complete, isTrue);
          expect(found.content.matches.map((m) => m.path), result.files.paths);
          expect(
            found.content.matches.map((m) => m.snippet),
            everyElement('\ufffdneedle'),
          );
        }
      }
      File('${home.path}/direct.dart').createSync();
      await File('${home.path}/.ignore').delete();
      final atHome = await scoped('~/', '*.dart');
      expect(atHome.files.paths, ['direct.dart']);
      expect(
        atHome.scope.fileAddress(atHome.files.paths.single).render(),
        '~/direct.dart',
      );
    },
  );

  test('the same physical directory retains the requested origin', () async {
    put('.gitignore', '/lib/\n');
    put('lib/flutter_eval.dart', 'needle');
    put('~/lib/literal.dart', 'needle');
    provider.liveObjects.unbind(id);
    provider.liveObjects.bind(
      id,
      WorktreeEnvironment(
        root,
        fileEnvironment: {'HOME': root.path},
        projectRepositoryRoot: repository,
        gitCheckout: (
          root: checkout,
          gitDirectory: gitDirectory,
          marker: marker,
        ),
      ),
    );
    profile = await provider.describeSearch(id);
    expect((await scoped('lib', '*.dart')).files.paths, isEmpty);
    await checkNeedles([], scope: 'lib');
    await checkNeedles(['~/lib/literal.dart'], scope: '~/lib');
    for (final directory in ['~/lib', '${root.path}/lib']) {
      final result = await scoped(directory, '*.dart');
      final address = result.scope.fileAddress(result.files.paths.single);
      expect(address.render(), '$directory/flutter_eval.dart');
      final found = await external(directory);
      final path = found.content.matches.single.path;
      expect(found.scope.fileAddress(path).render(), address.render());
    }
  });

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

  test('glob limits count only matching paths before sorting', () async {
    const pattern = '{*.dart,**/*.dart}';
    const first = 'a/b/c.dart';
    const second = 'a/b.dart';
    put('0.txt');
    put('z.txt');
    await check(pattern, [], limit: 2);
    put(first);
    await check(pattern, [first], limit: 2);
    await check(pattern, [first], limit: 1);
    put(second);
    await check(pattern, [first], limit: 1, truncated: true);
    await check(pattern, [second, first], limit: 2);
    put('a.dart');
    await check(pattern, [second, first], limit: 2, truncated: true);
  });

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
        '\ufffd',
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

  test('reuse literal directory hits without searching siblings', () async {
    const dir = 'pkg/~/lib.dart';
    const file =
        '\ufeff'
        r' --[*]?{x,y}\%2Fé ';
    const line = 'SelectableRegion SelectableRegion';
    const pattern = r'Selectable(Reg|Sect)ion';
    final lib = Directory('${home.path}/$dir')..createSync(recursive: true);
    File('${lib.parent.path}/.ignore').writeAsStringSync('*\n');
    File(
      '${lib.path}/$file',
    ).writeAsStringSync('miss\n$line\r\nSelectableRegion');
    for (final directory in ['~/$dir', lib.path]) {
      final result = await external(directory, pattern: pattern, limit: 2);
      final matches = result.content.matches;
      expect(result.content.complete, isTrue);
      expect(matches.map((m) => (m.lineNumber, m.snippet)), [
        (2, line),
        (3, 'SelectableRegion'),
      ]);
      final address = result.scope.fileAddress(matches.first.path);
      expect(address.render(), '$directory/$file');

      // A broad search would overflow or spend the limit before reaching file.
      final huge = File('${lib.path}/0[*] ')
        ..writeAsStringSync('${'x' * (2 * 1024 * 1024)}SelectableRegion');
      final dense = File('${lib.path}/$file-more')
        ..writeAsStringSync('SelectableRegion\n' * 200);
      await expectLater(
        external(directory, pattern: pattern),
        failure('search_record_overflow'),
      );
      for (final all in [false, true]) {
        for (final limit in [1, 2]) {
          final exact = await external(
            address.render(),
            pattern: pattern,
            includeIgnored: all,
            limit: limit,
          );
          expect(exact.content.truncated, limit == 1);
          expect(
            exact.content.matches.map((m) => (m.path, m.lineNumber, m.snippet)),
            [
              (address.path, 2, line),
              if (limit == 2) (address.path, 3, 'SelectableRegion'),
            ],
          );
        }
      }
      huge.deleteSync();
      dense.deleteSync();
    }
  });

  test(
    'external exact files keep parent ignores and binary detection',
    () async {
      put('.ignore', 'pkg/\n');
      put('pkg/lib/.gitignore', '/ignored.dart\n');
      put('pkg/lib/ignored.dart', 'needle');
      put('pkg/lib/other.dart', 'needle');
      File(
        '${root.path}/pkg/lib/binary',
      ).writeAsBytesSync([0, ...'needle'.codeUnits]);
      Directory('${root.path}/pkg/lib/empty').createSync();
      final lib = '${root.path}/pkg/lib';
      for (final all in [false, true]) {
        final ignored = await external(
          '$lib/ignored.dart',
          includeIgnored: all,
        );
        expect(ignored.content.complete, isTrue);
        expect(ignored.content.matches.map((m) => m.path), [
          if (all) '${lib.substring(1)}/ignored.dart',
        ]);
        final binary = await external('$lib/binary', includeIgnored: all);
        expect(binary.content.complete, isTrue);
        expect(binary.content.matches, isEmpty);
      }
      for (final target in ['$lib/ignored.dart', '$lib/empty']) {
        await expectLater(
          external(target, pattern: '['),
          failure('search_invalid_pattern'),
        );
      }
    },
  );

  test('home root and direct file reach a late match beyond 1 MiB', () async {
    final line = '${'x' * 1023}\n';
    File('${home.path}/large').writeAsStringSync('${line * 1025}needle');
    for (final target in ['~/', '~/large']) {
      final result = await external(target);
      expect(result.content.complete, isTrue);
      final hit = result.content.matches.single;
      expect(hit.path, 'large');
      expect(hit.lineNumber, 1026);
      expect(result.scope.fileAddress(hit.path).render(), '~/large');
    }
  });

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
          await expectLater(
            external('${root.path}/$path', includeIgnored: all),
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
          failure('search_traversal_failed'),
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
      put('dir/wanted');
      final raw = File.fromRawPath(
        Uint8List.fromList([...utf8.encode('${root.path}/bad'), 0xff]),
      );
      raw.createSync();
      await expectLater(
        search('needle', scope: 'wanted'),
        failure('search_traversal_failed'),
      );
      await expectLater(
        scoped('dir', '**'),
        failure('search_traversal_failed'),
      );
      // Even a real sibling with the lossy spelling cannot mask the raw name.
      put('bad\ufffd');
      await expectLater(
        external('${root.path}/wanted'),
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
      await expectLater(scoped('dir', '**'), failure('search_scope_overflow'));
      await expectLater(
        external('${root.path}/wanted'),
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
      await expectLater(
        external('${root.path}/wanted', includeIgnored: true),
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
      // An ignored dependency's ignore metadata must not veto the whole search.
      Link(
        '${root.path}/node_modules/pkg/.ignore',
      ).createSync('../../.gitignore', recursive: true);
      put('src/app.dart', 'import "ui.dart";\nclass App extends Widget {}');
      const app = ('src/app.dart', 2, 'class App extends Widget {}');
      await check('**/*.dart', ['src/app.dart']);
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

  test('search limits count lines across files before sorting', () async {
    const first = ('a/b/c', 2, 'hit hit');
    const second = ('a/b/c', 3, 'hit');
    const retained = [('a/b.txt', 1, 'hit'), first, second];
    await checkContent('hit', [], limit: 3);
    put('a/b/c', 'miss\nhit hit\n');
    await checkContent('hit', [first], limit: 1);
    put('a/b/c', 'miss\nhit hit\nhit\n');
    await checkContent('hit', [first], limit: 1, truncated: true);
    await checkContent('hit', [first, second], limit: 3);
    put('a/b.txt', 'hit');
    await checkContent('hit', retained, limit: 3);
    put('a.txt', 'hit');
    await checkContent('hit', retained, limit: 3, truncated: true);
    final result = await external(root.path, pattern: 'hit', limit: 3);
    expect(result.content.truncated, isTrue);
    expect(
      result.content.matches.map((m) => (m.path, m.lineNumber, m.snippet)),
      [
        for (final (path, line, text) in retained)
          ('${root.path.substring(1)}/$path', line, text),
      ],
    );
  });

  group('surrounding lines', () {
    test('overlap, adjoining windows, gaps and a private extra file', () async {
      // Traversal starts with a/b/c, but a/b.txt sorts first among retained
      // hits. The final a.txt would sort before both if it were retained.
      const hits = {1, 4, 9, 15};
      put(
        'a/b/c',
        [
          for (var i = 1; i <= 15; i++)
            hits.contains(i) ? 'needle needle' : 'row $i',
        ].join('\n'),
      );
      put('a/b.txt', 'before\nneedle\nafter');
      put('a.txt', 'private\nprivate\nneedle');
      final result = await withContext(limit: 5, truncated: true);
      expect(result.matches.map((m) => (m.path, m.lineNumber)), [
        ('a/b.txt', 2),
        for (final number in hits) ('a/b/c', number),
      ]);
      expect(
        result.contextLines.map(
          (r) => (result.matches[r.matchIndex].path, r.lineNumber, r.snippet),
        ),
        [
          ('a/b.txt', 1, 'before'),
          ('a/b.txt', 3, 'after'),
          for (var i = 1; i <= 15; i++)
            if (!hits.contains(i) && i != 12) ('a/b/c', i, 'row $i'),
        ],
      );
    });

    test(
      'exactly N gets trailing context; stop at a near or distant extra',
      () async {
        for (final extra in [null, 3, 4, 5, 11]) {
          put(
            'source',
            [
              for (var i = 1; i <= 12; i++)
                i == 2 || i == extra ? 'needle $i' : 'row $i',
            ].join('\n'),
          );
          final result = await withContext(
            limit: 1,
            truncated: extra != null,
            incomplete: extra != null && extra <= 4,
          );
          expect(result.matches.single.lineNumber, 2);
          expect(result.contextLines.map((r) => (r.lineNumber, r.snippet)), [
            (1, 'row 1'),
            if (extra != 3) (3, 'row 3'),
            if (extra == null || extra > 4) (4, 'row 4'),
          ]);
        }
      },
    );

    test(
      'clipped prefixes, centered hits, invalid bytes and line endings',
      () async {
        final padding = '\u{1d11e}' * 600;
        File('${root.path}/bytes').writeAsBytesSync([
          ...utf8.encode(
            'a$padding\r\n\r\n${padding}needle first ${padding}needle last\r\n',
          ),
          0xff,
          1,
          9,
          127,
          10,
          ...utf8.encode('unterminated'),
        ]);
        final result = await withContext();
        expect(result.matches.single.snippet, contains('needle first'));
        expect(result.contextLines.map((r) => (r.lineNumber, r.snippet)), [
          (1, 'a${'\u{1d11e}' * 249}'),
          (2, ''),
          (4, '\ufffd\ufffd\t\ufffd'),
          (5, 'unterminated'),
        ]);
      },
    );

    test(
      'file and directory scopes keep ignores and binary detection',
      () async {
        for (final path in ['${root.path}/~/src', '${home.path}/src']) {
          Directory(path).createSync(recursive: true);
          File('$path/.ignore').writeAsStringSync('ignored\n');
          File('$path/ignored').writeAsStringSync('before\nneedle\nafter');
          File('$path/binary').writeAsStringSync('secret\nneedle\n\x00');
        }
        for (final prefix in ['./~/src', '${root.path}/~/src', '~/src']) {
          for (final all in [false, true]) {
            for (final scope in [prefix, '$prefix/ignored', '$prefix/binary']) {
              final result = await withContext(
                scope: scope,
                includeIgnored: all,
              );
              final found = all && scope != '$prefix/binary';
              expect(result.matches, hasLength(found ? 1 : 0));
              expect(result.contextLines.map((r) => r.snippet), [
                if (found) ...['before', 'after'],
              ]);
            }
          }
        }
      },
    );

    test(
      'bounds each event, including leading rows exclusive to an extra',
      () async {
        final large = 'x' * 40000;
        put('source', '$large\nneedle\n$large\n' * 40);
        final streamed = await withContext(context: 1);
        expect(streamed.contextLines, hasLength(80));
        expect(
          streamed.contextLines.map((r) => r.snippet.length),
          everyElement(500),
        );
        final huge = 'x' * (2 * 1024 * 1024);
        for (final source in [
          '$huge\nneedle',
          'needle\n$huge',
          'needle\nrow\nrow\n$huge\nneedle',
        ]) {
          put('source', source);
          expect((await search('needle', limit: 1)).matches, hasLength(1));
          await expectLater(
            search('needle', context: 1, limit: 1),
            failure('search_record_overflow'),
          );
        }
      },
    );

    for (final (radius, total) in [(3, 700), (5, 1100)]) {
      test(
        '100 separate hits at context $radius yield $total distinct rows',
        () async {
          final width = 2 * radius + 2;
          put(
            'source',
            [
              for (var i = 0; i < 100 * width; i++)
                i % width == radius ? 'needle' : '$i',
            ].join('\n'),
          );
          final result = await withContext(context: radius);
          expect(result.matches, hasLength(100));
          expect(result.contextLines.length + result.matches.length, total);
          expect(
            result.contextLines.map(
              (r) => (r.matchIndex, r.lineNumber, r.snippet),
            ),
            [
              for (var i = 0; i < 100 * width; i++)
                if (i % width != radius && i % width != width - 1)
                  (i ~/ width, i + 1, '$i'),
            ],
          );
        },
      );
    }

    final full = 'needle${'m' * 494}';
    test(
      'shared Unicode rows count once at exactly 50000 units and one over',
      () async {
        final wide = '\u{1d11e}' * 250;
        final rows = [for (var i = 1; i <= 100; i++) i % 4 == 2 ? full : wide];
        for (final over in [false, true]) {
          put('source', [if (over) 'x', ...rows].join('\n'));
          final result = await withContext(limit: 25, incomplete: over);
          expect(result.matches, hasLength(25));
          expect(result.contextLines, hasLength(75));
          expect(result.contextLines.map((r) => r.lineNumber), [
            for (var i = 1; i <= 100; i++)
              if (i % 4 != (over ? 3 : 2)) i,
          ]);
        }
      },
    );

    test(
      'reserve hits, then take a distance, raw path and line ordered prefix',
      () async {
        // The 99 hits leave 500 units. Line 5 is nearer the second hit than
        // the first. Line 7 needs two units, so no later one-unit row can fit
        // in the prefix, even if it was visited earlier in traversal order.
        const pair = '\u{1d11e}';
        put('a/b/c', 'x\n$full\ny');
        put('a/b.txt', 'z\n${'a' * 495}\n$full\n$pair\n$pair\n$full\n$pair');
        put('z', '$full\n' * 96);
        for (final extra in [false, true]) {
          if (extra) put('zz', 'private\nneedle');
          final result = await withContext(
            limit: 99,
            truncated: extra,
            incomplete: true,
          );
          expect(result.matches, hasLength(99));
          expect(result.matches.map((m) => m.snippet), everyElement(full));
          expect(result.matches.first.path, 'a/b.txt');
          expect(result.contextLines.map((r) => (r.matchIndex, r.lineNumber)), [
            (0, 2),
            (0, 4),
            (1, 5),
          ]);
        }
      },
    );

    test(
      '100 full-length hits leave no space for nonempty neighbors',
      () async {
        put('source', 'before\n$full\nafter\n' * 100);
        final result = await withContext(incomplete: true);
        expect(result.matches.map((m) => (m.lineNumber, m.snippet)), [
          for (var i = 0; i < 100; i++) (3 * i + 2, full),
        ]);
        expect(result.contextLines, isEmpty);
      },
    );
  });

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
