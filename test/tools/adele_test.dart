import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

// ignore: avoid_relative_lib_imports
import '../../packages/plugin_runtime/lib/plugin_runtime.dart';
import '../../tools/adele.dart';
import '../../tools/backend_artifacts.dart' show publishStockPluginInstallation;
import '../../tools/build_timing.dart';
import '../../tools/stock_frontend_descriptors.dart';
import '../../tools/test_runner.dart';

void main() {
  const ciShardCounts = {
    'adele_tools': 2,
    'git_backend': 7,
    'adele_desktop': 4,
    'adele_plugin_interactions': 3,
  };

  test(
    'editor-smoke wires workspace and preparation as independent opt-ins',
    () {
      final source = File('tools/adele.dart').readAsStringSync();
      final start = source.indexOf("case 'editor-smoke':");
      final route = source.substring(
        start,
        source.indexOf("case 'bootstrap':", start),
      );
      expect(
        route,
        contains("prepareOnly: arguments.contains('--prepare-only')"),
      );
      expect(
        route,
        contains("final workspace = arguments.contains('--workspace')"),
      );
      expect(route, contains('workspace: workspace'));
      expect(route, contains('arguments.skip(2).toSet().length'));
      expect(route, contains('linux [--workspace] [--prepare-only]'));
    },
  );

  test(
    'editor-smoke rejects unsupported and duplicate options before preparation',
    () async {
      for (final options in [
        <String>[],
        ['windows', '--workspace'],
        ['linux', '--workspace', '--workspace'],
        ['linux', '--prepare-only', '--prepare-only'],
        ['linux', '--other'],
      ]) {
        final result = await Process.run(Platform.resolvedExecutable, [
          'tools/adele.dart',
          'editor-smoke',
          ...options,
        ]);
        expect(result.exitCode, 64, reason: options.toString());
        expect(result.stderr, contains('linux [--workspace] [--prepare-only]'));
      }
    },
  );

  test('validation timing splits elapsed time before rounding', () {
    expect(
      formatValidationTiming(
        elapsed: const Duration(milliseconds: 4230),
        execution: const Duration(milliseconds: 610),
      ),
      'elapsed 4.2s (preparation 3.6s, execution 610ms)',
    );
  });

  group('test target pool', () {
    TestTarget target(
      String name,
      String path, {
      String executable = 'flutter',
    }) => TestTarget(
      name: name,
      path: path,
      executable: executable,
      arguments: [],
    );

    test(
      'bounds concurrency, overlaps work, and executes every target',
      () async {
        final List<TestTarget> targets = _targets(5);
        final List<Completer<void>> releases = <Completer<void>>[
          for (int index = 0; index < targets.length; index++)
            Completer<void>(),
        ];
        final List<String> started = <String>[];
        int active = 0;
        int maximumActive = 0;

        final Future<TestRunSummary> pending = runTestTargets(
          targets: targets,
          jobs: 2,
          execute: (TestTarget target) async {
            active++;
            maximumActive = active > maximumActive ? active : maximumActive;
            started.add(target.name);
            await releases[int.parse(target.name)].future;
            active--;
            return 0;
          },
        );

        await _until(() => started.length == 2);
        expect(maximumActive, 2);
        expect(started, <String>['0', '1']);
        releases[0].complete();
        await _until(() => started.length == 3);
        expect(active, 2);
        for (final Completer<void> release in releases) {
          if (!release.isCompleted) release.complete();
        }

        final TestRunSummary summary = await pending;
        expect(started, <String>['0', '1', '2', '3', '4']);
        expect(summary.succeeded, isTrue);
        expect(summary.results, hasLength(5));
        expect(maximumActive, 2);
      },
    );

    test('continues queued targets and fails after one target fails', () async {
      final List<String> executed = <String>[];
      final TestRunSummary summary = await runTestTargets(
        targets: _targets(4),
        jobs: 2,
        execute: (TestTarget target) async {
          executed.add(target.name);
          return target.name == '1' ? 7 : 0;
        },
      );

      expect(executed, containsAll(<String>['0', '1', '2', '3']));
      expect(summary.succeeded, isFalse);
      expect(summary.passed, 3);
      expect(summary.failures.single.target.name, '1');
      expect(summary.failures.single.exitCode, 7);
    });

    test('records executor exceptions and continues', () async {
      final List<String> executed = <String>[];
      final TestRunSummary summary = await runTestTargets(
        targets: _targets(3),
        jobs: 1,
        execute: (TestTarget target) async {
          executed.add(target.name);
          if (target.name == '0') throw StateError('start failed');
          return 0;
        },
      );

      expect(executed, <String>['0', '1', '2']);
      expect(summary.failures.single.exitCode, 1);
      expect(summary.failures.single.error, isA<StateError>());
    });

    test(
      'bypasses blocked Flutter targets without reordering results',
      () async {
        final first = target('first', 'app');
        final alias = target(
          'alias',
          Directory('./app/nested//../').absolute.path,
        );
        final other = target('other', 'packages/ui');
        final dart = target('dart', 'app', executable: 'dart');
        final targets = [first, alias, other, dart];
        final started = <TestTarget>[];
        final completed = <TestTarget>[];
        final releaseFirst = Completer<int>();
        final dartStarted = Completer<void>();

        final pending = runTestTargets(
          targets: targets,
          jobs: 2,
          onStart: started.add,
          onComplete: (result) => completed.add(result.target),
          execute: (target) {
            if (target == first) return releaseFirst.future;
            if (target == dart) dartStarted.complete();
            return Future.value(0);
          },
        );

        await dartStarted.future;
        expect(started, [first, other, dart]);
        expect(completed, contains(other));
        releaseFirst.complete(0);
        final summary = await pending;
        expect(started, [first, other, dart, alias]);
        expect(completed.indexOf(first), lessThan(completed.indexOf(alias)));
        expect(summary.results.map((result) => result.target), targets);
        expect(summary.succeeded, isTrue);
      },
    );

    test(
      'releases the Flutter directory after failure and exception',
      () async {
        final targets = [
          for (final name in ['exit', 'throw', 'pass']) target(name, 'app'),
        ];
        final error = StateError('start failed');
        final events = <String>[];
        final summary = await runTestTargets(
          targets: targets,
          jobs: 3,
          onStart: (target) => events.add('start ${target.name}'),
          onComplete: (result) => events.add('end ${result.target.name}'),
          execute: (target) {
            if (target.name == 'throw') throw error;
            return Future.value(target.name == 'exit' ? 7 : 0);
          },
        );

        expect(events, [
          for (final t in targets) ...['start ${t.name}', 'end ${t.name}'],
        ]);
        expect(summary.results.map((r) => r.exitCode), [7, 1, 0]);
        expect(summary.results[1].error, same(error));
        expect(summary.passed, 1);
      },
    );
  });

  group('target discovery', () {
    test('matches literal name or path substrings in registry order', () {
      final owners = parseAnalysisOptions([]).targets;
      for (final filter in [
        'configuration_',
        'plugins/openai',
        'agent_configuration',
        'Agent_configuration',
        'agent.configuration',
        '[',
        '.',
        'flutter',
      ]) {
        for (final arguments in [
          ['--list', '--filter', filter],
          ['--filter=$filter', '--list'],
        ]) {
          final analysis = parseAnalysisOptions(arguments);
          expect(analysis.list, isTrue);
          expect(analysis.targets, [
            for (final owner in owners)
              if (owner.name.contains(filter) ||
                  owner.checks.any((check) => check.path.contains(filter)))
                owner,
          ], reason: arguments.toString());
          expect(parseTestOptions(arguments).listing, [
            for (final target in testTargets)
              if (target.name.contains(filter) || target.path.contains(filter))
                target,
          ], reason: arguments.toString());
        }
      }
    });

    test('a matching substring is not an execution target', () {
      const partial = 'agent_configuration';
      expect(
        () => parseAnalysisOptions(['--target', partial]),
        throwsA(isA<TestUsageException>()),
      );
      expect(
        () => lookupTestTarget(partial),
        throwsA(isA<TestUsageException>()),
      );
    });

    test('rejects invalid filters and execution options with --list', () {
      for (final arguments in [
        ['--filter', 'git'],
        ['--target=adele_tools', '--filter=tools'],
        ['--list', '--filter'],
        ['--list', '--filter', '--target=git'],
        ['--list', '--filter', ''],
        ['--list', '--filter='],
        ['--list', '--filter=  '],
        ['--list', '--filter=git', '--filter', 'git'],
        ['--list', '--list'],
        ['--list', '--target=adele_tools'],
        ['--target', 'adele_tools', '--list', '--filter=tools'],
        ['--list', '--file=test/tools/adele_test.dart'],
        ['--list', '--plain-name=x'],
        ['--list', '--name=x'],
        ['--list', '--jobs=2'],
        ['--list', '--ci'],
        ['--list', '--shard=1'],
      ]) {
        for (final parse in [parseAnalysisOptions, parseTestOptions]) {
          expect(
            () => parse(arguments),
            throwsA(isA<TestUsageException>()),
            reason: arguments.toString(),
          );
        }
      }
    });
  });

  group('analysis options', () {
    test('discovery and full analysis cover exactly the selectable owners', () {
      final expected = [
        'adele_tools\tdart\ttools\ttest/tools',
        for (final package in analysisTargets)
          '${package.name}\t${package.flutter ? 'flutter' : 'dart'}\t${package.path}',
      ];
      final listing = parseAnalysisOptions(['--list']);
      final full = parseAnalysisOptions([]);
      expect(listing.list, isTrue);
      expect(full.list, isFalse);
      expect(listing.targets.map((target) => target.listing), expected);
      expect(full.targets, orderedEquals(listing.targets));
      for (final target in full.targets) {
        for (final arguments in [
          ['--target', target.name],
          ['--target=${target.name}'],
        ]) {
          final selection = parseAnalysisOptions(arguments);
          expect(selection.list, isFalse);
          expect(selection.targets, [target]);
        }
      }
    });

    test('mixed selectors run once in first-requested order', () {
      final options = parseAnalysisOptions([
        '--target=chat_strategy_frontend',
        '--target',
        'git',
        '--target=adele_tools',
        '--target',
        'chat_strategy_frontend',
        '--target=git',
      ]);
      expect(options.targets.map((target) => target.name), [
        'chat_strategy_frontend',
        'git',
        'adele_tools',
      ]);
    });

    test('invalid requests explain the error and point to discovery', () {
      for (final arguments in [
        ['--target'],
        ['--target', ''],
        ['--target='],
        ['--target', '  '],
        ['--target=\t'],
        ['--target', '--target=git'],
        ['--target=-x'],
        ['--target=Git'],
        ['--target=git '],
        ['--target=git', '--target', 'adele_plugin_interactions'],
        ['--target=git', '--target'],
        ['git'],
        ['--target=git', 'extra'],
        ['--jobs=2'],
        ['--ci'],
        ['--json'],
        ['--list', '--list'],
        ['--list', '--target=git'],
        ['--target=git', '--list'],
      ]) {
        expect(
          () => parseAnalysisOptions(arguments),
          throwsA(
            isA<TestUsageException>().having(
              (error) => error.message,
              'message',
              contains('analyze --list'),
            ),
          ),
          reason: arguments.toString(),
        );
      }
    });
  });

  group('--jobs', () {
    test('uses a processor-bounded default', () {
      expect(parseTestJobs(const <String>[], numberOfProcessors: 2), 2);
      expect(parseTestJobs(const <String>[], numberOfProcessors: 32), 2);
      expect(parseTestJobs(const <String>[], numberOfProcessors: 0), 1);
    });

    test('accepts separated and equals forms', () {
      expect(parseTestJobs(<String>['--jobs', '3']), 3);
      expect(parseTestJobs(<String>['--jobs=5']), 5);
    });

    test(
      'rejects missing, zero, negative, malformed, and duplicate values',
      () {
        for (final List<String> arguments in <List<String>>[
          <String>['--jobs'],
          <String>['--jobs', '0'],
          <String>['--jobs', '-1'],
          <String>['--jobs', 'two'],
          <String>['--jobs', '2', '--jobs=3'],
        ]) {
          expect(
            () => parseTestJobs(arguments),
            throwsA(isA<TestUsageException>()),
            reason: arguments.toString(),
          );
        }
      },
    );
  });

  group('test options', () {
    test('target forms produce equivalent options and maintained targets', () {
      for (final target in testTargets) {
        for (final ci in [false, true]) {
          final separated = parseTestOptions([
            '--target',
            target.name,
            if (ci) '--ci',
          ]);
          final equals = parseTestOptions([
            '--target=${target.name}',
            if (ci) '--ci',
          ]);
          expect(separated.targets.single, same(target));
          expect(separated.jobs, 1);
          expect(separated.ci, ci);
          expect(separated.shard, isNull);
          expect(equals.targets.single, same(target));
          expect(equals.jobs, separated.jobs);
          expect(equals.ci, separated.ci);
          expect(equals.shard, isNull);
        }
      }
      expect(parseTestOptions(['--ci', '--target=adele_tools']).ci, isTrue);
    });

    test('mixed local selectors run once in first-requested order', () {
      final options = parseTestOptions([
        '--target=git_backend',
        '--target',
        'adele_tools',
        '--target=adele_contract',
        '--target',
        'git_backend',
        '--target=adele_tools',
      ]);
      expect(options.targets.map((target) => target.name), [
        'git_backend',
        'adele_tools',
        'adele_contract',
      ]);
      expect(options.jobs, 1);
      expect(options.ci, isFalse);
      expect(options.focused, isFalse);
    });

    test('focus preserves values, file order and target runner policy', () {
      const first = 'plugins/git/packages/backend/test/z_test.dart';
      const second = 'plugins/git/packages/backend/test/a=b_test.dart';
      const literal = r'  a=[b, c? $  ';
      const regex = r'^a=(b|c){1,2}$';
      for (final (flag, value) in [
        ('--plain-name', literal),
        ('--name', regex),
      ]) {
        for (final filter in [
          [flag, value],
          ['$flag=$value'],
        ]) {
          final options = parseTestOptions([
            '--file=$first',
            ...filter,
            '--ci',
            '--target=git_backend',
            '--file',
            second,
            '--file',
            first,
          ]);
          expect(options.focused, isTrue);
          expect(options.files, [first, second]);
          expect(options.jobs, 1);
          expect(
            options.targets.single.argumentsFor(
              ci: options.ci,
              nameFilter: options.nameFilter,
              testFiles: ['test/z_test.dart', 'test/a=b_test.dart'],
            ),
            [
              'test',
              '--timeout',
              '4m',
              '--concurrency',
              '1',
              '$flag=$value',
              'test/z_test.dart',
              'test/a=b_test.dart',
            ],
          );
        }
      }
    });

    test('name alone leaves ordinary package discovery to the runner', () {
      final options = parseTestOptions([
        '--target=plugin_runtime',
        '--plain-name=--ci',
      ]);
      expect(options.files, isEmpty);
      expect(options.ci, isFalse);
      expect(
        options.targets.single.argumentsFor(nameFilter: options.nameFilter),
        ['test', '--timeout', '10s', '--plain-name=--ci'],
      );
    });

    test('multiline filters stay separate without exposing SDK flags', () {
      final target = lookupTestTarget('adele_contract');
      const file = 'test/example_test.dart';
      for (final flag in ['--plain-name', '--name']) {
        for (final newline in ['\r', '\n', '\r\n']) {
          final value = '  first$newline second=a.b  ';
          final options = parseTestOptions([
            '--target=adele_contract',
            flag,
            value,
          ]);
          expect(
            target.argumentsFor(
              nameFilter: options.nameFilter,
              testFiles: [file],
            ),
            ['test', flag, value, file],
          );
        }

        const value = '--enable-experiment=a.b\nx=y';
        final options = parseTestOptions([
          '--target=adele_contract',
          '$flag=$value',
        ]);
        final args = target.argumentsFor(
          nameFilter: options.nameFilter,
          testFiles: [file],
        );
        expect(args, ['test', '--name', isNot(startsWith('-')), file]);
        final pattern = RegExp(args[2]);
        expect(pattern.hasMatch(value), isTrue);
        expect(
          pattern.hasMatch('--enable-experiment=axb\nx=y'),
          flag == '--name',
        );
      }
    });

    test('filters require a test runner and unambiguous, nonblank values', () {
      const target = '--target=adele_tools';
      for (final arguments in [
        for (final flag in ['--file', '--name', '--plain-name']) ...[
          ['$flag=x'],
          [target, flag],
          [target, '$flag='],
          [target, flag, '  \t'],
          [target, flag, '--ci'],
          [target, '--ci', '--shard=1', '$flag=x'],
          ['--target=adele_credential_store_native', '$flag=x'],
        ],
        for (final first in ['--name', '--plain-name'])
          for (final second in ['--name', '--plain-name'])
            [target, first, 'x', '$second=y'],
        [target, '--plain-name=x', target],
        [target, '--name=x', '--jobs=1'],
        [target, '--name', '['],
        [target, '--name=x', '--', '--reporter=expanded'],
        [target, '--file=x', '--concurrency=1'],
      ]) {
        expect(
          () => parseTestOptions(arguments),
          throwsA(isA<TestUsageException>()),
          reason: arguments.toString(),
        );
      }
    });

    test('accepts each 1-based CI shard in either form', () {
      for (final MapEntry(key: name, value: count) in ciShardCounts.entries) {
        for (var shard = 1; shard <= count; shard++) {
          for (final option in [
            ['--shard', '$shard'],
            ['--shard=$shard'],
          ]) {
            final options = parseTestOptions([
              ...option,
              '--ci',
              '--target=$name',
            ]);
            expect(options.targets.single.name, name);
            expect(options.ci, isTrue);
            expect(options.jobs, 1);
            expect(options.shard, shard);
          }
        }
      }
      expect(parseTestOptions([]).shard, isNull);
      expect(parseTestOptions([]).targets, testTargets);
    });

    final invalidOptions = <List<String>>[
      ['--target'],
      ['--target', ''],
      ['--target='],
      ['--target', '--ci'],
      ['--target=--ci'],
      ['--target=adele_tools', '--target'],
      ['--target=adele_tools', '--target=  '],
      ['--target=adele_tools', '--target=adele_tools', '--ci'],
      for (final options in [
        ['--ci'],
        ['--ci', '--shard=1'],
        ['--shard=1'],
        ['--jobs=1'],
        ['--file=test/tools/adele_test.dart'],
        ['--name=x'],
        ['--plain-name=x'],
        ['--filter=tools'],
        ['--list'],
      ])
        ['--target=adele_tools', ...options, '--target', 'git_backend'],
      ['--ci'],
      ['--target', 'adele_tools', '--ci', '--ci'],
      ['--target=adele_tools', '--ci', '--ci'],
      ['--other'],
      ['--shard', '1'],
      for (final MapEntry(key: name, value: count)
          in ciShardCounts.entries) ...[
        ['--target=$name', '--shard=1'],
        ['--target=$name', '--ci', '--shard=${count + 1}'],
      ],
      ['--target=plugin_runtime', '--ci', '--shard=1'],
      ['--target=git_desktop_tests', '--ci', '--shard=1'],
      ['--target=adele_plugin_interactions', '--ci', '--shard=1', '--jobs=2'],
      ['--target=missing', '--ci', '--shard=1'],
      ['--jobs=2', '--ci', '--shard=1'],
      for (final name in ciShardCounts.keys)
        for (final shard in [
          ['--shard'],
          ['--shard='],
          ['--shard', '--ci'],
          ['--shard', '0'],
          ['--shard=-1'],
          ['--shard=01'],
          ['--shard=1/4'],
          ['--shard=1.0'],
          ['--shard=one'],
          ['--shard=9999999999999999999999999'],
          ['--shard=1', '--shard=2'],
          ['--shard', '1', '--shard=1'],
          ['--shard=1', '--shard', '1'],
        ])
          ['--target=$name', '--ci', ...shard],
      for (final target in [
        ['--target', 'adele_tools'],
        ['--target=adele_tools'],
      ])
        for (final jobs in [
          ['--jobs', '2'],
          ['--jobs=2'],
        ]) ...[
          [...target, ...jobs],
          [...jobs, ...target],
        ],
    ];

    test('rejects missing, empty, duplicate, and conflicting options', () {
      for (final arguments in invalidOptions) {
        expect(
          () => parseTestOptions(arguments),
          throwsA(isA<TestUsageException>()),
          reason: arguments.toString(),
        );
      }
    });

    test(
      'unknown names reject the entire selection and point to discovery',
      () {
        for (final name in [
          'missing',
          'adele_tool',
          'Adele_tools',
          'adele_tools ',
        ]) {
          expect(
            () => parseTestOptions(['--target=adele_tools', '--target', name]),
            throwsA(
              isA<TestUsageException>().having(
                (error) => error.message,
                'message',
                allOf(
                  startsWith('Unknown test target: $name.'),
                  contains('test --list'),
                ),
              ),
            ),
          );
        }
      },
    );

    for (final arguments in [
      ...invalidOptions,
      ['--target', 'missing'],
      ['--target=missing', '--ci'],
    ]) {
      test('CLI rejects $arguments before preparation or execution', () async {
        final script = File('tools/adele.dart').absolute.path;
        final directory = Directory.systemTemp.createTempSync(
          'adele-test-options-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final result = await Process.run(Platform.resolvedExecutable, [
          script,
          'test',
          ...arguments,
        ], workingDirectory: directory.path);
        expect(result.exitCode, 64, reason: arguments.toString());
        expect(result.stderr, startsWith('ERROR: '));
        expect(result.stdout, startsWith('Usage: dart tools/adele.dart'));
        expect(result.stdout, contains('--target=NAME'));
        expect(result.stdout, isNot(contains('==>')));
        expect(directory.listSync(), isEmpty);
      });
    }
  });

  group('test plan', () {
    test(
      'native credential command runs pinned locked checks and stops on failure',
      () async {
        final fixture = Directory.systemTemp.createTempSync('adele-native-');
        addTearDown(() => fixture.deleteSync(recursive: true));
        final native = Directory(
          '${fixture.path}/packages/credential_store/native',
        )..createSync(recursive: true);
        final trace = File('${fixture.path}/trace');
        final rustup = File('${fixture.path}/rustup')
          ..writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$PWD" "$*" >> "$TRACE"
if [ "$4" = test ]; then exit "$TEST_EXIT"; fi
exit "$CLIPPY_EXIT"
''');
        expect((await Process.run('chmod', ['+x', rustup.path])).exitCode, 0);
        final packages = File('${fixture.path}/package_config.json')
          ..writeAsStringSync(
            jsonEncode({'configVersion': 2, 'packages': <Object?>[]}),
          );
        for (final (testExit, clippyExit) in [(0, 0), (7, 0), (0, 9)]) {
          if (trace.existsSync()) trace.deleteSync();
          final result = await Process.run(
            Platform.resolvedExecutable,
            [
              '--packages=${packages.path}',
              File('tools/adele.dart').absolute.path,
              'test-credential-store-native',
            ],
            workingDirectory: fixture.path,
            environment: {
              'PATH': fixture.path,
              'TRACE': trace.path,
              'TEST_EXIT': '$testExit',
              'CLIPPY_EXIT': '$clippyExit',
            },
          );
          expect(result.exitCode, testExit != 0 ? testExit : clippyExit);
          expect(trace.readAsLinesSync(), [
            native.path,
            'run 1.93.0 cargo test --locked',
            if (testExit == 0) ...[
              native.path,
              'run 1.93.0 cargo clippy --locked --all-targets --features fixture-probe -- -D warnings',
            ],
          ]);
          expect(Directory('${fixture.path}/.adele').existsSync(), isFalse);
        }
      },
      skip: !Platform.isLinux
          ? 'Linux native target uses a shell fixture.'
          : false,
    );

    test(
      'CLI works with no resolved workspace packages or bootstrap',
      () async {
        final fixture = Directory.systemTemp.createTempSync('adele-test-plan-');
        addTearDown(() => fixture.deleteSync(recursive: true));
        final packages = File('${fixture.path}/package_config.json')
          ..writeAsStringSync(
            jsonEncode({'configVersion': 2, 'packages': <Object?>[]}),
          );
        final result = await Process.run(Platform.resolvedExecutable, [
          '--packages=${packages.path}',
          File('tools/adele.dart').absolute.path,
          'test-plan',
          '--json',
        ], workingDirectory: fixture.path);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(jsonDecode(result.stdout as String), jsonDecode(testPlanJson()));
        expect(fixture.listSync().map((entry) => entry.path), [packages.path]);
      },
    );

    test(
      'catalog and checkout preparation are included in maintained targets',
      () {
        final runtime = lookupTestTarget('plugin_runtime');
        expect(runtime.path, 'packages/plugin_runtime');
        expect(runtime.executable, 'dart');
        expect(runtime.argumentsFor(), ['test', '--timeout', '10s']);
        expect(
          File(
            '${runtime.path}/test/prepared_plugin_catalog_test.dart',
          ).existsSync(),
          isTrue,
        );
        final tools = lookupTestTarget('adele_tools');
        expect(tools.path, '.');
        expect(tools.executable, 'dart');
        expect(tools.testDirectory, 'test/tools');
        expect(tools.ciTestConcurrency, isNull);
        expect(tools.argumentsFor(), ['test', 'test/tools']);
        expect(tools.argumentsFor(ci: true), ['test', 'test/tools']);
        const selected = ['test/tools/adele_test.dart'];
        expect(tools.argumentsFor(ci: true, testFiles: selected), [
          'test',
          ...selected,
        ]);
        for (final suite in [
          'desktop_tool_cache_test.dart',
          'desktop_final_input_fence_test.dart',
          'desktop_launcher_routing_test.dart',
          'stock_installation_publication_test.dart',
          'desktop_backend_compile_failure_test.dart',
          'desktop_frontend_compile_failure_test.dart',
          'desktop_source_invalidation_test.dart',
          'desktop_identity_invalidation_test.dart',
          'desktop_publication_recovery_test.dart',
        ]) {
          final file = File('test/tools/$suite');
          expect(file.existsSync(), isTrue, reason: file.path);
        }
        final plan = jsonDecode(testPlanJson()) as Map<String, Object?>;
        expect(
          (plan['include']! as List<Object?>).cast<Map<String, Object?>>().map(
            (entry) => entry['name'],
          ),
          containsAll(['plugin_runtime', 'adele_tools']),
        );
      },
    );

    test(
      'expands Git, desktop and interaction shards before unsharded targets',
      () {
        final Map<String, Object?> plan =
            jsonDecode(testPlanJson())! as Map<String, Object?>;
        final List<Object?> include = plan['include']! as List<Object?>;
        final Iterable<Map<String, Object?>> entries = include.cast();
        final List<String> names = <String>[
          for (final Map<String, Object?> item in entries)
            item['name']! as String,
        ];

        expect(
          testTargets.map((target) => target.name).toSet(),
          hasLength(testTargets.length),
        );
        expect(names, <String>[
          for (final MapEntry(key: name, value: count) in ciShardCounts.entries)
            for (var shard = 1; shard <= count; shard++) name,
          for (final TestTarget target in testTargets)
            if (!ciShardCounts.containsKey(target.name)) target.name,
        ]);
        expect(names.toSet(), hasLength(testTargets.length));
        expect(
          entries.map((entry) => entry['displayName']).toSet(),
          hasLength(include.length),
        );
        for (final target in testTargets) {
          final selected = entries
              .where((entry) => entry['name'] == target.name)
              .toList();
          final count = ciShardCounts[target.name] ?? 1;
          expect(selected, hasLength(count));
          expect(target.ciShards, count);
          expect(target.ciTestFileCosts, count > 1 ? isNotEmpty : isNull);
          for (var index = 0; index < selected.length; index++) {
            final entry = selected[index];
            expect(
              entry['displayName'],
              count > 1 ? '${target.name} (${index + 1}/$count)' : target.name,
            );
            expect(entry['shard'], count > 1 ? index + 1 : null);
            expect(entry['shardCount'], target.ciShards);
            expect(entry['linuxDesktopDeps'], target.linuxDesktopDeps);
            expect(entry['linuxPtyDeps'], target.linuxPtyDeps);
            expect(entry['nativeCodeEditor'], target.nativeCodeEditor);
            expect(entry['nativeToml'], target.nativeToml);
            expect(entry['ciTestConcurrency'], target.ciTestConcurrency);
            final options = parseTestOptions([
              '--target',
              entry['name']! as String,
              '--ci',
              if (entry['shard'] != null) '--shard=${entry['shard']}',
            ]);
            expect(options.shard, entry['shard']);
          }
        }
        const nativeEditorTargets = [
          'source_editor_frontend',
          'adele_desktop',
          'adele_plugin_interactions',
        ];
        expect(
          testTargets
              .where((target) => target.nativeCodeEditor)
              .map((target) => target.name),
          unorderedEquals(nativeEditorTargets),
        );
        const nativeTomlTargets = [
          'adele_toml_document',
          'adele_configuration_store',
          'adele_settings_host',
          'git_desktop_tests',
          'filesystem_tools_backend',
          'filesystem_tools_frontend',
          'search_tools_backend',
          'command_tools_backend',
          'command_tools_frontend',
          'agents_md_backend',
          'agent_configuration_frontend',
          'model_configuration_frontend',
          'conservative_tool_policy_backend',
          'chat_strategy_backend',
          'chat_strategy_frontend',
          'session_evaluator_frontend',
          'local_directory_project_frontend',
          'task_browser_frontend',
          'terminal_frontend',
          'diff_viewer_frontend',
          'source_editor_frontend',
          'openai_frontend',
          'adele_desktop',
          'adele_plugin_interactions',
        ];
        expect(
          testTargets
              .where((target) => target.nativeToml)
              .map((target) => target.name),
          unorderedEquals(nativeTomlTargets),
        );
        for (final entry in entries) {
          expect(
            entry['nativeCodeEditor'],
            nativeEditorTargets.contains(entry['name']),
          );
          expect(
            entry['nativeToml'],
            nativeTomlTargets.contains(entry['name']),
          );
        }
        expect(
          include,
          everyElement(
            isA<Map<String, Object?>>().having(
              (Map<String, Object?> item) => item.keys,
              'keys',
              unorderedEquals(<String>[
                'name',
                'displayName',
                'shard',
                'shardCount',
                'linuxDesktopDeps',
                'linuxPtyDeps',
                'nativeCodeEditor',
                'nativeToml',
                'ciTestConcurrency',
              ]),
            ),
          ),
        );
        expect(
          <String>[
            for (final TestTarget target in testTargets)
              if (target.linuxDesktopDeps) target.name,
          ],
          <String>['adele_desktop'],
        );
        expect(
          testTargets
              .where((target) => target.linuxPtyDeps)
              .map((target) => target.name),
          unorderedEquals([
            'git_backend',
            'adele_desktop',
            'adele_plugin_interactions',
          ]),
        );
        expect(
          <String, Object?>{
            for (final Map<String, Object?> item in entries)
              item['name']! as String: item['ciTestConcurrency'],
          },
          <String, Object?>{
            for (final TestTarget target in testTargets)
              target.name: switch (target.name) {
                'contract_codegen' => 4,
                'git_backend' ||
                'git_desktop_tests' ||
                'adele_desktop' ||
                'adele_plugin_interactions' => 1,
                _ => null,
              },
          },
        );
      },
    );

    test('native prerequisites cover transitive test dependencies', () {
      final manifests = <String, YamlMap>{};
      for (final path in {
        ...analysisTargets.map((target) => target.path),
        ...testTargets.map((target) => target.path),
      }) {
        final manifest =
            loadYaml(File('$path/pubspec.yaml').readAsStringSync()) as YamlMap;
        manifests[manifest['name'] as String] = manifest;
      }
      for (final target in testTargets) {
        final manifest =
            loadYaml(File('${target.path}/pubspec.yaml').readAsStringSync())
                as YamlMap;
        final pending = <String>[
          manifest['name'] as String,
          ...?((manifest['dev_dependencies'] as YamlMap?)?.keys.cast<String>()),
        ];
        final visited = <String>{};
        while (pending.isNotEmpty) {
          final name = pending.removeLast();
          if (!visited.add(name)) continue;
          pending.addAll(
            (manifests[name]?['dependencies'] as YamlMap?)?.keys
                    .cast<String>() ??
                const [],
          );
        }
        if (target.name == 'git_backend') {
          expect(
            visited.intersection({
              'adele_desktop',
              'flutter',
              'flutter_test',
              'git_desktop_tests',
            }),
            isEmpty,
            reason: 'All seven Git backend shards must run under plain Dart.',
          );
        }
        if (target.name == 'resource_inspector_consumer' ||
            target.name == 'workspace_demo_frontend') {
          expect(
            visited.intersection({
              'adele_desktop',
              'adele_toml_document',
              'adele_credential_store',
              'code_forge',
              'sqlite3',
            }),
            isEmpty,
            reason: '${target.name} must not require desktop native setup.',
          );
        }
        expect(
          target.nativeToml,
          visited.contains('adele_toml_document'),
          reason:
              '${target.name} native hooks include dev dependencies of the '
              'test package and production dependencies of its dependencies.',
        );
        if (visited.contains('adele_credential_store')) {
          expect(
            target.nativeCodeEditor ||
                target.nativeToml ||
                target.name == 'adele_credential_store',
            isTrue,
            reason:
                '${target.name} must receive the credential compiler in CI.',
          );
        }
      }
    });

    test('CI provisions native requirements without a live keyring', () {
      final workflow =
          loadYaml(File('.github/workflows/ci.yaml').readAsStringSync())
              as YamlMap;
      final jobs = workflow['jobs'] as YamlMap;
      final targetJob = jobs['test-target'] as YamlMap;
      final steps = targetJob['steps'] as YamlList;
      final compiler = steps.cast<YamlMap>().singleWhere(
        (step) => step['name'] == 'Install pinned native compiler',
      );
      expect(
        compiler['if'],
        r"${{ matrix.nativeCodeEditor || matrix.nativeToml || matrix.name == 'adele_credential_store' || matrix.name == 'adele_credential_store_native' }}",
      );
      expect(
        compiler['run'],
        'rustup toolchain install 1.93.0 --profile minimal '
        '--target x86_64-unknown-linux-gnu',
      );
      final clippy = steps.cast<YamlMap>().singleWhere(
        (step) => step['name'] == 'Install credential native linter',
      );
      expect(
        clippy['if'],
        r"${{ matrix.name == 'adele_credential_store_native' }}",
      );
      expect(clippy['run'], 'rustup component add clippy --toolchain 1.93.0');
      final source = File('.github/workflows/ci.yaml').readAsStringSync();
      for (final dependency in [
        'ADELE_CREDENTIAL_STORAGE_SMOKE',
        'credential_storage_smoke.dart',
        'gnome-keyring',
        'libsecret',
      ]) {
        expect(source, isNot(contains(dependency)));
      }
    });

    test('CI uses the preparation required by each consumer', () {
      final workflow =
          loadYaml(File('.github/workflows/ci.yaml').readAsStringSync())
              as YamlMap;
      final jobs = workflow['jobs'] as YamlMap;
      const cli = 'dart tools/adele.dart';
      Iterable<String> commands(String job) => (jobs[job]['steps'] as YamlList)
          .cast<YamlMap>()
          .map((step) => step['run'])
          .whereType<String>()
          .where((run) => run.contains(cli));

      expect(commands('test-target'), [
        '$cli resolve-workspace',
        contains(r'dart tools/adele.dart "${args[@]}"'),
      ]);
      expect(commands('analyze'), ['$cli resolve-workspace', '$cli analyze']);
      expect(commands('generated'), [
        '$cli bootstrap',
        '$cli generate --check',
      ]);
      expect(commands('build-linux'), [
        '$cli resolve-workspace',
        '$cli build linux --profile',
      ]);
    });

    test(
      'CI runs selected shards and propagates failures to the aggregate gate',
      () async {
        final workflow =
            loadYaml(File('.github/workflows/ci.yaml').readAsStringSync())
                as YamlMap;
        final jobs = workflow['jobs'] as YamlMap;
        final targetJob = jobs['test-target'] as YamlMap;
        expect(targetJob['name'], r'test / ${{ matrix.displayName }}');
        expect(targetJob['needs'], 'discover-test-targets');
        expect(targetJob['continue-on-error'], isNull);
        final strategy = targetJob['strategy'] as YamlMap;
        expect(strategy['fail-fast'], isFalse);
        expect(
          strategy['matrix'],
          r'${{ fromJSON(needs.discover-test-targets.outputs.matrix) }}',
        );
        final steps = (targetJob['steps'] as YamlList).cast<YamlMap>();
        expect(
          steps.singleWhere(
            (step) => step['name'] == 'Install Linux desktop dependencies',
          )['if'],
          r'${{ matrix.linuxDesktopDeps }}',
        );
        final pty = steps.singleWhere(
          (step) => step['name'] == 'Install Linux PTY test prerequisites',
        );
        expect(pty['if'], r'${{ matrix.linuxPtyDeps }}');
        expect(pty['run'], contains('apt-get install -y gcc libc6-dev'));
        final run = steps.singleWhere(
          (step) => step['name'] == 'Run test target',
        );
        expect(run['continue-on-error'], isNull);
        expect(run['env'], {
          'TEST_TARGET': r'${{ matrix.name }}',
          'TEST_SHARD': r'${{ matrix.shard }}',
        });
        // Exercise the actual discovery handoff, not just a reconstructed list.
        final discover = jobs['discover-test-targets'] as YamlMap;
        expect(discover['outputs'], {
          'matrix': r'${{ steps.test-plan.outputs.matrix }}',
        });
        final planStep = (discover['steps'] as YamlList)
            .cast<YamlMap>()
            .singleWhere((step) => step['id'] == 'test-plan');
        final directory = Directory.systemTemp.createTempSync(
          'adele-ci-matrix-',
        );
        addTearDown(() => directory.deleteSync(recursive: true));
        final output = File('${directory.path}/github-output');
        final discovery = await Process.run(
          'bash',
          ['-e', '-c', planStep['run'] as String],
          environment: {
            'GITHUB_OUTPUT': output.path,
            'PATH':
                '${File(Platform.resolvedExecutable).parent.path}:${Platform.environment['PATH']}',
          },
        );
        expect(discovery.exitCode, 0, reason: '${discovery.stderr}');
        final matrix = output.readAsLinesSync().single;
        expect(matrix, startsWith('matrix='));
        final plan =
            jsonDecode(matrix.substring('matrix='.length))
                as Map<String, Object?>;
        expect(plan, jsonDecode(testPlanJson()));
        final entries = (plan['include']! as List<Object?>)
            .cast<Map<String, Object?>>();
        for (final MapEntry(key: name, value: count) in ciShardCounts.entries) {
          expect(
            entries
                .where((entry) => entry['name'] == name)
                .map((entry) => entry['shard']),
            [for (var shard = 1; shard <= count; shard++) shard],
          );
        }
        // Execute each planned worker's workflow shell with a stand-in for Dart.
        for (final entry in [
          ...entries,
          for (final name in ciShardCounts.keys) {'name': name, 'shard': null},
        ]) {
          final name = entry['name']! as String;
          final shard = entry['shard']?.toString() ?? '';
          for (final exitCode in [0, 7]) {
            final result = await Process.run(
              'bash',
              [
                '-e',
                '-c',
                'dart() { printf "%s\\n" "\$@"; return $exitCode; }\n${run['run']}',
              ],
              environment: {'TEST_TARGET': name, 'TEST_SHARD': shard},
            );
            expect(result.exitCode, exitCode, reason: '$name shard $shard');
            expect((result.stdout as String).trim().split('\n'), [
              'tools/adele.dart',
              'test',
              '--target',
              name,
              '--ci',
              if (shard.isNotEmpty) ...['--shard', shard],
            ]);
          }
        }
        final gate = jobs['test'] as YamlMap;
        expect(gate['if'], 'always()');
        expect(gate['needs'], ['discover-test-targets', 'test-target']);
        final require = (gate['steps'] as YamlList).single as YamlMap;
        expect(require['env'], {
          'DISCOVERY_RESULT': r'${{ needs.discover-test-targets.result }}',
          'TEST_TARGET_RESULT': r'${{ needs.test-target.result }}',
        });
        for (final discovery in [
          'success',
          'failure',
          'cancelled',
          'skipped',
        ]) {
          for (final target in ['success', 'failure', 'cancelled', 'skipped']) {
            final result = await Process.run(
              'bash',
              ['-e', '-c', require['run'] as String],
              environment: {
                'DISCOVERY_RESULT': discovery,
                'TEST_TARGET_RESULT': target,
              },
            );
            expect(
              result.exitCode == 0,
              discovery == 'success' && target == 'success',
            );
          }
        }
      },
      skip: Platform.isWindows ? 'CI uses Bash on Linux.' : false,
    );
  });

  group('test file partitions', () {
    const interactionRoot = 'plugin_interactions_test';
    const agentRoot = '$interactionRoot/agent';
    const agentInteractions = [
      '$agentRoot/environment_read_agent_integration_test.dart',
      '$agentRoot/live/openai_source_coding_live_test.dart',
      '$agentRoot/live/openai_source_mutation_live_test.dart',
      '$agentRoot/live/openai_source_validation_live_test.dart',
      '$agentRoot/openai_provider_integration_test.dart',
      '$agentRoot/phase_iv_agent_integration_test.dart',
      '$agentRoot/support/resource_inspector_tool_executable_test.dart',
      '$agentRoot/support/source_read_evidence_test.dart',
    ];
    const review = 'prepared_diff_git_integration_test.dart';
    const durableReview = 'durable_review_draft_integration_test.dart';
    const feedback = 'durable_review_feedback_interaction_test.dart';
    const feedbackPath = '$interactionRoot/review/$feedback';
    const capture = 'command_output_capture_integration_test.dart';
    const reviewPath = '$interactionRoot/review/$review';
    const stockPortable =
        '$interactionRoot/review/prepared_portable_git_stock_integration_test.dart';
    const independentPortable =
        'test/prepared_portable_git_integration_test.dart';
    const capturePath = '$interactionRoot/execution/$capture';
    const policyChatPath =
        '$interactionRoot/execution/conservative_tool_policy_chat_interaction_test.dart';
    const remoteToolsPath =
        '$interactionRoot/execution/remote_model_tool_interaction_test.dart';
    const nativeToolsPath =
        '$interactionRoot/execution/native_model_tool_composition_interaction_test.dart';
    const residencyPath =
        '$interactionRoot/console/prepared_console_residency_interaction_test.dart';
    const browser = 'openai_model_browser_interaction_test.dart';
    const browserPath = '$interactionRoot/configuration/$browser';
    const configuredChatGpt =
        'configured_chatgpt_execution_interaction_test.dart';
    const configuredChatGptPath =
        '$interactionRoot/execution/$configuredChatGpt';
    const selectors = 'model_preset_selector_interaction_test.dart';
    const selectorsPath = '$interactionRoot/configuration/$selectors';
    const retry = 'durable_chat_openai_retry_interaction_test.dart';
    const retryPath = '$interactionRoot/execution/$retry';
    const evaluator = 'session_evaluator_integration_test.dart';
    const evidence = 'session_evaluator_interaction_test.dart';
    const evidencePath = '$interactionRoot/evidence/$evidence';
    const workbench = 'normal_product_workbench_interaction_test.dart';
    const workbenchPath = '$interactionRoot/workbench/$workbench';
    const frontendActivation = 'prepared_frontend_activation_test.dart';
    late Directory fixture;
    setUp(() {
      fixture = Directory.systemTemp.createTempSync('adele-shards-');
      Directory('${fixture.path}/test').createSync();
    });
    tearDown(() => fixture.deleteSync(recursive: true));

    void addFile(String path) {
      final file = File('${fixture.path}/$path');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('');
    }

    List<String> checkoutSuites(String package, String testDirectory) =>
        Directory('$package/$testDirectory')
            .listSync(recursive: true, followLinks: false)
            .where(
              (entry) =>
                  entry.path.endsWith('_test.dart') &&
                  FileSystemEntity.isFileSync(entry.path),
            )
            .map(
              (entry) => entry.path
                  .replaceAll(Platform.pathSeparator, '/')
                  .substring('$package/'.length),
            )
            .toList();

    List<List<String>> shardsFor(TestTarget target, Directory package) =>
        partitionTestFiles(
          package,
          target.ciShards,
          testDirectory: target.testDirectory,
          costs: target.ciTestFileCosts,
        );

    test(
      'complete, disjoint, ordered and stable across discovery and additions',
      () {
        final expected = [
          for (var index = 0; index < 20; index++)
            'test/nested path/file_${index}_test.dart',
          'test/root_test.dart',
        ]..sort();
        for (final path in expected.reversed) {
          addFile(path);
        }
        addFile('test/helper.dart');
        addFile('test/fixtures/source.dart');
        addFile('tool/outside_test.dart');
        Directory('${fixture.path}/test/directory_test.dart').createSync();
        final shards = partitionTestFiles(fixture, 4);
        final flattened = shards.expand((files) => files).toList();
        expect(flattened.toSet(), hasLength(expected.length));
        expect(flattened, unorderedEquals(expected));
        for (final files in shards) {
          expect(files, isNotEmpty);
          expect(files, [...files]..sort());
        }
        expect(partitionTestFiles(fixture, 4), shards);
        // Recreate in another order and absolute location, with the same paths.
        final copy = Directory.systemTemp.createTempSync('adele-shards-copy-');
        addTearDown(() => copy.deleteSync(recursive: true));
        for (final path in expected) {
          final file = File('${copy.path}/$path');
          file.parent.createSync(recursive: true);
          file.writeAsStringSync('');
        }
        expect(partitionTestFiles(copy, 4), shards);
        const added = 'test/new/deep/automatic_test.dart';
        addFile(added);
        final updated = partitionTestFiles(fixture, 4);
        expect(
          updated.expand((files) => files).where((path) => path == added),
          hasLength(1),
        );
        for (var index = 0; index < shards.length; index++) {
          expect(updated[index].where((path) => path != added), shards[index]);
        }
      },
    );

    test('alternate discovery includes only suites under its own root', () {
      const root = 'alternate/suites';
      const first = '$root/nested path/a_test.dart';
      const second = '$root/z_test.dart';
      addFile(second);
      addFile('$root/nested path/helper.dart');
      addFile('alternate/other_test.dart');
      addFile('test/unrelated_test.dart');
      addFile(first);
      final discovered = discoverTestFiles(fixture, testDirectory: root);
      expect(discovered, [first, second]);
      expect(
        partitionTestFiles(fixture, 1, testDirectory: root).single,
        discovered,
      );
      expect(partitionTestFiles(fixture, 1).single, [
        'test/unrelated_test.dart',
      ]);
      expect(
        partitionTestFiles(fixture, 2, testDirectory: root, costs: {second: 3}),
        [
          [second],
          [first],
        ],
      );
    });

    test('interaction shards pick up a new nested suite at default cost', () {
      final target = lookupTestTarget('adele_plugin_interactions');
      addFile(reviewPath);
      addFile(workbenchPath);
      addFile(capturePath);
      addFile('test/unrelated_test.dart');
      expect(shardsFor(target, fixture), [
        [reviewPath],
        [workbenchPath],
        [capturePath],
      ]);

      const added = '$interactionRoot/new/nested/unhinted_test.dart';
      addFile(added);
      expect(shardsFor(target, fixture), [
        [reviewPath],
        [workbenchPath],
        [capturePath, added],
      ]);
    });

    test('only an explicit, audited selection can waive a native editor', () {
      final target = lookupTestTarget('adele_plugin_interactions');
      const exempt = [
        ...agentInteractions,
        browserPath,
        selectorsPath,
        residencyPath,
        evidencePath,
        capturePath,
        configuredChatGptPath,
        policyChatPath,
        retryPath,
        nativeToolsPath,
        remoteToolsPath,
        feedbackPath,
        stockPortable,
        '$interactionRoot/inspection/tool_inspection_interaction_test.dart',
        '$interactionRoot/project/durable_project_git_interaction_test.dart',
        '$interactionRoot/startup/git_openai_startup_interaction_test.dart',
      ];
      expect(target.nativeCodeEditorExemptFiles, unorderedEquals(exempt));
      expect(target.requiresNativeCodeEditor(exempt), isFalse);
      expect(target.requiresNativeCodeEditor(null), isTrue);
      expect(target.requiresNativeCodeEditor([]), isTrue);
      for (final (audited, directory) in [
        (feedbackPath, '$interactionRoot/review'),
        (residencyPath, '$interactionRoot/console'),
        (policyChatPath, '$interactionRoot/execution'),
        (nativeToolsPath, '$interactionRoot/execution'),
        (remoteToolsPath, '$interactionRoot/execution'),
      ]) {
        expect(target.requiresNativeCodeEditor([audited]), isFalse);
        for (final unaudited in [directory, '$directory/new_test.dart']) {
          expect(target.requiresNativeCodeEditor([unaudited]), isTrue);
          expect(target.requiresNativeCodeEditor([audited, unaudited]), isTrue);
        }
      }
      expect(target.requiresNativeCodeEditor([agentRoot]), isTrue);
      expect(
        target.requiresNativeCodeEditor(['$agentRoot/new_test.dart']),
        isTrue,
      );
      for (final nativeSuite in [reviewPath, workbenchPath]) {
        expect(target.requiresNativeCodeEditor([nativeSuite]), isTrue);
        expect(
          target.requiresNativeCodeEditor([...exempt, nativeSuite]),
          isTrue,
        );
      }
      for (final other in testTargets.where((t) => t != target)) {
        expect(other.nativeCodeEditorExemptFiles, isEmpty);
        expect(other.requiresNativeCodeEditor(exempt), other.nativeCodeEditor);
      }
    });

    test(
      'matches Flutter file-link but not directory-link discovery',
      () {
        addFile('test/normal_test.dart');
        addFile('support/linked.dart');
        addFile('support/directory/hidden_test.dart');
        Link(
          '${fixture.path}/test/link_test.dart',
        ).createSync('${fixture.path}/support/linked.dart');
        Link(
          '${fixture.path}/test/linked_directory',
        ).createSync('${fixture.path}/support/directory');
        Link(
          '${fixture.path}/test/broken_test.dart',
        ).createSync('${fixture.path}/missing.dart');
        final discovered = discoverTestFiles(fixture);
        expect(discovered, ['test/link_test.dart', 'test/normal_test.dart']);
        expect(partitionTestFiles(fixture, 1).single, discovered);
      },
      skip: Platform.isWindows
          ? 'Symlink creation requires Windows privileges.'
          : false,
    );

    test('cost-aware LPT resolves file and load ties deterministically', () {
      const costs = {
        'test/z_test.dart': 6,
        'test/b_test.dart': 4,
        'test/a_test.dart': 4,
        'test/c_test.dart': 2,
        'test/not_discovered_test.dart': 100,
      };
      final paths = [
        'test/z_test.dart',
        'test/b_test.dart',
        'test/a_test.dart',
        'test/c_test.dart',
        'test/nested/d_test.dart',
        'test/nested/e_test.dart',
      ];
      for (final path in paths) {
        addFile(path);
      }
      addFile('test/support/review_support.dart');
      addFile('tool/outside_test.dart');
      Directory('${fixture.path}/test/directory_test.dart').createSync();
      final shards = partitionTestFiles(fixture, 3, costs: costs);
      expect(shards, [
        ['test/z_test.dart'],
        ['test/a_test.dart', 'test/c_test.dart'],
        [
          'test/b_test.dart',
          'test/nested/d_test.dart',
          'test/nested/e_test.dart',
        ],
      ]);
      final selected = shards.expand((files) => files).toList();
      expect(selected, unorderedEquals(paths));
      expect(selected.toSet(), hasLength(paths.length));
      expect(shards, everyElement(isNotEmpty));

      // Neither discovery order, absolute checkout path nor map order is policy.
      final copy = Directory.systemTemp.createTempSync('adele-cost-shards-');
      addTearDown(() => copy.deleteSync(recursive: true));
      for (final path in paths.reversed) {
        final file = File('${copy.path}/$path');
        file.parent.createSync(recursive: true);
        file.writeAsStringSync('');
      }
      expect(
        partitionTestFiles(
          copy,
          3,
          costs: Map.fromEntries(costs.entries.toList().reversed),
        ),
        shards,
      );
      const added = 'test/new/deep/automatic_test.dart';
      addFile(added);
      expect(partitionTestFiles(fixture, 3, costs: costs), [
        ['test/z_test.dart', added],
        ['test/a_test.dart', 'test/c_test.dart'],
        [
          'test/b_test.dart',
          'test/nested/d_test.dart',
          'test/nested/e_test.dart',
        ],
      ]);
    });

    test('empty cost hints use cost 1 rather than hash assignment', () {
      for (final path in ['d', 'b', 'c', 'a']) {
        addFile('test/${path}_test.dart');
      }
      expect(partitionTestFiles(fixture, 3, costs: {}), [
        ['test/a_test.dart', 'test/d_test.dart'],
        ['test/b_test.dart'],
        ['test/c_test.dart'],
      ]);
    });

    test(
      'rejects invalid counts, missing discovery roots and empty shards',
      () {
        for (final costs in [null, <String, int>{}]) {
          expect(
            () => partitionTestFiles(fixture, 0, costs: costs),
            throwsArgumentError,
          );
          expect(
            () => partitionTestFiles(fixture, -1, costs: costs),
            throwsArgumentError,
          );
          expect(
            () => partitionTestFiles(
              Directory('${fixture.path}/missing'),
              4,
              costs: costs,
            ),
            throwsA(isA<FileSystemException>()),
          );
          expect(
            () => partitionTestFiles(fixture, 4, costs: costs),
            throwsStateError,
          );
        }
        addFile('test/only_test.dart');
        for (final costs in [null, <String, int>{}]) {
          expect(
            () => partitionTestFiles(fixture, 4, costs: costs),
            throwsStateError,
          );
        }
        for (final cost in [0, -1]) {
          expect(
            () => partitionTestFiles(
              fixture,
              1,
              costs: {'test/only_test.dart': cost},
            ),
            throwsArgumentError,
          );
        }
        for (final name in ciShardCounts.keys) {
          expect(
            () => lookupTestTarget(name).argumentsFor(ci: true, testFiles: []),
            throwsArgumentError,
          );
        }
      },
    );

    for (final name in ciShardCounts.keys) {
      test('CLI refuses an empty $name shard before preparation', () async {
        final target = lookupTestTarget(name);
        Directory(
          '${fixture.path}/${target.path}/${target.testDirectory}',
        ).createSync(recursive: true);
        final result = await Process.run(Platform.resolvedExecutable, [
          File('tools/adele.dart').absolute.path,
          'test',
          '--target=$name',
          '--ci',
          '--shard=1',
        ], workingDirectory: fixture.path);
        expect(result.exitCode, 1);
        expect(
          result.stderr,
          contains('Test shard 1/${target.ciShards} is empty'),
        );
        expect(result.stdout, isEmpty);
        expect(Directory('${fixture.path}/.adele').existsSync(), isFalse);
      });
    }

    for (final (category, name, root, unrelated) in [
      (
        'interactions',
        'adele_plugin_interactions',
        'app/$interactionRoot',
        'app/test/unrelated_test.dart',
      ),
      ('tools', 'adele_tools', 'test/tools', 'test/unrelated_test.dart'),
    ]) {
      for (final (kind, options) in [
        ('missing', <String>[]),
        ('empty', ['--ci']),
        ('missing shard root', ['--ci', '--shard=1']),
        ('too few suites', ['--ci', '--shard=2']),
      ]) {
        test(
          'CLI refuses $kind $category discovery before preparation',
          () async {
            addFile(unrelated);
            if (kind == 'empty') {
              addFile('$root/nested/helper.dart');
            } else if (kind == 'too few suites') {
              addFile('$root/review/$review');
            }
            final result = await Process.run(Platform.resolvedExecutable, [
              File('tools/adele.dart').absolute.path,
              'test',
              '--target=$name',
              ...options,
            ], workingDirectory: fixture.path);
            expect(result.exitCode, 1);
            expect(
              result.stderr.toString().replaceAll(Platform.pathSeparator, '/'),
              contains(root),
            );
            expect(result.stdout, isNot(contains('START test:')));
            expect(Directory('${fixture.path}/.adele').existsSync(), isFalse);
            expect(
              Directory('${fixture.path}/.dart_tool').existsSync(),
              isFalse,
            );
          },
        );
      }
    }

    test('host integration suites are discovered once by their owners', () {
      const desktopExamples = [
        'test/development_resource_inspector_eval_test.dart',
        'test/development_workspace_demo_eval_test.dart',
      ];
      const owners = {
        'adele_desktop': [
          'test/core/conservative_tool_policy_integration_test.dart',
          'test/core/model_tool_host_test.dart',
          'test/core/orchestration_host_test.dart',
          'test/core/prepared_chatgpt_authentication_test.dart',
          'test/core/remote_inference_context_integration_test.dart',
          'test/core/remote_model_tool_integration_test.dart',
          'test/core/remote_model_tool_host_test.dart',
          'test/core/remote_tool_authorization_integration_test.dart',
          'test/core/tool_authorization_policy_composer_test.dart',
          ...desktopExamples,
          'test/core/remote_run_model_preference_integration_test.dart',
          'test/project_opening_test.dart',
          'test/task_creation_test.dart',
        ],
        'agents_md_plugin': [
          'test/agents_md_instructions_test.dart',
          'test/agents_md_plugin_test.dart',
        ],
        'agents_md_backend': [
          'test/agents_md_backend_test.dart',
          'test/remote_agents_md_integration_test.dart',
        ],
        'chat_strategy_backend': [
          'test/chat_durable_state_test.dart',
          'test/chat_feedback_test.dart',
          'test/chat_historical_projection_test.dart',
          'test/chat_remote_backend_test.dart',
          'test/chat_session_state_test.dart',
          'test/chat_strategy_plugin_test.dart',
          'test/hosted_chat_batch_test.dart',
          'test/hosted_chat_continuation_test.dart',
        ],
        'chat_strategy_frontend': <String>[],
        'filesystem_tools_backend': [
          'test/filesystem_tools_backend_test.dart',
          'test/filesystem_tools_entrypoint_test.dart',
          'test/native_filesystem_tool_host_test.dart',
        ],
        'local_directory_project_frontend': [
          'test/desktop/prepared_local_directory_project_test.dart',
          'test/local_directory_project_frontend_test.dart',
        ],
        'openai_model_provider_backend': [
          'test/openai_authentication_controls_test.dart',
          'test/openai_configuration_context_integration_test.dart',
          'test/openai_model_provider_backend_test.dart',
          'test/openai_record_startup_test.dart',
          'test/stock_openai_activation_test.dart',
        ],
        'openai_contract': [
          'test/openai_contract_test.dart',
          'test/chatgpt_authentication_test.dart',
        ],
        'openai_frontend': [
          'test/authentication_status_eval_test.dart',
          'test/desktop/prepared_chatgpt_settings_test.dart',
          'test/openai_activity_frontend_eval_test.dart',
        ],
        'resource_inspector_consumer': [
          'test/resource_inspector_consumer_test.dart',
        ],
        'resource_inspector_contract': [
          'test/resource_inspector_capability_integration_test.dart',
        ],
        'search_tools_backend': [
          'test/native_search_tool_effects_test.dart',
          'test/remote_search_integration_test.dart',
          'test/search_tools_backend_test.dart',
          'test/search_tools_entrypoint_test.dart',
        ],
        'command_tools_backend': [
          'test/native_command_tool_effects_test.dart',
          'test/remote_command_host_integration_test.dart',
          'test/command_tools_backend_test.dart',
          'test/command_tools_entrypoint_test.dart',
        ],
        'command_tools_frontend': [
          'test/desktop/remote_command_output_search_test.dart',
        ],
        'conservative_tool_policy_backend': [
          'test/conservative_tool_policy_backend_test.dart',
          'test/prepared_conservative_tool_policy_integration_test.dart',
        ],
        'task_browser_frontend': [
          'test/desktop/prepared_task_browser_creation_test.dart',
          'test/task_browser_frontend_test.dart',
        ],
        'workspace_demo_backend': [
          'test/backend_host_integration_test.dart',
          'test/filesystem_service_test.dart',
          'test/wire_dispatcher_test.dart',
        ],
        'workspace_demo_contract': [
          'test/generated_client_test.dart',
          'test/workspace_demo_contract_test.dart',
        ],
        'workspace_demo_frontend': [
          'test/desktop/workspace_demo_eval_test.dart',
        ],
        'adele_plugin_interactions': [
          policyChatPath,
          nativeToolsPath,
          remoteToolsPath,
        ],
      };
      final suiteNames = {
        'model_tool_effects_test.dart', // Removed, not a forwarding suite.
        for (final paths in owners.values)
          for (final path in paths) path.split('/').last,
      };
      for (final MapEntry(key: owner, value: expected) in owners.entries) {
        final target = lookupTestTarget(owner);
        final files = target.ciShards == 1
            ? checkoutSuites(target.path, target.testDirectory)
            : shardsFor(target, Directory(target.path)).expand((s) => s);
        expect(
          files.where((path) => suiteNames.contains(path.split('/').last)),
          unorderedEquals(expected),
          reason: owner,
        );
        if (owner == 'adele_desktop') {
          for (final path in desktopExamples) {
            expect(target.ciTestFileCosts![path], isNull, reason: path);
          }
          for (final fixture in [
            'test/support/project_opening_fixture',
            'test/support/task_creation_fixture',
            'test/support/workspace_demo_eval_fixture',
          ]) {
            final library = File('${target.path}/$fixture.dart');
            expect(library.existsSync(), isTrue, reason: library.path);
            expect(files.where((path) => path.startsWith(fixture)), isEmpty);
          }
          expect(
            files.where(
              (p) =>
                  p.startsWith('test/support/remote_') ||
                  p.startsWith('test/support/conservative_tool_policy_') ||
                  p.startsWith('test/support/hosted_chat_') ||
                  p.startsWith('test/support/model_tool_host_') ||
                  p.startsWith('test/support/native_tool_effects'),
            ),
            isEmpty,
          );
        }
      }
    });

    test('app, hosted Git and Diff discover suites under their own roots', () {
      final desktop = lookupTestTarget('adele_desktop');
      final interactions = lookupTestTarget('adele_plugin_interactions');
      final core = shardsFor(desktop, Directory(desktop.path)).expand((s) => s);
      final package = Directory(interactions.path);
      final shards = shardsFor(interactions, package);
      final plugin = shards.expand((files) => files);
      expect(core, unorderedEquals(checkoutSuites('app', 'test')));
      expect(plugin, unorderedEquals(checkoutSuites('app', interactionRoot)));
      expect(core.toSet().intersection(plugin.toSet()), isEmpty);
      expect(shards, hasLength(3));
      expect(shards, everyElement(isNotEmpty));
      expect(shardsFor(interactions, package), shards);
      final costs = interactions.ciTestFileCosts!;
      expect(plugin, containsAll(costs.keys));
      expect(plugin, containsAll(interactions.nativeCodeEditorExemptFiles));
      List<String> hostedConsoleSuites(String name) {
        final target = lookupTestTarget(name);
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.nativeToml, isTrue);
        expect(target.nativeCodeEditor, isFalse);
        expect(target.linuxPtyDeps, isFalse);
        expect(target.linuxDesktopDeps, isFalse);
        return checkoutSuites(target.path, target.testDirectory);
      }

      final consoleSuites = [
        (core, ['test/prepared_console_host_test.dart']),
        (plugin, [residencyPath, capturePath, workbenchPath]),
        (
          hostedConsoleSuites('command_tools_frontend'),
          [
            'test/desktop/prepared_command_output_host_test.dart',
            'test/command_output_frontend_eval_test.dart',
            'test/command_tools_inspection_frontend_eval_test.dart',
          ],
        ),
        (
          hostedConsoleSuites('terminal_frontend'),
          [
            'test/desktop/prepared_terminal_host_test.dart',
            'test/terminal_frontend_test.dart',
          ],
        ),
      ];
      final consoleNames = {
        for (final (_, expected) in consoleSuites)
          for (final path in expected) path.split('/').last,
      };
      for (final (files, expected) in consoleSuites) {
        expect(
          files.where((path) => consoleNames.contains(path.split('/').last)),
          unorderedEquals(expected),
        );
      }
      const adapters =
          'test/development/agent/agent_capability_adapters_test.dart';
      final developmentAgentNames = {
        for (final path in [...agentInteractions, adapters])
          path.split('/').last,
      };
      for (final (files, expected) in [
        (core, [adapters]),
        (plugin, agentInteractions),
      ]) {
        expect(
          files.where(
            (path) => developmentAgentNames.contains(path.split('/').last),
          ),
          unorderedEquals(expected),
        );
      }
      final evaluatorFrontend = lookupTestTarget('session_evaluator_frontend');
      expect(evaluatorFrontend.argumentsFor(ci: true), ['test']);
      for (final (files, expected) in [
        (core, <String>[]),
        (plugin, [evidencePath, capturePath]),
        (
          checkoutSuites(
            evaluatorFrontend.path,
            evaluatorFrontend.testDirectory,
          ),
          [
            'test/desktop/$evaluator',
            'test/session_evaluator_frontend_eval_test.dart',
          ],
        ),
      ]) {
        const suites = {
          evaluator,
          evidence,
          capture,
          'session_evaluator_frontend_eval_test.dart',
        };
        expect(
          files.where((path) => suites.contains(path.split('/').last)),
          unorderedEquals(expected),
        );
      }
      const durableChat = 'durable_chat_session_integration_test.dart';
      const draftNavigation = 'chat_draft_navigation_integration_test.dart';
      const chatFrontend = 'chat_frontend_eval_test.dart';
      const chatAndReviewSuites = {
        durableChat,
        draftNavigation,
        chatFrontend,
        retry,
        durableReview,
        feedback,
      };
      final chat = lookupTestTarget('chat_strategy_frontend');
      final diff = lookupTestTarget('diff_viewer_frontend');
      final diffFiles = checkoutSuites(diff.path, diff.testDirectory);
      expect(File('app/test/core/$durableReview').existsSync(), isFalse);
      for (final (files, expected) in [
        (core, <String>[]),
        (plugin, [feedbackPath, retryPath]),
        (diffFiles, ['test/desktop/$durableReview']),
        (
          checkoutSuites(chat.path, chat.testDirectory),
          [
            'test/desktop/$durableChat',
            'test/desktop/$draftNavigation',
            'test/$chatFrontend',
          ],
        ),
      ]) {
        expect(
          files.where(
            (path) => chatAndReviewSuites.contains(path.split('/').last),
          ),
          unorderedEquals(expected),
        );
      }
      const startupRecords = 'openai_record_startup_integration_test.dart';
      const provider = 'openai_record_provider_integration_test.dart';
      const openaiSuites = {
        startupRecords,
        provider,
        browser,
        configuredChatGpt,
      };
      final openai = lookupTestTarget('openai_frontend');
      for (final (files, expected) in [
        (core, ['test/core/$startupRecords']),
        (plugin, [browserPath, configuredChatGptPath]),
        (
          checkoutSuites(openai.path, openai.testDirectory),
          ['test/desktop/$provider'],
        ),
      ]) {
        expect(
          files.where((path) => openaiSuites.contains(path.split('/').last)),
          unorderedEquals(expected),
        );
      }
      const agentCatalog = 'agent_catalog_integration_test.dart';
      const agentSelection = 'agent_selection_integration_test.dart';
      const agentSelector = 'agent_selector_eval_test.dart';
      const agentSuites = {agentCatalog, agentSelection, agentSelector};
      final agent = lookupTestTarget('agent_configuration_frontend');
      for (final (files, expected) in [
        (core, <String>[]),
        (plugin, <String>[]),
        (
          checkoutSuites(agent.path, agent.testDirectory),
          [
            'test/desktop/$agentCatalog',
            'test/desktop/$agentSelection',
            'test/$agentSelector',
          ],
        ),
      ]) {
        expect(
          files.where((path) => agentSuites.contains(path.split('/').last)),
          unorderedEquals(expected),
        );
      }
      const preset = 'model_preset_integration_test.dart';
      final model = lookupTestTarget('model_configuration_frontend');
      for (final (files, expected) in [
        (core, <String>[]),
        (plugin, [selectorsPath]),
        (
          checkoutSuites(model.path, model.testDirectory),
          ['test/desktop/$preset'],
        ),
      ]) {
        expect(
          files.where(
            (path) => path.endsWith('/$preset') || path.endsWith('/$selectors'),
          ),
          expected,
        );
      }
      expect(plugin, contains(stockPortable));
      expect(core, contains(independentPortable));
      expect(
        core,
        contains(
          'test/prepared_environment_buffered_process_integration_test.dart',
        ),
      );
      const gitService =
          'test/prepared_portable_git_service_integration_test.dart';
      const sourceGuard = 'test/portable_git_source_boundary_test.dart';
      const hostedGitSuites = {
        'git_task_anchor_store_test.dart',
        'prepared_git_buffered_process_integration_test.dart',
        'prepared_search_integration_test.dart',
      };
      final hosted = lookupTestTarget('git_desktop_tests');
      final hostedFiles = checkoutSuites(hosted.path, hosted.testDirectory);
      expect(
        hostedFiles,
        containsAll([
          gitService,
          sourceGuard,
          for (final suite in hostedGitSuites) 'test/$suite',
        ]),
      );
      final backend = lookupTestTarget('git_backend');
      final backendFiles = checkoutSuites(backend.path, backend.testDirectory);
      expect(
        [
          ...core,
          ...plugin,
          ...backendFiles,
        ].where((path) => hostedGitSuites.contains(path.split('/').last)),
        isEmpty,
      );
      const publication = 'durable_task_git_integration_test.dart';
      const comparison = 'durable_task_git_comparison_test.dart';
      const restart = 'durable_project_git_interaction_test.dart';
      const normalTask = 'normal_task_git_integration_test.dart';
      const startup = 'git_openai_startup_interaction_test.dart';
      const splitSuites = {
        publication,
        comparison,
        restart,
        normalTask,
        startup,
      };
      for (final (files, expected) in [
        (core, ['test/core/$publication', 'test/core/$normalTask']),
        (hostedFiles, ['test/$comparison', 'test/$normalTask']),
        (
          plugin,
          [
            '$interactionRoot/project/$restart',
            '$interactionRoot/startup/$startup',
          ],
        ),
        (backendFiles, <String>[]),
      ]) {
        expect(
          files.where((path) => splitSuites.contains(path.split('/').last)),
          unorderedEquals(expected),
        );
      }
      expect(core, isNot(contains(gitService)));
      expect(costs[stockPortable], 8);
      expect(desktop.ciTestFileCosts![independentPortable], 4);
      expect(costs[reviewPath], 25);
      expect(costs[capturePath], 7);
      expect(costs[evidencePath], 3);
      expect(costs[retryPath], 2);
      expect(costs[workbenchPath], 16);
      expect(
        shards.singleWhere((s) => s.contains(reviewPath)),
        isNot(contains(capturePath)),
      );
      for (final files in shards) {
        expect(
          interactions.requiresNativeCodeEditor(files),
          !files.every(interactions.nativeCodeEditorExemptFiles.contains),
        );
        expect(interactions.argumentsFor(ci: true, testFiles: files), [
          'test',
          '--concurrency',
          '1',
          ...files,
        ]);
      }
      expect(core, isNot(contains('test/$review')));
      // No explicit paths: Flutter recursively discovers the default test root.
      expect(chat.argumentsFor(ci: true), ['test']);
      expect(diff.argumentsFor(ci: true), ['test']);
      expect(
        diffFiles,
        containsAll([
          'test/desktop/change_source_absent_test.dart',
          'test/diff_viewer_frontend_test.dart',
          sourceGuard,
        ]),
      );
      expect(core, isNot(contains('test/core/$capture')));
      expect(core, contains('test/tool_inspection_frontend_eval_test.dart'));
      const inspection =
          '$interactionRoot/inspection/tool_inspection_interaction_test.dart';
      expect(plugin, contains(inspection));
      expect(costs[inspection], isNull);
      for (final (files, owned) in [
        (core, 'test/$frontendActivation'),
        (plugin, workbenchPath),
      ]) {
        expect(
          files.where(
            (path) => {
              frontendActivation,
              workbench,
              'normal_chatgpt_run_integration_test.dart',
              'normal_product_availability_interaction_test.dart',
            }.contains(path.split('/').last),
          ),
          [owned],
        );
      }
      expect(core, containsAll(desktop.ciTestFileCosts!.keys));
    });

    test(
      'desktop checkout shards separate the largest suites with unchanged argv',
      () {
        final target = lookupTestTarget('adele_desktop');
        final costs = target.ciTestFileCosts!;
        final shards = partitionTestFiles(
          Directory(target.path),
          target.ciShards,
          costs: costs,
        );
        expect(shards, hasLength(4));
        expect(shards, everyElement(isNotEmpty));
        expect(
          partitionTestFiles(
            Directory(target.path),
            target.ciShards,
            costs: costs,
          ),
          shards,
        );
        final weights = [
          for (final path in checkoutSuites(target.path, target.testDirectory))
            costs[path] ?? 1,
        ]..sort((a, b) => b.compareTo(a));
        expect(
          shards.map((files) => costs[files.first] ?? 1),
          weights.take(target.ciShards),
        );
        for (final files in shards) {
          expect(target.argumentsFor(ci: true, testFiles: files), [
            'test',
            '--concurrency',
            '1',
            ...files,
          ]);
        }
      },
    );

    test(
      'tools checkout shards cover every suite once using its cost hints',
      () {
        final target = lookupTestTarget('adele_tools');
        final expected = checkoutSuites(Directory.current.path, 'test/tools');
        final costs = target.ciTestFileCosts!;
        expect(expected, containsAll(costs.keys));
        final shards = shardsFor(target, Directory.current);
        expect(shards, hasLength(2));
        expect(shards, everyElement(isNotEmpty));
        expect(shards.expand((files) => files), unorderedEquals(expected));
        expect(shardsFor(target, Directory.current), shards);
        final weights = [for (final path in expected) costs[path] ?? 1]
          ..sort((a, b) => b.compareTo(a));
        expect(shards.map((files) => costs[files.first] ?? 1), weights.take(2));
      },
    );

    test('Git checkout shards cover all suites once with unchanged argv', () {
      final target = lookupTestTarget('git_backend');
      expect(target.executable, 'dart');
      final shards = partitionTestFiles(
        Directory(target.path),
        target.ciShards,
        costs: target.ciTestFileCosts,
      );
      final expected = checkoutSuites(target.path, 'test');
      final selected = shards.expand((files) => files).toList();
      expect(shards, hasLength(7));
      expect(shards, everyElement(isNotEmpty));
      expect(selected, unorderedEquals(expected));
      expect(selected.toSet(), hasLength(expected.length));
      expect(
        partitionTestFiles(
          Directory(target.path),
          target.ciShards,
          costs: target.ciTestFileCosts,
        ),
        shards,
      );
      for (final files in shards) {
        expect(target.argumentsFor(ci: true, testFiles: files), [
          'test',
          '--timeout',
          '4m',
          '--concurrency',
          '1',
          ...files,
        ]);
      }
      expect(target.argumentsFor(), ['test', '--timeout', '4m']);
      expect(target.argumentsFor(ci: true), [
        'test',
        '--timeout',
        '4m',
        '--concurrency',
        '1',
      ]);
      expect(target.ciTestConcurrency, 1);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.nativeCodeEditor, isFalse);
      expect(target.nativeToml, isFalse);
    });

    test(
      'selected file argv and test process failures reach the runner summary',
      () async {
        final script = File('${fixture.path}/failing_runner.dart')
          ..writeAsStringSync(
            "import 'dart:io';\nvoid main(List<String> args) { stdout.write(args.join('\\n')); exitCode = 7; }\n",
          );
        final target = TestTarget(
          name: 'adele_desktop (1/4)',
          path: fixture.path,
          executable: Platform.resolvedExecutable,
          arguments: [script.path, 'test'],
          ciTestConcurrency: 1,
        );
        const files = ['test/nested path/a_test.dart', 'test/b_test.dart'];
        final summary = await runTestTargets(
          targets: [target],
          jobs: 1,
          execute: (target) async {
            final process = await Process.run(
              target.executable,
              target.argumentsFor(ci: true, testFiles: files),
              workingDirectory: target.path,
            );
            expect((process.stdout as String).split('\n'), [
              'test',
              '--concurrency',
              '1',
              ...files,
            ]);
            return process.exitCode;
          },
        );
        expect(summary.succeeded, isFalse);
        expect(summary.failures.single.exitCode, 7);
        expect(summary.failures.single.target.name, 'adele_desktop (1/4)');
        final source = File('tools/adele.dart').readAsStringSync();
        expect(
          source,
          contains(
            'return summary.succeeded ? 0 : summary.failures.first.exitCode;',
          ),
        );
      },
    );
  });

  group('target lookup', () {
    test('integration host dependencies stay development-only', () {
      const preparedHost = ['plugin_builder', 'plugin_runtime'];
      for (final (targetName, production, testOnly) in [
        (
          'agents_md_backend',
          [
            'adele_contract',
            'adele_environment',
            'adele_orchestration',
            'adele_plugin_backend_support',
            'agents_md_plugin',
          ],
          [
            'adele_capabilities',
            'adele_plugin_api',
            'adele_product',
            ...preparedHost,
          ],
        ),
        (
          'chat_strategy_backend',
          [
            'adele_contract',
            'adele_orchestration',
            'adele_plugin_api',
            'adele_plugin_backend_support',
            'adele_project_storage',
            'chat_strategy_contract',
          ],
          [
            'adele_capabilities',
            'adele_environment',
            'adele_product',
            'agent_kernel',
            'sqlite3',
          ],
        ),
        (
          'conservative_tool_policy_backend',
          [
            'adele_contract',
            'adele_orchestration',
            'adele_plugin_backend_support',
          ],
          [
            'adele_capabilities',
            'adele_environment',
            'adele_model_provider',
            'adele_plugin_api',
            'adele_settings',
            'agent_kernel',
            'chat_strategy_backend',
            ...preparedHost,
          ],
        ),
        (
          'filesystem_tools_backend',
          [
            'adele_contract',
            'adele_environment',
            'adele_model_tool',
            'adele_plugin_backend_support',
            'adele_product',
            'filesystem_tools_plugin',
          ],
          [
            'adele_capabilities',
            'adele_plugin_api',
            'agent_kernel',
            'chat_strategy_backend',
          ],
        ),
        (
          'search_tools_backend',
          [
            'adele_contract',
            'adele_environment',
            'adele_model_tool',
            'adele_plugin_backend_support',
            'adele_product',
            'search_tools_plugin',
          ],
          [
            'adele_capabilities',
            'adele_plugin_api',
            'agent_kernel',
            'chat_strategy_backend',
            ...preparedHost,
          ],
        ),
        (
          'command_tools_backend',
          [
            'adele_contract',
            'adele_environment',
            'adele_model_tool',
            'adele_plugin_backend_support',
            'adele_product',
            'adele_project_storage',
            'command_tools_contract',
            'command_tools_plugin',
          ],
          [
            'adele_capabilities',
            'adele_plugin_api',
            'agent_kernel',
            'chat_strategy_backend',
            'sqlite3',
            ...preparedHost,
          ],
        ),
        (
          'command_tools_frontend',
          ['adele_ui', 'command_tools_contract', 'flutter'],
          [
            'adele_model_provider',
            'agent_kernel',
            'chat_strategy_backend',
            'flutter_test',
            ...preparedHost,
          ],
        ),
      ]) {
        final target = lookupTestTarget(targetName);
        final manifest =
            loadYaml(File('${target.path}/pubspec.yaml').readAsStringSync())
                as YamlMap;
        expect(
          (manifest['dependencies'] as YamlMap).keys,
          unorderedEquals(production),
        );
        final dev = (manifest['dev_dependencies'] as YamlMap).keys;
        expect(dev, containsAll(['adele_desktop', 'test', ...testOnly]));
        if (target.executable == 'dart') {
          expect(dev, isNot(contains('flutter')));
          expect(dev, isNot(contains('flutter_test')));
        }
      }
    });

    test(
      'Git hosted tests are a nested test-only Flutter workspace member',
      () {
        const name = 'git_desktop_tests';
        const path = 'plugins/git/packages/desktop_tests';
        YamlMap manifest(String directory) =>
            loadYaml(File('$directory/pubspec.yaml').readAsStringSync())
                as YamlMap;
        final workspace = manifest('.')['workspace'] as YamlList;
        expect(workspace, contains('plugins/git'));
        expect(workspace, isNot(contains(path)));
        final members = manifest('plugins/git')['workspace'] as YamlList;
        expect(
          members,
          containsAll(['packages/backend', 'packages/desktop_tests']),
        );
        final hosted = manifest(path);
        expect(hosted['name'], name);
        expect(hosted['resolution'], 'workspace');
        expect(hosted['publish_to'], 'none');
        expect(
          (hosted['dependencies'] as YamlMap?)?.keys ?? const <String>[],
          isEmpty,
        );
        expect(
          (hosted['dev_dependencies'] as YamlMap).keys,
          containsAll([
            'flutter',
            'flutter_test',
            'adele_desktop',
            'git_backend',
          ]),
        );
        for (final directory in ['lib', 'bin', 'hook']) {
          expect(Directory('$path/$directory').existsSync(), isFalse);
        }
        final target = testTargets.singleWhere(
          (t) => t.name == name || t.path == path,
        );
        expect(target.name, name);
        expect(target.path, path);
        expect(target.executable, 'flutter');
        expect(target.testDirectory, 'test');
        expect(target.argumentsFor(), ['test']);
        expect(target.argumentsFor(ci: true), ['test', '--concurrency', '1']);
        expect(analysisTargets.where((t) => t.name == name || t.path == path), [
          (name: name, path: path, flutter: true),
        ]);
      },
    );

    test(
      'desktop CI serializes compiler-heavy fixtures without changing local defaults',
      () {
        final target = lookupTestTarget('adele_desktop');
        expect(target.path, 'app');
        expect(target.testDirectory, 'test');
        expect(target.nativeCodeEditor, isTrue);
        expect(target.argumentsFor(), ['test']);
        expect(target.argumentsFor(ci: true), ['test', '--concurrency', '1']);
        expect(target.ciTestConcurrency, 1);
      },
    );

    test('interactions share app analysis but select only their own tests', () {
      const name = 'adele_plugin_interactions';
      const root = 'plugin_interactions_test';
      final target = lookupTestTarget(name);
      expect(target.path, 'app');
      expect(target.executable, 'flutter');
      expect(target.testDirectory, root);
      expect(target.ciShards, 3);
      expect(target.ciTestConcurrency, 1);
      expect(target.nativeToml, isTrue);
      expect(target.nativeCodeEditor, isTrue);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.linuxPtyDeps, isTrue);
      for (final ci in [false, true]) {
        final prefix = [
          'test',
          if (ci) ...['--concurrency', '1'],
        ];
        expect(target.argumentsFor(ci: ci), [...prefix, root]);
        const paths = ['$root/nested/one_test.dart', '$root/another_test.dart'];
        expect(target.argumentsFor(ci: ci, testFiles: paths), [
          ...prefix,
          ...paths,
        ]);
        expect(
          () => target.argumentsFor(ci: ci, testFiles: []),
          throwsArgumentError,
        );
      }
      expect(
        analysisTargets.where(
          (entry) =>
              entry.path == 'app' ||
              entry.path.startsWith('app/') ||
              entry.name == name,
        ),
        [(name: 'adele_desktop', path: 'app', flutter: true)],
      );
    });

    test('returns the exact target', () {
      expect(lookupTestTarget('contract_codegen').name, 'contract_codegen');
    });

    test('Chat backend uses native TOML with the default Dart test runner', () {
      final TestOptions options = parseTestOptions(<String>[
        '--target',
        'chat_strategy_backend',
        '--ci',
      ]);
      final TestTarget target = options.targets.single;

      expect(target.path, 'plugins/chat_strategy/packages/backend');
      expect(target.executable, 'dart');
      expect(target.argumentsFor(), <String>['test']);
      expect(target.argumentsFor(ci: options.ci), <String>['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.linuxPtyDeps, isFalse);
      expect(target.nativeCodeEditor, isFalse);
      expect(target.nativeToml, isTrue);
      expect(target.ciShards, 1);
      expect(target.ciTestConcurrency, isNull);
    });

    test(
      'Chat components are discovered and production stays Chat-independent',
      () {
        expect(
          File('plugins/chat_strategy/pubspec.yaml').existsSync(),
          isFalse,
        );
        for (final component in ['contract', 'backend']) {
          final path = 'plugins/chat_strategy/packages/$component';
          final name = 'chat_strategy_$component';
          expect(lookupTestTarget(name).path, path);
          expect(
            analysisTargets.singleWhere((target) => target.name == name).path,
            path,
          );
          expect(
            File('pubspec.yaml').readAsStringSync(),
            contains('  - $path\n'),
          );
        }
        final forbidden = RegExp(
          r'ChatController|StockChatFrontend|'
          r'StockChatExecutionStatus|stock-chat-controller-v1|chatStrategyId|'
          r'ChatStrategyPlugin|ChatSessionStore',
        );
        for (final file in Directory('app/lib').listSync(recursive: true)) {
          if (file is! File || !file.path.endsWith('.dart')) continue;
          expect(
            forbidden.hasMatch(file.readAsStringSync()),
            isFalse,
            reason:
                'Production host must remain Chat-independent: ${file.path}',
          );
        }
      },
    );

    test('discovers evaluator without production dependencies', () {
      const root = 'plugins/session_evaluator/packages';
      for (final component in ['contract', 'backend']) {
        final name = 'session_evaluator_$component';
        final path = '$root/$component';
        final target = lookupTestTarget(name);
        expect(target.path, path);
        expect(target.executable, 'dart');
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        expect(target.nativeCodeEditor, isFalse);
        final analysis = analysisTargets.singleWhere(
          (target) => target.name == name,
        );
        expect(analysis.path, path);
        expect(analysis.flutter, isFalse);
        expect(
          File('pubspec.yaml').readAsStringSync(),
          contains('  - $path\n'),
        );
        final manifest =
            loadYaml(File('$path/pubspec.yaml').readAsStringSync()) as YamlMap;
        expect(manifest['resolution'], 'workspace');
        final dependencies = manifest['dependencies'] as YamlMap;
        for (final forbidden in [
          'flutter',
          'adele_desktop',
          'agent_kernel',
          'plugin_runtime',
          'plugin_backend_host',
          'adele_platform_storage',
          'adele_configuration_store',
          'sqlite3',
        ]) {
          expect(dependencies.containsKey(forbidden), isFalse, reason: path);
        }
      }
      const source = '$root/contract/lib/session_evaluator_contract';
      expect(
        File('contract_codegen.yaml').readAsStringSync(),
        contains('  - $source.dart\n'),
      );
      expect(
        File('.gitignore').readAsStringSync(),
        contains('/$source.g.dart\n'),
      );
      expect(
        File('tools/backend_artifacts.dart').readAsStringSync(),
        contains('$root/backend/bin/session_evaluator_backend.dart'),
      );
      final frontend = lookupTestTarget('session_evaluator_frontend');
      expect(frontend.path, '$root/frontend');
      expect(frontend.executable, 'flutter');
      expect(frontend.argumentsFor(ci: true), ['test']);
      expect(frontend.nativeToml, isTrue);
      expect(frontend.nativeCodeEditor, isFalse);
      expect(frontend.linuxDesktopDeps, isFalse);
      expect(
        File('pubspec.yaml').readAsStringSync(),
        contains('  - $root/frontend\n'),
      );
      final frontendManifest =
          loadYaml(File('$root/frontend/pubspec.yaml').readAsStringSync())
              as YamlMap;
      expect(frontendManifest['resolution'], 'workspace');
      expect(
        (frontendManifest['dependencies'] as YamlMap).keys,
        unorderedEquals(['adele_ui', 'session_evaluator_contract']),
      );
      final app =
          loadYaml(File('app/pubspec.yaml').readAsStringSync()) as YamlMap;
      for (final name in [
        'session_evaluator_contract',
        'session_evaluator_backend',
        'session_evaluator_frontend',
      ]) {
        expect((app['dependencies'] as YamlMap).containsKey(name), isFalse);
      }
      expect(
        (app['dev_dependencies'] as YamlMap).containsKey(
          'session_evaluator_contract',
        ),
        isTrue,
      );
      for (final helper in [
        'session_evaluation_handoff',
        'session_evaluation_summary',
      ]) {
        expect(File('app/tool/$helper.dart').existsSync(), isFalse);
        expect(File('$root/backend/lib/src/$helper.dart').existsSync(), isTrue);
        expect(File('app/test/${helper}_test.dart').existsSync(), isFalse);
        expect(
          File('$root/backend/test/${helper}_test.dart').existsSync(),
          isTrue,
        );
      }
      expect(
        File('app/tool/development_git_baseline.dart').existsSync(),
        isFalse,
      );
      expect(
        File('app/test/session_evidence_file_test.dart').existsSync(),
        isFalse,
      );
      expect(
        File('$root/backend/test/session_evidence_file_test.dart').existsSync(),
        isTrue,
      );
    });

    test(
      'discovers AGENTS.md as a pure-Dart target with default CI policy',
      () {
        final TestOptions options = parseTestOptions(<String>[
          '--target',
          'agents_md_plugin',
          '--ci',
        ]);
        final TestTarget target = options.targets.single;

        expect(target.path, 'plugins/agents_md');
        expect(target.executable, 'dart');
        expect(target.argumentsFor(ci: options.ci), <String>['test']);
        expect(target.linuxDesktopDeps, isFalse);
        expect(target.ciTestConcurrency, isNull);
      },
    );

    test('discovers core extensions with the pure-Dart runner policy', () {
      final TestOptions options = parseTestOptions(<String>[
        '--target',
        'adele_core_extensions',
        '--ci',
      ]);
      final TestTarget target = options.targets.single;

      expect(target.path, 'packages/core_extensions');
      expect(target.executable, 'dart');
      expect(target.argumentsFor(), <String>['test']);
      expect(target.argumentsFor(ci: options.ci), <String>['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.ciTestConcurrency, isNull);
    });

    test(
      'discovers the public Project storage contract in workspace and CI',
      () {
        const name = 'adele_project_storage';
        const path = 'packages/project_storage';
        final target = lookupTestTarget(name);
        expect(target.path, path);
        expect(target.executable, 'dart');
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        final analysis = analysisTargets.singleWhere(
          (value) => value.name == name,
        );
        expect(analysis.path, path);
        expect(analysis.flutter, isFalse);
        expect(
          File('pubspec.yaml').readAsStringSync(),
          contains('  - $path\n'),
        );
      },
    );

    for (final expected in [
      (
        name: 'adele_platform_storage',
        path: 'packages/platform_storage',
        nativeToml: false,
      ),
      (
        name: 'adele_toml_document',
        path: 'packages/toml_document',
        nativeToml: true,
      ),
      (
        name: 'adele_credential_store',
        path: 'packages/credential_store',
        nativeToml: false,
      ),
      (
        name: 'adele_configuration_store',
        path: 'packages/configuration_store',
        nativeToml: true,
      ),
      (name: 'adele_settings', path: 'packages/settings', nativeToml: false),
      (
        name: 'adele_settings_host',
        path: 'packages/settings_host',
        nativeToml: true,
      ),
    ]) {
      test('discovers ${expected.name} in workspace, analysis, and CI', () {
        final target = lookupTestTarget(expected.name);
        expect(target.path, expected.path);
        expect(target.executable, 'dart');
        expect(target.argumentsFor(), ['test']);
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        expect(target.nativeCodeEditor, isFalse);
        expect(target.nativeToml, expected.nativeToml);
        expect(target.ciTestConcurrency, isNull);
        final analysis = analysisTargets.singleWhere(
          (entry) => entry.name == expected.name,
        );
        expect(analysis.path, expected.path);
        expect(analysis.flutter, isFalse);
        final workspace =
            loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
        expect(
          (workspace['workspace'] as YamlList).where(
            (path) => path == expected.path,
          ),
          hasLength(1),
        );
        final manifest =
            loadYaml(File('${expected.path}/pubspec.yaml').readAsStringSync())
                as YamlMap;
        expect(manifest['name'], expected.name);
        expect(manifest['resolution'], 'workspace');
        for (final section in ['dependencies', 'dev_dependencies']) {
          final dependencies = manifest[section] as YamlMap;
          expect(dependencies, isNot(contains('flutter')));
          expect(dependencies, isNot(contains('flutter_test')));
        }
      });
    }

    test('configuration store keeps narrow direct dependencies', () {
      final manifest =
          loadYaml(
                File(
                  'packages/configuration_store/pubspec.yaml',
                ).readAsStringSync(),
              )
              as YamlMap;
      expect(
        (manifest['dependencies'] as YamlMap).keys,
        unorderedEquals([
          'adele_platform_storage',
          'adele_toml_document',
          'ffi',
          'path',
        ]),
      );
    });

    test('credential store keeps narrow native-only dependencies', () {
      final manifest =
          loadYaml(
                File(
                  'packages/credential_store/pubspec.yaml',
                ).readAsStringSync(),
              )
              as YamlMap;
      expect(manifest['dependencies'], {
        'code_assets': '1.2.1',
        'ffi': '2.2.0',
        'hooks': '2.0.2',
      });
      final native = lookupTestTarget('adele_credential_store_native');
      expect(native.path, '.');
      expect(native.executable, 'dart');
      expect(native.argumentsFor(ci: true), [
        'tools/adele.dart',
        'test-credential-store-native',
      ]);
      expect(native.nativeToml, isFalse);
      expect(native.nativeCodeEditor, isFalse);
    });

    test('public settings keeps host dependencies out of production', () {
      final manifest =
          loadYaml(File('packages/settings/pubspec.yaml').readAsStringSync())
              as YamlMap;
      expect(
        (manifest['dependencies'] as YamlMap).keys,
        unorderedEquals(['adele_plugin_api']),
      );
    });

    test('settings host keeps narrow direct production dependencies', () {
      final manifest =
          loadYaml(
                File('packages/settings_host/pubspec.yaml').readAsStringSync(),
              )
              as YamlMap;
      expect(
        (manifest['dependencies'] as YamlMap).keys,
        unorderedEquals([
          'adele_settings',
          'adele_configuration_store',
          'adele_credential_store',
          'adele_toml_document',
        ]),
      );
      expect(
        (manifest['dev_dependencies'] as YamlMap).keys,
        containsAll(['adele_platform_storage', 'path', 'test']),
      );
    });

    test('discovers remote extension support and plugin backend targets', () {
      final workspace = File('pubspec.yaml').readAsStringSync();
      for (final expected in [
        (
          name: 'adele_plugin_backend_support',
          path: 'packages/plugin_backend_support',
        ),
        (name: 'agents_md_backend', path: 'plugins/agents_md/packages/backend'),
        (
          name: 'agent_configuration_contract',
          path: 'plugins/agent_configuration/packages/contract',
        ),
        (
          name: 'agent_configuration_backend',
          path: 'plugins/agent_configuration/packages/backend',
        ),
        (
          name: 'model_configuration_contract',
          path: 'plugins/model_configuration/packages/contract',
        ),
        (
          name: 'model_configuration_backend',
          path: 'plugins/model_configuration/packages/backend',
        ),
        (
          name: 'conservative_tool_policy_backend',
          path: 'plugins/conservative_tool_policy/packages/backend',
        ),
        (
          name: 'search_tools_backend',
          path: 'plugins/search_tools/packages/backend',
        ),
        (name: 'mcp_backend', path: 'plugins/mcp/packages/backend'),
        (
          name: 'filesystem_tools_backend',
          path: 'plugins/filesystem_tools/packages/backend',
        ),
        (
          name: 'command_tools_backend',
          path: 'plugins/command_tools/packages/backend',
        ),
      ]) {
        final target = lookupTestTarget(expected.name);
        expect(target.path, expected.path);
        expect(target.executable, 'dart');
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        final analysis = analysisTargets.singleWhere(
          (target) => target.name == expected.name,
        );
        expect(analysis.path, expected.path);
        expect(analysis.flutter, isFalse);
        expect(workspace, contains('  - ${expected.path}\n'));
      }
      expect(workspace, contains('  - plugins/agents_md\n'));
      expect(
        File('app/lib/core/adele_runtime.dart').readAsStringSync(),
        isNot(contains('AgentsMdPlugin')),
      );
      expect(
        File('app/lib/core/adele_runtime.dart').readAsStringSync(),
        isNot(contains('FilesystemToolsPlugin')),
      );
      final runtime = File(
        'app/lib/core/adele_runtime.dart',
      ).readAsStringSync();
      expect(runtime, isNot(contains('CommandToolsPlugin')));
      expect(runtime, isNot(contains('includeCommandTools')));
    });

    test('discovers the UI API with the Flutter runner policy', () {
      final TestTarget target = lookupTestTarget('adele_ui');

      expect(target.path, 'packages/ui');
      expect(target.executable, 'flutter');
      expect(target.argumentsFor(), <String>['test']);
      expect(target.argumentsFor(ci: true), <String>['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.ciTestConcurrency, isNull);
    });

    test('discovers the local selector without Linux desktop dependencies', () {
      final TestOptions options = parseTestOptions(<String>[
        '--target',
        'local_directory_project_frontend',
        '--ci',
      ]);
      final TestTarget target = options.targets.single;

      expect(target.path, 'plugins/local_directory_project/packages/frontend');
      expect(target.executable, 'flutter');
      expect(target.argumentsFor(), <String>['test']);
      expect(target.argumentsFor(ci: options.ci), <String>['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.ciTestConcurrency, isNull);
    });

    test('discovers the local provider as a pure-Dart target', () {
      final target = lookupTestTarget('local_directory_project_backend');
      expect(target.path, 'plugins/local_directory_project/packages/backend');
      expect(target.executable, 'dart');
      expect(target.argumentsFor(ci: true), ['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.ciTestConcurrency, isNull);
      final analysis = analysisTargets.singleWhere(
        (item) => item.name == target.name,
      );
      expect(analysis.path, target.path);
      expect(analysis.flutter, isFalse);
    });

    for (final (name, plugin, file) in [
      (
        'filesystem_tools_frontend',
        'filesystem_tools',
        'filesystem_tools_frontend_eval_test.dart',
      ),
      (
        'chat_strategy_frontend',
        'chat_strategy',
        'chat_frontend_eval_test.dart',
      ),
      (
        'command_tools_frontend',
        'command_tools',
        'command_output_frontend_eval_test.dart',
      ),
      ('openai_frontend', 'openai', 'openai_activity_frontend_eval_test.dart'),
    ]) {
      test('discovers $name as an independent Flutter integration target', () {
        final options = parseTestOptions(['--target', name, '--ci']);
        final target = options.targets.single;
        final path = 'plugins/$plugin/packages/frontend';
        expect(testTargets.where((entry) => entry.name == name), hasLength(1));
        expect(target.path, path);
        expect(target.nativeCodeEditor, isFalse);
        expect(target.executable, 'flutter');
        expect(target.argumentsFor(), ['test']);
        expect(target.argumentsFor(ci: options.ci), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        expect(target.ciTestConcurrency, isNull);
        final analysis = analysisTargets.singleWhere(
          (entry) => entry.name == name,
        );
        expect(analysis.path, path);
        expect(analysis.flutter, isTrue);
        expect(File('$path/test/$file').existsSync(), isTrue);
        if (name == 'command_tools_frontend') {
          expect(
            File(
              '$path/test/command_tools_inspection_frontend_eval_test.dart',
            ).existsSync(),
            isTrue,
          );
        }
        expect(File('app/test/$file').existsSync(), isFalse);
        final plan = jsonDecode(testPlanJson()) as Map<String, Object?>;
        final entries = (plan['include']! as List<Object?>)
            .cast<Map<String, Object?>>()
            .where((entry) => entry['name'] == name);
        expect(entries, hasLength(1));
        expect(entries.single['linuxDesktopDeps'], isFalse);
        expect(entries.single['nativeCodeEditor'], isFalse);
        expect(entries.single['ciTestConcurrency'], isNull);
      });
    }

    test('discovers the frontend-only Task Browser in workspace and CI', () {
      const path = 'plugins/task_browser/packages/frontend';
      final target = lookupTestTarget('task_browser_frontend');
      expect(target.path, path);
      expect(target.executable, 'flutter');
      expect(target.argumentsFor(ci: true), ['test']);
      expect(target.linuxDesktopDeps, isFalse);
      final analysis = analysisTargets.singleWhere(
        (entry) => entry.name == target.name,
      );
      expect(analysis.path, path);
      expect(analysis.flutter, isTrue);
      expect(File('pubspec.yaml').readAsStringSync(), contains('  - $path\n'));
      expect(
        Directory('plugins/task_browser/packages/backend').existsSync(),
        isFalse,
      );
      expect(
        stockFrontendDescriptors['dev.adele.plugin.task-browser'],
        contains(
          equals({
            'role': 'taskBrowser',
            'extensionId': 'dev.adele.plugin.task-browser.task-browser',
            'displayName': 'Task Browser',
            'library':
                'package:task_browser_frontend/task_browser_frontend.dart',
            'entrypoint': 'createTaskBrowser',
          }),
        ),
      );
    });

    test('discovers the frontend-only Terminal in workspace and CI', () {
      const path = 'plugins/terminal/packages/frontend';
      final target = lookupTestTarget('terminal_frontend');
      expect(target.path, path);
      expect(target.executable, 'flutter');
      expect(target.argumentsFor(ci: true), ['test']);
      expect(target.linuxDesktopDeps, isFalse);
      expect(target.ciTestConcurrency, isNull);
      final analysis = analysisTargets.singleWhere(
        (entry) => entry.name == target.name,
      );
      expect(analysis.path, path);
      expect(analysis.flutter, isTrue);
      expect(File('pubspec.yaml').readAsStringSync(), contains('  - $path\n'));
      expect(
        Directory('plugins/terminal/packages/backend').existsSync(),
        isFalse,
      );
      expect(File('plugins/terminal/pubspec.yaml').existsSync(), isFalse);
      final manifest =
          loadYaml(File('$path/pubspec.yaml').readAsStringSync()) as YamlMap;
      expect(manifest['name'], 'terminal_frontend');
      expect(manifest['resolution'], 'workspace');
      expect(manifest['dependencies'], {
        'adele_ui': '^0.1.0',
        'flutter': {'sdk': 'flutter'},
      });
      expect(
        (manifest['dev_dependencies'] as YamlMap).keys,
        containsAll(['flutter_test', 'dart_eval', 'flutter_eval']),
      );
      expect(
        stockFrontendDescriptors['dev.adele.plugin.terminal'],
        contains(
          equals({
            'role': 'console',
            'extensionId': 'dev.adele.plugin.terminal.console',
            'library': 'package:terminal_frontend/terminal_frontend.dart',
            'entrypoint': 'buildTerminal',
            'actions': [
              {
                'id': 'new-terminal',
                'label': 'New Terminal',
                'entrypoint': 'newTerminal',
              },
            ],
          }),
        ),
      );
      expect(
        stockFrontendExtensionDescriptors['dev.adele.plugin.terminal'],
        contains(
          equals({
            'kind': 'consoleActionCommand',
            'extensionId': 'dev.adele.plugin.terminal.command.new-terminal',
            'commandId': 'dev.adele.plugin.terminal.new-terminal',
            'consoleExtensionId': 'dev.adele.plugin.terminal.console',
            'actionId': 'new-terminal',
          }),
        ),
      );
    });

    test(
      'discovers frontend-only Source with explicit opt-in Main Content',
      () {
        const path = 'plugins/source_editor/packages/frontend';
        final target = lookupTestTarget('source_editor_frontend');
        expect(
          testTargets.where((entry) => entry.name == target.name),
          hasLength(1),
        );
        expect(target.path, path);
        expect(target.executable, 'flutter');
        expect(target.nativeCodeEditor, isTrue);
        expect(
          File('$path/test/source_documents_test.dart').existsSync(),
          isTrue,
        );
        expect(
          File('$path/test/source_editor_host_test.dart').existsSync(),
          isTrue,
        );
        expect(
          File('app/test/source_editor_host_test.dart').existsSync(),
          isFalse,
        );
        expect(target.argumentsFor(ci: true), ['test']);
        expect(target.linuxDesktopDeps, isFalse);
        expect(target.ciTestConcurrency, isNull);
        final analysis = analysisTargets.singleWhere(
          (entry) => entry.name == target.name,
        );
        expect(analysis.path, path);
        expect(analysis.flutter, isTrue);
        expect(
          File('pubspec.yaml').readAsStringSync(),
          contains('  - $path\n'),
        );
        expect(
          Directory('plugins/source_editor/packages/backend').existsSync(),
          isFalse,
        );
        expect(
          File('plugins/source_editor/pubspec.yaml').existsSync(),
          isFalse,
        );
        final manifest =
            loadYaml(File('$path/pubspec.yaml').readAsStringSync()) as YamlMap;
        expect(manifest['name'], 'source_editor_frontend');
        expect(manifest['resolution'], 'workspace');
        expect(manifest['dependencies'], {
          'adele_ui': '^0.1.0',
          'flutter': {'sdk': 'flutter'},
        });
        expect(
          stockFrontendDescriptors['dev.adele.source-editor'],
          contains(
            equals({
              'role': 'mainContent',
              'extensionId': 'dev.adele.source-editor.main-content',
              'library': 'package:source_editor_frontend/main.dart',
              'initialize': 'initializeSource',
              'entrypoint': 'sourcePane',
              'order': 300,
              'actions': [
                {
                  'id': 'open',
                  'label': 'Open Source...',
                  'entrypoint': 'openSourceInput',
                },
              ],
              'operations': {
                'display': 'displaySource',
                'save': 'saveSource',
                'close': 'closeSource',
                'exit': 'closeSources',
              },
              'closeOperation': 'close',
              'exitOperation': 'exit',
              'displaySourceFileOperation': 'display',
              'retainedData': true,
              'nativeCodeEditor': true,
              'environmentTextFiles': true,
            }),
          ),
        );
        expect(
          stockFrontendExtensionDescriptors['dev.adele.source-editor'],
          contains(
            equals({
              'kind': 'mainContentActionCommand',
              'extensionId': 'dev.adele.source-editor.command.open-source',
              'commandId': 'dev.adele.source-editor.open-source',
              'mainContentExtensionId': 'dev.adele.source-editor.main-content',
              'actionId': 'open',
            }),
          ),
        );
        final compiler = File(
          'app/tool/source_editor_frontend_compiler.dart',
        ).readAsStringSync();
        for (final declaration in [
          'MainContentDeclarations',
          'CodeEditorDeclarations',
          'ContributionDeclarations',
        ]) {
          expect(compiler, contains('..addPlugin(const $declaration())'));
        }
        for (final stub in [
          'main_content_bridge.dart',
          'code_editor_bridge.dart',
          'contribution_bridge.dart',
        ]) {
          expect(compiler, contains("'$stub'"));
        }
        expect(
          compiler,
          contains('plugins/source_editor/packages/frontend/lib'),
        );
        expect(compiler, isNot(contains('package:code_forge/')));
      },
    );

    test(
      'discovers Diff storage backend and independent contextual presentation',
      () {
        for (final component in ['contract', 'backend', 'frontend']) {
          final name = 'diff_viewer_$component';
          final path = 'plugins/diff_viewer/packages/$component';
          final target = lookupTestTarget(name);
          expect(target.path, path);
          expect(
            target.executable,
            component == 'frontend' ? 'flutter' : 'dart',
          );
          expect(target.nativeCodeEditor, isFalse);
          expect(target.linuxDesktopDeps, isFalse);
          expect(target.linuxPtyDeps, isFalse);
          expect(target.nativeToml, component == 'frontend');
          expect(target.arguments, ['test']);
          final analysis = analysisTargets.singleWhere(
            (entry) => entry.name == name,
          );
          expect(analysis.path, path);
          expect(analysis.flutter, component == 'frontend');
          expect(
            File('pubspec.yaml').readAsStringSync(),
            contains('  - $path\n'),
          );
          expect(
            Directory('$path/test').listSync().whereType<File>(),
            isNotEmpty,
          );
        }
        final manifest =
            loadYaml(
                  File(
                    'plugins/diff_viewer/packages/frontend/pubspec.yaml',
                  ).readAsStringSync(),
                )
                as YamlMap;
        expect(manifest['dependencies'], {
          'adele_ui': '^0.1.0',
          'diff_viewer_contract': '^0.1.0',
          'flutter': {'sdk': 'flutter'},
        });
        expect(
          (manifest['dev_dependencies'] as YamlMap).keys,
          contains('adele_desktop'),
        );
        expect(
          stockFrontendDescriptors['dev.adele.diff-viewer'],
          contains(
            equals({
              'role': 'mainContent',
              'extensionId': 'dev.adele.diff-viewer.main-content',
              'library': 'package:diff_viewer_frontend/main.dart',
              'rememberedVisibility': {
                'paneId': 'diff',
                'title': 'Diff',
                'defaultVisible': false,
              },
              'entrypoint': 'buildDiffPane',
              'order': 200,
              'optionalBackendServices': ['diff.reviewDraft'],
              'sessionFeedback': true,
              'canRequestSourceDisplay': true,
              'environmentBufferedProcessCapabilities': [
                {'id': 'adele.diff.change-set-source', 'majorVersion': 1},
                {'id': 'adele.diff.review-approval', 'majorVersion': 1},
              ],
            }),
          ),
        );
        expect(
          stockFrontendExtensionDescriptors['dev.adele.diff-viewer'],
          contains(
            equals({
              'kind': 'mainContentVisibilityCommand',
              'extensionId': 'dev.adele.diff-viewer.command.toggle',
              'commandId': 'dev.adele.diff-viewer.toggle',
              'label': 'Toggle Diff Viewer',
              'mainContentExtensionId': 'dev.adele.diff-viewer.main-content',
            }),
          ),
        );
        expect(
          stockFrontendDescriptors.entries
              .where(
                (entry) => entry.value.any(
                  (descriptor) => descriptor['canRequestSourceDisplay'] == true,
                ),
              )
              .map((entry) => entry.key),
          ['dev.adele.diff-viewer'],
        );
        final compiler = File(
          'app/tool/diff_viewer_frontend_compiler.dart',
        ).readAsStringSync();
        expect(compiler, contains('generateEvalClient'));
        expect(
          compiler,
          contains(
            '..addPlugin(const EnvironmentCapabilityAccessDeclarations())',
          ),
        );
        expect(
          compiler,
          isNot(contains('..addPlugin(const CapabilityAccessDeclarations())')),
        );
        for (final library
            in Directory('plugins/diff_viewer/packages/frontend/lib')
                .listSync(recursive: true)
                .whereType<File>()
                .where((file) => file.path.endsWith('.dart'))) {
          final source = library.readAsStringSync();
          for (final dependency
              in (manifest['dev_dependencies'] as YamlMap).keys) {
            expect(
              source,
              isNot(contains('package:$dependency/')),
              reason: library.path,
            );
          }
          expect(source, isNot(contains('package:git_backend/')));
          expect(source, isNot(contains("import 'dart:io'")));
        }
      },
    );

    test('rejects an unknown target', () {
      expect(
        () => lookupTestTarget('missing'),
        throwsA(
          isA<TestUsageException>().having(
            (TestUsageException failure) => failure.message,
            'message',
            contains('Unknown test target: missing'),
          ),
        ),
      );
    });
  });

  test('discovers UI and stock frontend packages for Flutter analysis', () {
    for (final ({String name, String path}) expected
        in <({String name, String path})>[
          (name: 'adele_ui', path: 'packages/ui'),
          (
            name: 'agent_configuration_frontend',
            path: 'plugins/agent_configuration/packages/frontend',
          ),
          (
            name: 'model_configuration_frontend',
            path: 'plugins/model_configuration/packages/frontend',
          ),
          (
            name: 'chat_strategy_frontend',
            path: 'plugins/chat_strategy/packages/frontend',
          ),
          (
            name: 'filesystem_tools_frontend',
            path: 'plugins/filesystem_tools/packages/frontend',
          ),
          (
            name: 'command_tools_frontend',
            path: 'plugins/command_tools/packages/frontend',
          ),
          (name: 'openai_frontend', path: 'plugins/openai/packages/frontend'),
          (
            name: 'session_evaluator_frontend',
            path: 'plugins/session_evaluator/packages/frontend',
          ),
          (
            name: 'local_directory_project_frontend',
            path: 'plugins/local_directory_project/packages/frontend',
          ),
          (
            name: 'terminal_frontend',
            path: 'plugins/terminal/packages/frontend',
          ),
          (
            name: 'source_editor_frontend',
            path: 'plugins/source_editor/packages/frontend',
          ),
          (
            name: 'diff_viewer_frontend',
            path: 'plugins/diff_viewer/packages/frontend',
          ),
        ]) {
      final target = analysisTargets.singleWhere(
        (package) => package.name == expected.name,
      );
      expect(target.path, expected.path);
      expect(target.flutter, isTrue);
    }
    for (final String name in [
      'chat_strategy_contract',
      'chat_strategy_backend',
      'filesystem_tools_plugin',
      'command_tools_plugin',
      'command_tools_contract',
      'diff_viewer_contract',
      'diff_viewer_backend',
      'openai_model_provider_backend',
      'openai_contract',
    ]) {
      expect(
        analysisTargets.singleWhere((package) => package.name == name).flutter,
        isFalse,
      );
      expect(lookupTestTarget(name).executable, 'dart');
    }
  });

  test(
    'stock descriptors name existing frontend entrypoints and sibling actions',
    () async {
      expect(
        stockFrontendDescriptors.keys,
        containsAll([
          'dev.adele.plugin.agent-configuration',
          'dev.adele.plugin.model-configuration',
          'dev.adele.diff-viewer',
          'dev.adele.source-editor',
          'dev.adele.plugin.terminal',
          'dev.adele.plugin.task-browser',
          'dev.adele.plugin.chat-strategy',
          'dev.adele.plugin.filesystem-tools',
          'dev.adele.plugin.command-tools',
          'dev.adele.openai',
        ]),
      );
      expect(
        stockFrontendExtensionDescriptors.keys,
        containsAll([
          'dev.adele.plugin.model-configuration',
          'dev.adele.source-editor',
          'dev.adele.plugin.terminal',
          'dev.adele.plugin.local-directory-project',
          'dev.adele.plugin.session-evaluator',
        ]),
      );

      // Use the maintained parser for required fields, types and opt-in shape.
      final fixture = Directory.systemTemp.createTempSync('stock-descriptors-');
      addTearDown(() => fixture.deleteSync(recursive: true));
      for (final owner in {
        ...stockFrontendDescriptors.keys,
        ...stockFrontendExtensionDescriptors.keys,
      }) {
        final installation = Directory('${fixture.path}/$owner')..createSync();
        File('${installation.path}/frontend.evc').createSync();
        File('${installation.path}/backend.aot').createSync();
        await publishStockPluginInstallation(
          repositoryRoot: Directory.current,
          installationDirectory: installation,
          pluginId: owner,
          displayName: owner,
          frontend: true,
          backend: true,
        );
      }
      final catalog = await PreparedPluginCatalog.discover(fixture.path);
      expect(catalog.issues, isEmpty);

      final config = File('.dart_tool/package_config.json').absolute;
      final packages =
          (jsonDecode(config.readAsStringSync())
                  as Map<String, dynamic>)['packages']
              as List<dynamic>;
      final registrations = <(String, String)>{};
      final toolIds = <String>{};
      final presentationKinds = <String>{};
      for (final entry in [
        ...stockFrontendDescriptors.entries,
        ...stockFrontendExtensionDescriptors.entries,
      ]) {
        final descriptors = entry.value;
        expect(descriptors, isNotEmpty, reason: entry.key);
        for (final descriptor in descriptors) {
          for (final field in [
            'extensionId',
            'inspectionExtensionId',
            'compactExtensionId',
          ]) {
            if (!descriptor.containsKey(field)) continue;
            final id = descriptor[field]! as String;
            // Extension IDs are point-scoped. All Command descriptor kinds
            // share one point; activity Inspection and compact roles do not.
            final point = switch ((
              descriptor['role'] ?? descriptor['kind'],
              field,
            )) {
              ('mainContent', 'extensionId') => 'main-content',
              ('console', 'extensionId') => 'consoles',
              ('taskBrowser', 'extensionId') => 'task-browsers',
              ('sessionAccessory', 'extensionId') => 'session-accessories',
              ('settingsFieldEditor', 'extensionId') =>
                'settings-field-editors',
              ('settingsCredentialPresentation', 'extensionId') =>
                'settings-credential-presentations',
              ('settingsFormBehavior', 'extensionId') =>
                'settings-form-behaviors',
              ('sessionContentInspection', 'extensionId') =>
                'session-content-inspections',
              ('toolActivity', 'inspectionExtensionId') =>
                'tool-activity-inspections',
              ('toolActivity', 'compactExtensionId') =>
                'tool-activity-compact-presentations',
              ('modelNativeActivity', 'inspectionExtensionId') =>
                'model-native-activity-presentations',
              ('modelNativeActivity', 'compactExtensionId') =>
                'model-native-activity-compact-presentations',
              (
                'command' ||
                    'sessionCommand' ||
                    'consoleActionCommand' ||
                    'mainContentActionCommand' ||
                    'mainContentVisibilityCommand',
                'extensionId',
              ) =>
                'commands',
              ('projectSelector', 'extensionId') => 'project-selectors',
              _ => throw StateError(
                'Unknown registration: $descriptor ($field)',
              ),
            };
            expect(
              registrations.add((point, id)),
              isTrue,
              reason: '${entry.key}: duplicate Extension ID $id at $point',
            );
          }
          if (descriptor['role'] == 'toolActivity') {
            final id = descriptor['toolId']! as String;
            expect(
              toolIds.add(id),
              isTrue,
              reason: '${entry.key}: duplicate semantic Tool ID $id',
            );
          }
          if (descriptor['role'] == 'modelNativeActivity') {
            final kind = descriptor['presentationKind']! as String;
            expect(
              presentationKinds.add(kind),
              isTrue,
              reason: '${entry.key}: duplicate model presentation kind $kind',
            );
          }
          if (descriptor['kind'] == 'mainContentVisibilityCommand') {
            final target = stockFrontendDescriptors[entry.key]!.singleWhere(
              (presentation) =>
                  presentation['role'] == 'mainContent' &&
                  presentation['extensionId'] ==
                      descriptor['mainContentExtensionId'],
            );
            expect(target['rememberedVisibility'], isA<Map<String, Object?>>());
            expect(target.containsKey('initialize'), isFalse);
            continue; // Host adapter: no library or entrypoint to compile.
          }
          if (descriptor['kind'] == 'consoleActionCommand' ||
              descriptor['kind'] == 'mainContentActionCommand') {
            final console = descriptor['kind'] == 'consoleActionCommand';
            final targetField = console
                ? 'consoleExtensionId'
                : 'mainContentExtensionId';
            final target = stockFrontendDescriptors[entry.key]!.singleWhere(
              (presentation) =>
                  presentation['role'] ==
                      (console ? 'console' : 'mainContent') &&
                  presentation['extensionId'] == descriptor[targetField],
            );
            if (console) expect(target['readOnly'], isNot(true));
            final actions = target['actions']! as List<Map<String, Object?>>;
            expect(
              actions.where((action) => action['id'] == descriptor['actionId']),
              hasLength(1),
            );
            expect(
              descriptor.keys,
              unorderedEquals([
                'kind',
                'extensionId',
                'commandId',
                targetField,
                'actionId',
              ]),
            );
            continue;
          }
          final library = Uri.parse(descriptor['library']! as String);
          expect(library.scheme, 'package');
          final package = packages.cast<Map<String, dynamic>>().singleWhere(
            (package) => package['name'] == library.pathSegments.first,
          );
          final packageRoot = Directory.fromUri(
            config.uri.resolve(package['rootUri'] as String),
          );
          final source = File.fromUri(
            packageRoot.uri
                .resolve(package['packageUri'] as String)
                .resolve(library.pathSegments.skip(1).join('/')),
          ).readAsStringSync();
          for (final field in [
            'entrypoint',
            'initialize',
            'inspectionEntrypoint',
            'compactEntrypoint',
          ]) {
            if (descriptor[field] case final String entrypoint) {
              expect(
                source,
                matches(
                  RegExp(
                    (descriptor['kind'] == 'projectSelector'
                            ? r'\bFuture<String\?>\s+'
                            : descriptor['kind'] == 'settingsFormBehavior'
                            ? r'\bMap<String,\s*Object>\s+'
                            : field == 'initialize' ||
                                  descriptor['kind'] == 'command' ||
                                  descriptor['kind'] == 'sessionCommand'
                            ? r'\b(?:void|Future<void>)\s+'
                            : r'\b(?:Widget|Future<Widget>)\s+') +
                        RegExp.escape(entrypoint) +
                        r'\s*\(',
                  ),
                ),
                reason: '${descriptor['library']}::$entrypoint',
              );
            }
          }
          if (descriptor['actions'] case final List<Object?> actions) {
            for (final action in actions.cast<Map<String, Object?>>()) {
              final entrypoint = action['entrypoint']! as String;
              expect(
                source,
                matches(
                  RegExp(
                    (descriptor['role'] == 'mainContent'
                            ? r'\b(?:Widget|Future<Widget>)\s+'
                            : r'\bFuture<List<dynamic>>\s+') +
                        RegExp.escape(entrypoint) +
                        r'\s*\(',
                  ),
                ),
                reason: '${descriptor['library']}::$entrypoint',
              );
            }
          }
          if (descriptor['operations']
              case final Map<String, Object?> operations) {
            for (final entrypoint in operations.values.cast<String>()) {
              expect(
                source,
                matches(
                  RegExp(
                    r'\bFuture<Map<String,\s*dynamic>>\s+' +
                        RegExp.escape(entrypoint) +
                        r'\s*\(',
                  ),
                ),
                reason: '${descriptor['library']}::$entrypoint',
              );
            }
          }
        }
      }
      expect(
        registrations,
        containsAll([
          (
            'session-accessories',
            'dev.adele.plugin.agent-configuration.selector',
          ),
          (
            'session-accessories',
            'dev.adele.plugin.model-configuration.selector',
          ),
          (
            'settings-field-editors',
            'dev.adele.plugin.model-configuration.model-reference',
          ),
          (
            'settings-credential-presentations',
            'dev.adele.openai.authentication',
          ),
          (
            'settings-form-behaviors',
            'dev.adele.plugin.model-configuration.preset-form',
          ),
          ('main-content', 'dev.adele.diff-viewer.main-content'),
          ('main-content', 'dev.adele.source-editor.main-content'),
          ('consoles', 'dev.adele.plugin.terminal.console'),
          ('task-browsers', 'dev.adele.plugin.task-browser.task-browser'),
          ('main-content', 'dev.adele.plugin.chat-strategy.presentation'),
          (
            'session-content-inspections',
            'dev.adele.plugin.chat-strategy.feedback-inspection',
          ),
          ('consoles', 'dev.adele.plugin.command-tools.output'),
          ('commands', 'dev.adele.source-editor.command.open-source'),
          ('commands', 'dev.adele.plugin.terminal.command.new-terminal'),
          (
            'project-selectors',
            'dev.adele.plugin.local-directory-project.project-selector',
          ),
        ]),
      );
      const requiredTools = {
        'dev.adele.plugin.filesystem-tools.read-file': (
          owner: 'dev.adele.plugin.filesystem-tools',
          inspection: 'dev.adele.plugin.filesystem-tools.read-file-inspection',
          compact: 'dev.adele.plugin.filesystem-tools.read-file-compact',
        ),
        'dev.adele.plugin.filesystem-tools.apply-patch': (
          owner: 'dev.adele.plugin.filesystem-tools',
          inspection: 'dev.adele.plugin.filesystem-tools.inspection',
          compact: 'dev.adele.plugin.filesystem-tools.compact',
        ),
        'dev.adele.plugin.command-tools.run-command': (
          owner: 'dev.adele.plugin.command-tools',
          inspection: 'dev.adele.plugin.command-tools.inspection',
          compact: 'dev.adele.plugin.command-tools.compact',
        ),
      };
      for (final required in requiredTools.entries) {
        final descriptor = stockFrontendDescriptors[required.value.owner]!
            .singleWhere(
              (descriptor) =>
                  descriptor['role'] == 'toolActivity' &&
                  descriptor['toolId'] == required.key,
            );
        expect(
          descriptor['inspectionExtensionId'],
          required.value.inspection,
          reason: required.key,
        );
        expect(
          descriptor['compactExtensionId'],
          required.value.compact,
          reason: required.key,
        );
      }
      final reasoning = stockFrontendDescriptors['dev.adele.openai']!
          .singleWhere(
            (descriptor) =>
                descriptor['inspectionExtensionId'] ==
                'dev.adele.plugin.openai.activity-presentation',
          );
      expect(reasoning['role'], 'modelNativeActivity');
      expect(
        reasoning['presentationKind'],
        'openai.responses.reasoning-summary.v1',
      );
      expect(
        reasoning['compactExtensionId'],
        'dev.adele.plugin.openai.activity-compact',
      );
      final chat = stockFrontendDescriptors['dev.adele.plugin.chat-strategy']!;
      expect(
        chat.singleWhere(
          (descriptor) =>
              descriptor['extensionId'] ==
              'dev.adele.plugin.chat-strategy.presentation',
        )['role'],
        'mainContent',
      );
      final feedback = chat.singleWhere(
        (descriptor) =>
            descriptor['extensionId'] ==
            'dev.adele.plugin.chat-strategy.feedback-inspection',
      );
      expect(feedback['role'], 'sessionContentInspection');
      expect(feedback['contentKind'], 'dev.adele.chat.review-feedback');
      expect(feedback['backendServices'], ['chat.feedbackInspection']);
      for (final permission in {
        'sessionFeedback': 'dev.adele.diff-viewer.main-content',
        'canInspectSessionContent':
            'dev.adele.plugin.chat-strategy.presentation',
        'canRequestSourceDisplay': 'dev.adele.diff-viewer.main-content',
      }.entries) {
        expect(
          stockFrontendDescriptors.values
              .expand((descriptors) => descriptors)
              .where((descriptor) => descriptor[permission.key] == true)
              .map((descriptor) => descriptor['extensionId']),
          [permission.value],
          reason: permission.key,
        );
      }
      final command =
          stockFrontendDescriptors['dev.adele.plugin.command-tools']!;
      final inspection = command.singleWhere(
        (value) =>
            value['inspectionExtensionId'] ==
            'dev.adele.plugin.command-tools.inspection',
      );
      final output = command.singleWhere(
        (value) =>
            value['extensionId'] == 'dev.adele.plugin.command-tools.output',
      );
      expect(output['role'], 'console');
      expect(inspection['backendServices'], ['command.output']);
      expect(inspection['consoleExtensions'], [output['extensionId']]);
      expect(output['backendServices'], ['command.output']);
      expect(output['readOnly'], isTrue);
      expect(output['keepAlive'], isTrue);
      expect(output['actions'], isEmpty);
      expect(
        stockFrontendDescriptors.values
            .expand((descriptors) => descriptors)
            .where((descriptor) => descriptor['keepAlive'] == true),
        [output],
      );
    },
  );

  test('Local Directory Project components are separate workspace members', () {
    const root = 'plugins/local_directory_project';
    final workspace = File('pubspec.yaml').readAsStringSync();
    expect(workspace, isNot(contains('  - $root\n')));
    expect(File('$root/pubspec.yaml').existsSync(), isFalse);
    expect(analysisTargets.any((target) => target.path == root), isFalse);
    for (final component in ['backend', 'frontend']) {
      final path = '$root/packages/$component';
      final name = 'local_directory_project_$component';
      expect(workspace, contains('  - $path\n'));
      expect(
        File('$path/pubspec.yaml').readAsStringSync(),
        startsWith('name: $name\n'),
      );
      expect(lookupTestTarget(name).path, path);
      expect(
        analysisTargets.singleWhere((target) => target.name == name).path,
        path,
      );
    }
    final frontend =
        loadYaml(
              File('$root/packages/frontend/pubspec.yaml').readAsStringSync(),
            )
            as YamlMap;
    expect(frontend['dependencies'], {
      'adele_ui': '^0.1.0',
      'flutter': {'sdk': 'flutter'},
    });
    expect(frontend['resolution'], 'workspace');
    final backend = File(
      '$root/packages/backend/pubspec.yaml',
    ).readAsStringSync();
    expect(backend, contains('  adele_core_extensions: ^0.1.0\n'));
    expect(backend, contains('resolution: workspace\n'));
    expect(backend, isNot(contains('flutter:')));
    expect(backend, isNot(contains('local_directory_project_frontend:')));
    final app = File('app/pubspec.yaml').readAsStringSync();
    final parts = app.split('dev_dependencies:');
    expect(parts.first, contains('  file_selector: ^1.1.0\n'));
    expect(parts.first, isNot(contains('file_selector_platform_interface:')));
    expect(
      parts.last,
      contains('  file_selector_platform_interface: ^2.7.0\n'),
    );
    expect(
      stockFrontendExtensionDescriptors['dev.adele.plugin.local-directory-project'],
      contains(
        equals({
          'kind': 'projectSelector',
          'extensionId':
              'dev.adele.plugin.local-directory-project.project-selector',
          'projectProviderId': 'dev.adele.project.local-directory',
          'displayName': 'Open Local Directory...',
          'library':
              'package:local_directory_project_frontend/local_directory_project_frontend.dart',
          'entrypoint': 'selectProject',
        }),
      ),
    );
  });

  test('tool frontends are workspace members isolated from headless tools', () {
    final String workspace = File('pubspec.yaml').readAsStringSync();
    for (final String tool in ['filesystem_tools', 'command_tools']) {
      final String path = 'plugins/$tool/packages/frontend';
      expect(workspace, contains('  - $path\n'));
      final String frontend = File('$path/pubspec.yaml').readAsStringSync();
      expect(frontend, contains('name: ${tool}_frontend\n'));
      expect(frontend, contains('resolution: workspace\n'));
      expect(frontend, contains('  adele_ui: ^0.1.0\n'));
      expect(frontend, contains('    sdk: flutter\n'));
      final production = frontend.split('dev_dependencies:').first;
      expect(production, isNot(contains('${tool}_plugin')));
      expect(production, isNot(contains('adele_desktop')));
      expect(production, isNot(contains('plugin_runtime')));
      final String headless = File(
        'plugins/$tool/pubspec.yaml',
      ).readAsStringSync();
      expect(headless, isNot(contains('flutter:')));
      expect(headless, isNot(contains('adele_ui:')));
      expect(headless, isNot(contains('${tool}_frontend')));
    }
  });

  test('compact composition preserves plugin parsing and authority boundaries', () {
    final files = <File>[
      for (final path in [
        'app/lib/ui/main_content',
        'app/lib/ui/execution',
        'app/lib/ui/activity',
        'app/lib/ui/inspection',
      ])
        ...Directory(path).listSync(recursive: true).whereType<File>(),
    ];
    for (final file in files) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final forbidden in [
        "['relativePath']",
        "['edits']",
        "['program']",
        "['arguments']",
        "['summaryParts']",
      ]) {
        expect(source, isNot(contains(forbidden)), reason: file.path);
      }
    }
    for (final path in [
      'packages/ui/lib/tool_activity_compact_presentation.dart',
      'packages/ui/lib/model_native_activity_compact_presentation.dart',
      'plugins/filesystem_tools/packages/frontend/lib/filesystem_tools_frontend.dart',
      'plugins/command_tools/packages/frontend/lib/command_tools_frontend.dart',
      'plugins/openai/packages/frontend/lib/openai_frontend.dart',
    ]) {
      final source = File(path).readAsStringSync();
      for (final forbidden in [
        'openInspection(',
        'inspectActivity(',
        'ToolApprovalResolution',
        'resolveApproval(',
        'package:adele_desktop/',
        'package:agent_kernel/',
      ]) {
        expect(source, isNot(contains(forbidden)), reason: path);
      }
    }
  });

  test('target data preserves package-specific runners and timeouts', () {
    expect(
      <String>[
        for (final TestTarget target in testTargets)
          '${target.name}|${target.executable}|${target.path}|'
              '${target.argumentsFor().join(' ')}',
      ],
      const <String>[
        'adele_tools|dart|.|test test/tools',
        'adele_contract|dart|packages/contract|test',
        'contract_codegen|dart|packages/contract_codegen|test --concurrency 2',
        'adele_plugin_api|dart|packages/plugin_api|test',
        'adele_plugin_backend_support|dart|packages/plugin_backend_support|test',
        'adele_product|dart|packages/product|test',
        'adele_core_extensions|dart|packages/core_extensions|test',
        'adele_project_storage|dart|packages/project_storage|test',
        'adele_platform_storage|dart|packages/platform_storage|test',
        'adele_credential_store|dart|packages/credential_store|test',
        'adele_credential_store_native|dart|.|tools/adele.dart test-credential-store-native',
        'adele_toml_document|dart|packages/toml_document|test',
        'adele_configuration_store|dart|packages/configuration_store|test',
        'adele_settings|dart|packages/settings|test',
        'adele_settings_host|dart|packages/settings_host|test',
        'adele_ui|flutter|packages/ui|test',
        'adele_orchestration|dart|packages/orchestration|test',
        'adele_environment|dart|packages/environment|test',
        'adele_model_tool|dart|packages/model_tool|test',
        'adele_model_provider|dart|packages/model_provider|test',
        'adele_capabilities|dart|packages/capabilities|test',
        'agent_kernel|dart|packages/agent_kernel|test',
        'plugin_builder|dart|packages/plugin_builder|test',
        'plugin_runtime|dart|packages/plugin_runtime|test --timeout 10s',
        'plugin_backend_host|dart|packages/plugin_backend_host|test',
        'resource_inspector_contract|dart|plugins/resource_inspector/packages/contract|test --timeout 4m',
        'resource_inspector_consumer|flutter|plugins/resource_inspector/packages/consumer|test',
        'git_backend|dart|plugins/git/packages/backend|test --timeout 4m',
        'git_desktop_tests|flutter|plugins/git/packages/desktop_tests|test',
        'filesystem_tools_plugin|dart|plugins/filesystem_tools|test',
        'filesystem_tools_backend|dart|plugins/filesystem_tools/packages/backend|test',
        'filesystem_tools_frontend|flutter|plugins/filesystem_tools/packages/frontend|test',
        'search_tools_plugin|dart|plugins/search_tools|test',
        'search_tools_backend|dart|plugins/search_tools/packages/backend|test',
        'mcp_backend|dart|plugins/mcp/packages/backend|test',
        'command_tools_plugin|dart|plugins/command_tools|test',
        'command_tools_backend|dart|plugins/command_tools/packages/backend|test',
        'command_tools_contract|dart|plugins/command_tools/packages/contract|test',
        'command_tools_frontend|flutter|plugins/command_tools/packages/frontend|test',
        'agents_md_plugin|dart|plugins/agents_md|test',
        'agents_md_backend|dart|plugins/agents_md/packages/backend|test',
        'agent_configuration_contract|dart|plugins/agent_configuration/packages/contract|test',
        'agent_configuration_backend|dart|plugins/agent_configuration/packages/backend|test',
        'agent_configuration_frontend|flutter|plugins/agent_configuration/packages/frontend|test',
        'model_configuration_contract|dart|plugins/model_configuration/packages/contract|test',
        'model_configuration_backend|dart|plugins/model_configuration/packages/backend|test',
        'model_configuration_frontend|flutter|plugins/model_configuration/packages/frontend|test',
        'conservative_tool_policy_backend|dart|plugins/conservative_tool_policy/packages/backend|test',
        'chat_strategy_contract|dart|plugins/chat_strategy/packages/contract|test',
        'chat_strategy_backend|dart|plugins/chat_strategy/packages/backend|test',
        'chat_strategy_frontend|flutter|plugins/chat_strategy/packages/frontend|test',
        'session_evaluator_contract|dart|plugins/session_evaluator/packages/contract|test',
        'session_evaluator_backend|dart|plugins/session_evaluator/packages/backend|test',
        'session_evaluator_frontend|flutter|plugins/session_evaluator/packages/frontend|test',
        'local_directory_project_backend|dart|plugins/local_directory_project/packages/backend|test',
        'local_directory_project_frontend|flutter|plugins/local_directory_project/packages/frontend|test',
        'task_browser_frontend|flutter|plugins/task_browser/packages/frontend|test',
        'terminal_frontend|flutter|plugins/terminal/packages/frontend|test',
        'diff_viewer_contract|dart|plugins/diff_viewer/packages/contract|test',
        'diff_viewer_backend|dart|plugins/diff_viewer/packages/backend|test',
        'diff_viewer_frontend|flutter|plugins/diff_viewer/packages/frontend|test',
        'source_editor_frontend|flutter|plugins/source_editor/packages/frontend|test',
        'scripted_model_contract|dart|plugins/scripted_model/packages/contract|test --timeout 4m',
        'scripted_model_backend|dart|plugins/scripted_model/packages/backend|test',
        'openai_model_provider_backend|dart|plugins/openai/packages/backend|test --timeout 4m',
        'openai_contract|dart|plugins/openai/packages/contract|test',
        'openai_frontend|flutter|plugins/openai/packages/frontend|test',
        'workspace_demo_contract|dart|plugins/workspace_demo/packages/contract|test',
        'workspace_demo_backend|dart|plugins/workspace_demo/packages/backend|test',
        'workspace_demo_frontend|flutter|plugins/workspace_demo/packages/frontend|test',
        'adele_desktop|flutter|app|test',
        'adele_plugin_interactions|flutter|app|test plugin_interactions_test',
      ],
    );
    final TestTarget codegen = lookupTestTarget('contract_codegen');
    expect(codegen.argumentsFor(), <String>['test', '--concurrency', '2']);
    expect(codegen.argumentsFor(ci: true), <String>[
      'test',
      '--concurrency',
      '4',
    ]);
    expect(lookupTestTarget('plugin_runtime').argumentsFor(ci: true), <String>[
      'test',
      '--timeout',
      '10s',
    ]);
    expect(lookupTestTarget('git_backend').argumentsFor(ci: true), <String>[
      'test',
      '--timeout',
      '4m',
      '--concurrency',
      '1',
    ]);
  });

  test('OpenAI presentation preserves package and raw-evidence boundaries', () {
    final String workspace = File(
      'plugins/openai/pubspec.yaml',
    ).readAsStringSync();
    expect(workspace, contains('  - packages/contract\n'));
    expect(workspace, contains('  - packages/backend\n'));
    expect(workspace, contains('  - packages/frontend\n'));
    expect(workspace, isNot(contains('packages/native_activity')));
    expect(
      File('plugins/openai/packages/native_activity/pubspec.yaml').existsSync(),
      isFalse,
    );
    final String backend = File(
      'plugins/openai/packages/backend/pubspec.yaml',
    ).readAsStringSync();
    final backendManifest = loadYaml(backend) as YamlMap;
    expect(
      (backendManifest['dev_dependencies'] as YamlMap).keys,
      unorderedEquals(['plugin_builder', 'plugin_runtime', 'test']),
    );
    expect(
      (backendManifest['dependencies'] as YamlMap).keys,
      isNot(contains('plugin_builder')),
    );
    final String shared = File(
      'plugins/openai/packages/contract/pubspec.yaml',
    ).readAsStringSync();
    final String frontend = File(
      'plugins/openai/packages/frontend/pubspec.yaml',
    ).readAsStringSync();
    expect(backend, contains('  openai_contract: ^0.1.0\n'));
    const authentication =
        'plugins/openai/packages/contract/lib/chatgpt_authentication';
    expect(
      File('contract_codegen.yaml').readAsStringSync(),
      contains('  - $authentication.dart\n'),
    );
    expect(
      File('.gitignore').readAsStringSync(),
      contains('/$authentication.g.dart\n'),
    );
    for (final manifest in [backend, shared]) {
      expect(manifest, isNot(contains('flutter:')));
      expect(manifest, isNot(contains('adele_ui:')));
      expect(manifest, isNot(contains('openai_frontend:')));
    }
    expect(frontend, contains('  adele_ui: ^0.1.0\n'));
    expect(frontend, isNot(contains('openai_model_provider_backend:')));
    expect(lookupTestTarget('openai_contract').executable, 'dart');
    final String app = File('app/pubspec.yaml').readAsStringSync();
    for (final manifest in [app, backend, shared, frontend]) {
      expect(manifest, isNot(contains('openai_native_activity')));
    }
    final String activation = File(
      'app/lib/frontend/application_frontend_bootstrap.dart',
    ).readAsStringSync();
    expect(activation, contains('PreparedModelNativeActivityPresentation'));
    for (final forbidden in [
      'openAiReasoningSummaryPresentationKind',
      ...stockFrontendDescriptors['dev.adele.openai']!
          .singleWhere(
            (descriptor) =>
                descriptor['inspectionExtensionId'] ==
                'dev.adele.plugin.openai.activity-presentation',
          )
          .entries
          .where((entry) => entry.key != 'role')
          .map((entry) => entry.value as String),
      'projectOpenAi',
      'providerNativeMetadata',
      'encrypted_content',
      "['summary']",
      "['summaryParts']",
    ]) {
      expect(activation, isNot(contains(forbidden)), reason: forbidden);
    }
    for (final file in Directory(
      'plugins/openai/packages/contract/lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final String source = file.readAsStringSync();
      for (final forbidden in [
        'projectOpenAi',
        'dart:io',
        'package:flutter',
        'ModelProviderOutput',
        'ModelNativeOutput',
      ]) {
        expect(source, isNot(contains(forbidden)), reason: file.path);
      }
    }
    expect(
      File(
        'plugins/openai/packages/frontend/test/openai_activity_frontend_eval_test.dart',
      ).existsSync(),
      isTrue,
    );

    // Provider-specific raw-item interpretation must not drift into UI hosts.
    for (final directory in ['app/lib/ui', 'app/lib/frontend']) {
      for (final file in Directory(
        directory,
      ).listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final String source = file.readAsStringSync();
        for (final forbidden in [
          'openai.responses.item.v1',
          'encrypted_content',
          "['summary']",
          "['summaryParts']",
        ]) {
          expect(source, isNot(contains(forbidden)), reason: file.path);
        }
      }
    }
    for (final path in [
      'packages/ui/lib/model_native_activity_bridge.dart',
      'packages/ui/lib/model_native_activity_presentation.dart',
      'app/lib/frontend/model_native_activity_bridge.dart',
      'plugins/openai/packages/frontend/lib/openai_frontend.dart',
    ]) {
      final String source = File(path).readAsStringSync();
      for (final forbidden in [
        'ModelNativeEnvelope',
        'ModelNativeOutput',
        'ModelPort',
        'ModelProvider',
        'SessionController',
        'encrypted_content',
        'credential',
      ]) {
        expect(source, isNot(contains(forbidden)), reason: path);
      }
    }
  });
}

List<TestTarget> _targets(int count) => <TestTarget>[
  for (int index = 0; index < count; index++)
    TestTarget(
      name: '$index',
      path: '.',
      executable: 'dart',
      arguments: const <String>[],
    ),
];

Future<void> _until(bool Function() condition) async {
  while (!condition()) {
    await Future<void>.delayed(Duration.zero);
  }
}
