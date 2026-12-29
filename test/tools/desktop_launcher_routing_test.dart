import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../packages/plugin_builder/lib/plugin_builder.dart';
import '../../tools/adele.dart' as tooling;
import '../../tools/contract_artifacts.dart';
import '../../tools/test_runner.dart';
import 'support/desktop_launcher_fixture.dart';
import 'support/desktop_launcher_inputs.dart';

void main() {
  const interactions = 'adele_plugin_interactions';
  const gitHosted = 'git_desktop_tests';
  const gitHostedPath = 'plugins/git/packages/desktop_tests';
  const review =
      'plugin_interactions_test/review/prepared_diff_git_integration_test.dart';
  const workbench =
      'plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart';
  const capture =
      'plugin_interactions_test/execution/command_output_capture_integration_test.dart';
  const selectors =
      'plugin_interactions_test/configuration/model_preset_selector_interaction_test.dart';
  const retry =
      'plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart';
  const stockPortable =
      'plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart';
  const inspection =
      'plugin_interactions_test/inspection/tool_inspection_interaction_test.dart';
  const wholeAppRuns = [
    ['test'],
    ['test', 'plugin_interactions_test'],
  ];

  late DesktopLauncherFixture fixture;
  setUp(() async {
    fixture = await DesktopLauncherFixture.create();
    // Exercise local routing even when this suite itself runs in CI.
    fixture.environment.remove('CI');
    fixture.environment.remove('GITHUB_ACTIONS');
    for (final name in [
      'adele_tools',
      'git_backend',
      gitHosted,
      'adele_desktop',
    ]) {
      final target = tooling.lookupTestTarget(name);
      File(
        '${fixture.root.path}/${target.path}/${target.testDirectory}/nested/example_test.dart',
      ).createSync(recursive: true);
    }
    for (final path in [
      review,
      workbench,
      capture,
      stockPortable,
      selectors,
      retry,
      inspection,
    ]) {
      File('${fixture.root.path}/app/$path').createSync(recursive: true);
    }
  });

  const dependencyCommands = ['pub-get', 'workspace-list'];
  const generatorCompilation = [
    'compile|$codegenEntrypoint',
    'compiled|$codegenEntrypoint',
  ];
  const localPreparation = [
    'inspect-sdk',
    ...generatorCompilation,
    'generate|aot|--incremental',
  ];

  const duration = r'\d+(?:ms|\.\d+s)';
  final generationTiming = RegExp(
    '==> contract-generation \\[(done|failed), $duration\\]',
  );

  void expectTimedSummary(ProcessResult result, String prefix) {
    final output = result.stdout.toString();
    expect(generationTiming.allMatches(output).map((m) => m[1]), ['done']);
    final summary = RegExp(
      '${RegExp.escape(prefix)} elapsed $duration '
      '\\(preparation $duration, execution $duration\\)',
    );
    expect(summary.allMatches(output), hasLength(1), reason: output);
  }

  List<String> toolsAnalysis() => [
    for (final path in ['tools', 'test/tools'])
      'analyze|dart|${fixture.root.path}|--fatal-infos|$path',
  ];

  String packageAnalysis(String name) {
    final target = tooling.analysisTargets.singleWhere((t) => t.name == name);
    final runner = target.flutter ? 'flutter' : 'dart';
    return 'analyze|$runner|${fixture.root.path}/${target.path}|--fatal-infos';
  }

  List<String> fullAnalysis() => [
    ...toolsAnalysis(),
    for (final target in tooling.analysisTargets) packageAnalysis(target.name),
  ];

  void expectNoNativeBuild() {
    // Mock rustup writes its target directory rather than a command log entry.
    expect(
      Directory(
        '${fixture.root.path}/.adele/dependencies/code_forge-native',
      ).existsSync(),
      isFalse,
    );
  }

  Future<void> resolveWorkspace() async {
    final result = await fixture.invoke(['resolve-workspace']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(fixture.commands.readAsLinesSync(), [
      'inspect-sdk',
      ...dependencyCommands,
    ]);
    expect(fixture.generationArguments.existsSync(), isFalse);
    expect(
      File(
        '${fixture.root.path}/.dart_tool/adele/contracts/freshness.json',
      ).existsSync(),
      isFalse,
    );
    expectNoNativeBuild();
  }

  test(
    'test-plan runs pre-bootstrap without generating, inspecting or compiling',
    () async {
      fixture.removeBootstrapMetadata();
      Directory('${fixture.root.path}/test/tools').deleteSync(recursive: true);
      Directory(
        '${fixture.root.path}/app/plugin_interactions_test',
      ).deleteSync(recursive: true);
      Directory(
        '${fixture.root.path}/$gitHostedPath',
      ).deleteSync(recursive: true);
      final ProcessResult result = await fixture.invoke(<String>[
        'test-plan',
        '--json',
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final Map<String, Object?> plan =
          jsonDecode(result.stdout.toString()) as Map<String, Object?>;
      final entries = (plan['include']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        entries.map((item) => item['name']),
        containsAll([
          'adele_ui',
          'plugin_runtime',
          'adele_tools',
          'adele_plugin_backend_support',
          'agents_md_backend',
          'agent_configuration_contract',
          'agent_configuration_backend',
          'agent_configuration_frontend',
          'model_configuration_contract',
          'model_configuration_backend',
          'model_configuration_frontend',
          'conservative_tool_policy_backend',
          'search_tools_backend',
          'filesystem_tools_backend',
          'command_tools_backend',
          'session_evaluator_frontend',
          'local_directory_project_backend',
          'local_directory_project_frontend',
          'task_browser_frontend',
          'terminal_frontend',
          'source_editor_frontend',
        ]),
      );
      expect(entries.where((item) => item['name'] == interactions), [
        for (final shard in [1, 2, 3])
          {
            'name': interactions,
            'displayName': '$interactions ($shard/3)',
            'shard': shard,
            'shardCount': 3,
            'ciTestConcurrency': 1,
            'nativeToml': true,
            'nativeCodeEditor': true,
            'linuxDesktopDeps': false,
            'linuxPtyDeps': true,
          },
      ]);
      expect(entries.where((item) => item['name'] == 'adele_tools'), [
        for (final shard in [1, 2])
          {
            'name': 'adele_tools',
            'displayName': 'adele_tools ($shard/2)',
            'shard': shard,
            'shardCount': 2,
            'ciTestConcurrency': null,
            'nativeToml': false,
            'nativeCodeEditor': false,
            'linuxDesktopDeps': false,
            'linuxPtyDeps': false,
          },
      ]);
      expect(entries.singleWhere((entry) => entry['name'] == gitHosted), {
        'name': gitHosted,
        'displayName': gitHosted,
        'shard': null,
        'shardCount': 1,
        'ciTestConcurrency': 1,
        'nativeToml': true,
        'nativeCodeEditor': false,
        'linuxDesktopDeps': false,
        'linuxPtyDeps': false,
      });
      expect(fixture.commands.existsSync(), isFalse);
      expect(fixture.generatedContract.existsSync(), isFalse);
      expect(
        Directory('${fixture.root.path}/.dart_tool').existsSync(),
        isFalse,
      );
      expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    },
  );

  test('target discovery works before bootstrap', () async {
    fixture.removeBootstrapMetadata();
    Directory('${fixture.root.path}/test/tools').deleteSync(recursive: true);
    fixture.environment['PATH'] = '${fixture.root.path}/no-external-tools';
    Future<void> expectListing(
      List<String> arguments,
      Iterable<String> rows,
    ) async {
      final result = await fixture.invoke(arguments);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stderr, isEmpty);
      expect(
        result.stdout,
        '${rows.join('\n')}\n',
        reason: arguments.toString(),
      );
    }

    const tools = 'adele_tools\tdart\ttools\ttest/tools';
    await expectListing(
      ['analyze', '--list'],
      [
        tools,
        for (final package in tooling.analysisTargets)
          '${package.name}\t${package.flutter ? 'flutter' : 'dart'}\t${package.path}',
      ],
    );
    await expectListing(['analyze', '--list', '--filter=test/tools'], [tools]);
    // Even sharded and custom targets have one row, in local registry order.
    String row(TestTarget target) =>
        '${target.name}\t${target.executable}\t${target.path}';
    await expectListing(['test', '--list'], tooling.testTargets.map(row));
    await expectListing(
      ['test', '--list', '--filter', 'plugins/openai'],
      [
        for (final target in tooling.testTargets)
          if (target.path.startsWith('plugins/openai/')) row(target),
      ],
    );
    for (final command in ['analyze', 'test']) {
      await expectListing(
        [command, '--list', '--filter=agent.*'],
        ['No targets matched the filter.'],
      );
    }
    expect(fixture.commands.existsSync(), isFalse);
    expect(fixture.generatedContract.existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.dart_tool').existsSync(), isFalse);
  });

  test('format check remains available before bootstrap', () async {
    fixture.removeBootstrapMetadata();
    fixture.environment.remove('FLUTTER_ROOT');
    final result = await fixture.invoke(['format', '--check']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(fixture.commands.readAsLinesSync(), ['inspect-sdk', 'format-check']);
    expect(fixture.generatedContract.existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
  });

  test(
    'standalone Dart is rejected before searching PATH or preparing sources',
    () async {
      final dart = File('${fixture.sdkBin.path}/dart');
      final standalone = dart.renameSync(
        '${fixture.root.path}/standalone dart',
      );
      Link(dart.path).createSync(standalone.path);
      final result = await fixture.invoke(['bootstrap']);
      expect(result.exitCode, 1);
      expect(result.stderr, contains(standalone.path));
      expect(result.stderr, contains('bundled Dart'));
      expect(fixture.commands.existsSync(), isFalse);
      expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    },
  );

  test('missing Flutter does not fall back to PATH', () async {
    final flutter = File('${fixture.flutterRoot}/bin/flutter')..deleteSync();
    final result = await fixture.invoke(['resolve-workspace']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains(flutter.path));
    expect(fixture.commands.existsSync(), isFalse);
  });

  test('a failed Flutter inspection is not a reason to use PATH', () async {
    writeExecutableScript(
      File('${fixture.flutterRoot}/bin/flutter'),
      'exit 42',
    );
    final result = await fixture.invoke(['bootstrap']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('flutter --version --machine exited 42'));
    expect(fixture.commands.existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
  });

  test('an AOT runtime outside the bundle cannot be selected', () async {
    final runtime = File('${fixture.sdkBin.path}/dartaotruntime')..deleteSync();
    Link(runtime.path).createSync('${fixture.root.path}/bin/dartaotruntime');
    final result = await fixture.invoke(['build', 'linux']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains(runtime.path));
    expect(fixture.commands.readAsLinesSync(), ['inspect-sdk']);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
  });

  test('malformed pins fail before inspection and generation', () async {
    File('${fixture.root.path}/toolchain.json').writeAsStringSync('{');
    final result = await fixture.invoke(['generate']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('toolchain.json: invalid JSON'));
    expect(fixture.commands.existsSync(), isFalse);
  });

  test('accepts an alias for the same reported SDK root', () async {
    final alias = Link('${fixture.root.path}/sdk link')
      ..createSync(fixture.flutterRoot);
    final version = jsonDecode(fixture.sdkVersion.readAsStringSync()) as Map;
    version['flutterRoot'] = alias.path;
    fixture.sdkVersion.writeAsStringSync(jsonEncode(version));
    await resolveWorkspace();
  });

  for (final (data, diagnostic) in [
    ('{', 'invalid JSON'),
    ('[]', 'JSON object'),
    ('{}', 'flutterRoot'),
    ('{"flutterRoot": 5}', 'flutterRoot'),
    ('{"flutterRoot":"flutter sdk"}', 'flutterRoot'),
    ('{"flutterRoot":"/"}', 'flutterRoot'),
  ]) {
    test('bad machine response $data stops before native tests', () async {
      fixture.sdkVersion.writeAsStringSync(data);
      final result = await fixture.invoke([
        'test',
        '--target',
        'adele_desktop',
      ]);
      expect(result.exitCode, 1);
      expect(result.stderr, contains(diagnostic));
      expect(result.stderr, contains('toolchain.json'));
      expect(result.stderr, isNot(contains('Unhandled exception')));
      expect(fixture.commands.readAsLinesSync(), ['inspect-sdk']);
      expectNoNativeBuild();
      expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    });
  }

  test('failed discovery precedes SDK inspection even for check', () async {
    Directory('${fixture.root.path}/test/tools').deleteSync(recursive: true);
    final result = await fixture.invoke(['check']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('adele_tools'));
    expect(fixture.commands.existsSync(), isFalse);
  });

  test(
    'invalid later test target fails before generation or workers',
    () async {
      final result = await fixture.invoke([
        'test',
        '--target=adele_tools',
        '--target',
        'not-a-target',
      ]);
      expect(result.exitCode, 64);
      expect(result.stderr, contains('Unknown test target: not-a-target'));
      expect(result.stderr, contains('test --list'));
      expect(fixture.commands.existsSync(), isFalse);
      expect(fixture.generatedContract.existsSync(), isFalse);
      expect(result.stdout, isNot(contains('START test:')));
    },
  );

  test('test batch checks every discovery root before preparation', () async {
    Directory('${fixture.root.path}/test/tools').deleteSync(recursive: true);
    final result = await fixture.invoke([
      'test',
      '--target=$interactions',
      '--target=adele_tools',
    ]);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Cannot discover tests for adele_tools'));
    expect(fixture.commands.existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
  });

  test(
    'invalid focus rejects the entire request before SDK inspection',
    () async {
      const desktop = 'app/test/nested/example_test.dart';
      const tools = 'test/tools/nested/example_test.dart';
      const helper = 'test/tools/nested/helper.dart';
      const query = '$tools?name=other_test.dart';
      const outside = 'test/outside_test.dart';
      for (final path in [helper, query, outside]) {
        File('${fixture.root.path}/$path').createSync();
      }
      Link('${fixture.root.path}/test/tools/link').createSync('nested');
      for (final (target, path) in [
        (interactions, desktop),
        ('adele_desktop', 'app/$workbench'),
        ('adele_contract', 'packages/contract/test/missing_test.dart'),
        for (final invalid in [
          'test/tools/nested',
          helper,
          outside,
          'test/tools/missing_test.dart',
          'test/tools/link/example_test.dart',
          './$tools',
          '${fixture.root.path}/$tools',
          'test/tools/../tools/nested/example_test.dart',
          '$tools?line=5',
          query,
        ])
          ('adele_tools', invalid),
      ]) {
        final result = await fixture.invoke([
          'test',
          '--target=$target',
          if (target == 'adele_tools') '--file=$tools',
          '--file',
          path,
        ]);
        expect(result.exitCode, 64, reason: '$path: ${result.stderr}');
        expect(result.stderr, contains('--file'));
        expect(result.stderr, contains(target));
        expect(result.stdout, isNot(contains('START test:')));
      }
      expect(fixture.commands.existsSync(), isFalse);
      expect(fixture.generatedContract.existsSync(), isFalse);
      expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    },
  );

  test('unknown commands remain SDK-only', () async {
    fixture.removeBootstrapMetadata();
    // Unknown commands must not prepare dependencies or invoke external tools.
    fixture.environment['PATH'] = '${fixture.root.path}/no-external-tools';
    final unknown = await fixture.invoke(['not-a-command']);
    expect(unknown.exitCode, 64);
    expect(unknown.stderr, isEmpty);
    final retired = await fixture.invoke(['probe-code-editor']);
    expect(retired.exitCode, unknown.exitCode);
    expect(retired.stdout, unknown.stdout);
    expect(retired.stderr, unknown.stderr);
    expect(retired.stdout, isNot(contains('probe-code-editor')));
    expect(fixture.commands.existsSync(), isFalse);
    expect(fixture.generatedContract.existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
    expect(Directory('${fixture.root.path}/.dart_tool').existsSync(), isFalse);
    expect(File('${fixture.root.path}/pubspec.yaml').existsSync(), isFalse);
  });

  for (final arguments in [
    ['help'],
    ['--help'],
    ['prepare-code-editor', '--invalid'],
    ['prepare-rich-editor', '--invalid'],
    ['prepare-rich-editor', '--archive'],
    ['prepare-rich-editor', '--reprepare', '--reprepare'],
    ['build-code-editor-tests', '--invalid'],
    ['editor-smoke'],
    ['editor-smoke', 'linux', '--invalid'],
    ['bootstrap', '--invalid'],
    ['resolve-workspace', '--invalid'],
    ['format', '--invalid'],
    ['generate', '--check', '--check'],
    ['check', '--invalid'],
    ['analyze', '--invalid'],
    ['analyze', '--target', 'adele_contract', '--target=$interactions'],
    ['analyze', '--target=git', '--list'],
    ['analyze', '--list', '--filter'],
    ['analyze', '--target', '--ci'],
    ['build', 'linux', '--invalid'],
    ['test', '--jobs', '0'],
    ['test', '--filter=tools'],
    ['test', '--list', '--jobs=1'],
    ['test', '--list', '--filter='],
    ['test', '--list', '--filter=x', '--filter=y'],
    ['test', '--target=$interactions', '--ci', '--shard=4'],
    ['test', '--file=app/$workbench'],
    ['test', '--target=$interactions', '--name=['],
    ['test', '--target=$interactions', '--plain-name', '--ci'],
    ['test', '--target=$interactions', '--ci', '--shard=1', '--name=x'],
    ['test', '--target=adele_credential_store_native', '--plain-name=x'],
    [
      'test',
      '--target=adele_credential_store_native',
      '--file=test/tools/nested/example_test.dart',
    ],
  ]) {
    test(
      '${arguments.join(' ')} never prepares source or invokes tools',
      () async {
        final result = await fixture.invoke(arguments);
        expect(result.exitCode, arguments.first.contains('help') ? 0 : 64);
        if (arguments.first.contains('help')) {
          for (final command in ['analyze', 'test']) {
            expect(
              result.stdout,
              contains('$command --list [--filter SUBSTRING]'),
            );
          }
        }
        if (arguments.first == 'resolve-workspace') {
          expect(result.stderr, contains('resolve-workspace takes no options'));
        }
        if (arguments.first == 'analyze') {
          expect(result.stderr, contains('analyze --list'));
          expect(result.stderr, contains(arguments.last.split('=').last));
          expect(fixture.generatedContract.existsSync(), isFalse);
        }
        expect(fixture.commands.existsSync(), isFalse);
        expect(Directory('${fixture.root.path}/.adele').existsSync(), isFalse);
      },
    );
  }

  for (final arguments in [
    ['bootstrap'],
    ['resolve-workspace'],
    ['analyze'],
    ['analyze', '--target=adele_contract'],
    ['test', '--target', 'adele_tools'],
    ['build', 'linux'],
    ['run', 'linux'],
  ]) {
    for (final (command, package, file) in [
      ('prepare-code-editor', 'code_forge', 'code.dart'),
      ('prepare-rich-editor', 'appflowy_editor', 'editor.dart'),
    ]) {
      test(
        '${arguments.join(' ')} refuses altered $package before consumers',
        () async {
          final prepared = await fixture.invoke([command]);
          expect(prepared.exitCode, 0, reason: '${prepared.stderr}');
          File(
            '${fixture.root.path}/.adele/dependencies/$package/lib/$file',
          ).writeAsStringSync('tampered');
          final result = await fixture.invoke(arguments);
          expect(result.exitCode, 1);
          expect(result.stderr, contains('Stale or altered'));
          expect(fixture.commands.readAsLinesSync(), ['inspect-sdk']);
        },
      );
    }
  }

  test(
    'failed native build prevents desktop test workers and any fallback',
    () async {
      fixture.environment['ADELE_TEST_FAIL_CODEFORGE_NATIVE'] = '1';
      final result = await fixture.invoke([
        'test',
        '--target',
        'adele_desktop',
      ]);
      expect(result.exitCode, 1);
      expect(result.stderr, contains('CodeForge rustup failed (35)'));
      expect(fixture.commands.readAsLinesSync(), localPreparation);
      expect(result.stdout, isNot(contains('START test:')));
    },
  );

  test('bootstrap generates once after both dependency commands', () async {
    final result = await fixture.invoke(['bootstrap']);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(fixture.commands.readAsLinesSync(), [
      'inspect-sdk',
      ...dependencyCommands,
      'generate|dart',
    ]);
    fixture.expectGenerationArguments();
    expect(
      fixture.generatedContract.readAsStringSync(),
      'generated contracts\n',
    );
  });

  for (final command in ['bootstrap', 'resolve-workspace']) {
    for (final dependency in dependencyCommands) {
      test('$command stops on $dependency failure', () async {
        fixture.environment['ADELE_TEST_FAIL_DEPENDENCY'] = dependency;
        final result = await fixture.invoke([command]);
        expect(result.exitCode, 19);
        expect(fixture.commands.readAsLinesSync(), [
          'inspect-sdk',
          'pub-get',
          if (dependency == 'workspace-list') 'workspace-list',
        ]);
        expect(fixture.generationArguments.existsSync(), isFalse);
        expect(fixture.generatedContract.existsSync(), isFalse);
      });
    }
  }

  test(
    'resolve leaves missing output for the selected CI test to generate',
    () async {
      await resolveWorkspace();
      expect(fixture.generatedContract.existsSync(), isFalse);

      final result = await fixture.invoke([
        'test',
        '--target',
        'adele_tools',
        '--ci',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        ...dependencyCommands,
        'inspect-sdk',
        'generate|dart',
        'test|dart|${fixture.root.path}',
      ]);
      fixture.expectGenerationArguments();
      expect(
        fixture.generatedContract.readAsStringSync(),
        fixture.contractSource.readAsStringSync(),
      );
      expect(result.stdout, contains('==> START test: adele_tools'));
      expectTimedSummary(result, 'TEST SUMMARY: total 1, passed 1, failed 0,');
      expect(fixture.toolsTestArguments.readAsLinesSync(), [
        'test',
        'test/tools',
      ]);
      expectNoNativeBuild();
    },
  );

  test(
    'resolve leaves stale output for analyze to refresh before every analyzer',
    () async {
      fixture.generatedContract.writeAsStringSync('stale contract');
      fixture.generatedContract.setLastModifiedSync(DateTime.utc(2000));
      final modified = fixture.generatedContract.lastModifiedSync();
      await resolveWorkspace();
      expect(fixture.generatedContract.readAsStringSync(), 'stale contract');
      expect(fixture.generatedContract.lastModifiedSync(), modified);

      const changedContract = 'changed since workspace resolution\n';
      fixture.contractSource.writeAsStringSync(changedContract);
      final result = await fixture.invoke(['analyze']);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        ...dependencyCommands,
        ...localPreparation,
        ...fullAnalysis(),
      ]);
      fixture.expectGenerationArguments(['--incremental'], true);
      expect(fixture.generatedContract.readAsStringSync(), changedContract);
    },
  );

  const frontend = 'chat_strategy_frontend';
  const contract = 'adele_contract';

  test('CI analysis and unflagged CI tests need no cached tools', () async {
    File('${fixture.sdkBin.path}/dartaotruntime').deleteSync();
    fixture.environment['CI'] = 'true';
    final analysis = await fixture.invoke(['analyze']);
    expect(analysis.exitCode, 0, reason: '${analysis.stderr}');
    fixture.environment.remove('CI');
    fixture.environment['GITHUB_ACTIONS'] = 'true';
    final tests = await fixture.invoke(['test', '--target=$contract']);
    expect(tests.exitCode, 0, reason: '${tests.stderr}');
    expect(fixture.commands.readAsLinesSync(), [
      'inspect-sdk',
      'generate|dart',
      ...fullAnalysis(),
      'inspect-sdk',
      'generate|dart',
      'test|dart|${fixture.root.path}/packages/contract',
    ]);
  });

  test(
    'local validation shares only the generator with desktop builds',
    () async {
      final analysis = await fixture.invoke(['analyze', '--target=$contract']);
      expect(analysis.exitCode, 0, reason: '${analysis.stderr}');
      expect(fixture.publishedFiles(), hasLength(2));
      fixture.expectNoPublishedInstallations();
      fixture.changeSource(gitEntrypoint);
      fixture.changeSource('test/tools/nested/example_test.dart');
      final tests = await fixture.invoke([
        'test',
        '--target=adele_tools',
        '--file=test/tools/nested/example_test.dart',
      ]);
      expect(tests.exitCode, 0, reason: '${tests.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        ...localPreparation,
        packageAnalysis(contract),
        'inspect-sdk',
        'generate|aot|--incremental',
        'test|dart|${fixture.root.path}',
      ]);
      fixture.expectGenerationArguments(['--incremental'], true);
      await fixture.prepare();
      expect(fixture.toolCompilations(), [workerEntrypoint]);
    },
  );

  test(
    'damaged generator cannot run or fall back after a failed rebuild',
    () async {
      const args = ['analyze', '--target=$contract'];
      final cold = await fixture.invoke(args);
      expect(cold.exitCode, 0, reason: '${cold.stderr}');
      fixture
          .componentArtifact('contract-codegen-compilation')
          .writeAsStringSync('damaged');
      fixture.commands.deleteSync();
      fixture.environment['ADELE_TEST_FAIL_ENTRYPOINT'] = codegenEntrypoint;
      final retry = await fixture.invoke(args);
      expect(retry.exitCode, 17, reason: '${retry.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        'compile|$codegenEntrypoint',
      ]);
    },
  );

  test(
    'generator-only preparation fences its inputs before running consumers',
    () async {
      File('${fixture.root.path}/$workerEntrypoint').deleteSync();
      Directory(
        '${fixture.flutterRoot}/bin/cache/artifacts',
      ).deleteSync(recursive: true);
      fixture.environment['ADELE_TEST_MUTATE_TOOL_DURING_GENERATION'] =
          transitiveSource;
      final failed = await fixture.invoke(['test', '--target=$contract']);
      expect(failed.exitCode, 1, reason: '${failed.stderr}');
      expect(failed.stderr, contains('Build tool inputs or artifacts changed'));
      expect(fixture.commands.readAsLinesSync(), localPreparation);
      expect(fixture.publishedFiles(), isEmpty);
    },
  );

  for (final (arguments, names) in [
    (['--target', frontend], [frontend]),
    (['--target=adele_tools'], ['adele_tools']),
    (
      ['--target', frontend, '--target=$contract', '--target=$frontend'],
      [frontend, contract],
    ),
  ]) {
    test(
      'analyze ${arguments.join(' ')} generates once and runs only selected checks',
      () async {
        final result = await fixture.invoke(['analyze', ...arguments]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(fixture.commands.readAsLinesSync(), [
          ...localPreparation,
          for (final name in names)
            if (name == 'adele_tools')
              ...toolsAnalysis()
            else
              packageAnalysis(name),
        ]);
        fixture.expectGenerationArguments(['--incremental'], true);
        expectTimedSummary(result, 'ANALYZE TIMING:');
        expectNoNativeBuild();
      },
    );
  }

  test(
    'analyzer failure retains diagnostics and exit code and stops later work',
    () async {
      final package = tooling.analysisTargets.singleWhere(
        (t) => t.name == frontend,
      );
      fixture.environment['ADELE_TEST_FAIL_ANALYZER'] =
          '${fixture.root.path}/${package.path}';
      final result = await fixture.invoke([
        'analyze',
        '--target=$contract',
        '--target=$frontend',
        '--target=adele_tools',
      ]);
      expect(result.exitCode, 42);
      expect(result.stderr, contains('analyzer diagnostic'));
      expect(result.stderr, contains('FAILED: $frontend exited with code 42.'));
      expectTimedSummary(result, 'ANALYZE TIMING:');
      expect(fixture.commands.readAsLinesSync(), [
        ...localPreparation,
        packageAnalysis(contract),
        packageAnalysis(frontend),
      ]);
    },
  );

  test(
    'resolved interaction CI supplies CodeForge and runs only its directory',
    () async {
      await resolveWorkspace();
      final result = await fixture.invoke([
        'test',
        '--target',
        interactions,
        '--ci',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        ...dependencyCommands,
        'inspect-sdk',
        'generate|dart',
        'test|flutter|${fixture.root.path}/app',
      ]);
      expect(fixture.appTestInvocations(), [
        ['test', '--concurrency', '1', 'plugin_interactions_test'],
      ]);
    },
  );

  test(
    'focused tools pass a file link and regex once, without retry on failure',
    () async {
      const linked = 'test/tools/linked suite_test.dart';
      Link(
        '${fixture.root.path}/$linked',
      ).createSync('nested/example_test.dart');
      const pattern = r'^no match (a|b)={1,2}$';
      fixture.environment['ADELE_TEST_FAIL_TOOLS'] = '1';
      final result = await fixture.invoke([
        'test',
        '--target=adele_tools',
        '--file',
        linked,
        '--name=$pattern',
      ]);
      expect(result.exitCode, 39, reason: '${result.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        ...localPreparation,
        'test|dart|${fixture.root.path}',
      ]);
      expect(fixture.toolsTestArguments.readAsLinesSync(), [
        'test',
        '--name=$pattern',
        linked,
      ]);
      expect(result.stdout, contains('==> FAIL test: adele_tools (focused)'));
      expectTimedSummary(
        result,
        'FOCUSED TEST SUMMARY: total 1, passed 0, failed 1,',
      );
      expect(
        result.stderr,
        'FAILED TEST TARGETS:\n  adele_tools (focused) (exit 39)\n',
      );
      expectNoNativeBuild();
    },
  );

  for (final flag in ['--plain-name', '--name']) {
    test('$flag keeps SDK options attached before explicit files', () async {
      const tools = 'test/tools/nested/example_test.dart';
      final dart = await fixture.invoke([
        'test',
        '--target=adele_tools',
        '$flag=--suppress-analytics',
        '--file=$tools',
      ]);
      expect(dart.exitCode, 0, reason: '${dart.stderr}');
      expect(fixture.toolsTestArguments.readAsLinesSync(), [
        'test',
        '$flag=--suppress-analytics',
        tools,
      ]);

      final flutter = await fixture.invoke([
        'test',
        '--target=$interactions',
        '--ci',
        '$flag=--enable-analytics',
        '--file=app/$workbench',
        '--file=app/$retry',
      ]);
      expect(flutter.exitCode, 0, reason: '${flutter.stderr}');
      expect(fixture.appTestInvocations(), [
        [
          'test',
          '--concurrency',
          '1',
          '$flag=--enable-analytics',
          workbench,
          retry,
        ],
      ]);
    });
  }

  test(
    'focused desktop CI keeps serial execution and first-requested order',
    () async {
      const first = 'test/z_test.dart';
      const second = 'test/nested/example_test.dart';
      File('${fixture.root.path}/app/$first').createSync();
      final result = await fixture.invoke([
        'test',
        '--target',
        'adele_desktop',
        '--ci',
        '--file=app/$first',
        '--file',
        'app/$second',
        '--file',
        'app/$first',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(fixture.appTestInvocations(), [
        ['test', '--concurrency', '1', first, second],
      ]);
      const label = 'adele_desktop (focused)';
      expect(
        result.stdout,
        contains('==> SELECT test: $label (2 files)\n  $first\n  $second\n'),
      );
      expect(result.stdout, contains('==> PASS test: $label'));
      expect(fixture.nativeBuildDirectories.readAsLinesSync(), hasLength(1));
    },
  );

  test(
    'name-only focus keeps alternate discovery roots and full native requirements',
    () async {
      // Even when every discovered file is exempt, a name is not a file audit.
      for (final file in [review, workbench]) {
        File('${fixture.root.path}/app/$file').deleteSync();
      }
      for (final (target, root) in [
        (interactions, 'plugin_interactions_test'),
        ('adele_tools', 'test/tools'),
      ]) {
        final result = await fixture.invoke([
          'test',
          '--target=$target',
          '--name',
          '^case',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(result.stdout, contains('==> START test: $target (focused)'));
        final expected = ['test', '--name=^case', root];
        if (target == interactions) {
          expect(fixture.appTestInvocations(), [expected]);
        } else {
          expect(fixture.toolsTestArguments.readAsLinesSync(), expected);
        }
      }
      expect(fixture.nativeBuildDirectories.readAsLinesSync(), hasLength(1));
    },
  );

  for (final needsEditor in [false, true]) {
    test(
      'focused interaction files and literal (CodeForge=$needsEditor)',
      () async {
        const literal = r'  paste: a=[b, c? $  ';
        final files = [retry, needsEditor ? workbench : capture];
        if (!needsEditor) {
          fixture.environment['ADELE_TEST_FAIL_CODEFORGE_NATIVE'] = '1';
          fixture.environment['ADELE_TEST_EXPECT_NO_CODEFORGE'] = '1';
        }
        final result = await fixture.invoke([
          'test',
          '--target=$interactions',
          '--plain-name',
          literal,
          for (final file in files) '--file=app/$file',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(fixture.commands.readAsLinesSync(), [
          ...localPreparation,
          'test|flutter|${fixture.root.path}/app',
        ]);
        expect(fixture.appTestInvocations(), [
          ['test', '--plain-name=$literal', ...files],
        ]);
        expect(result.stdout, contains('  --plain-name "$literal"'));
        if (!needsEditor) expectNoNativeBuild();
      },
    );
  }

  test(
    'focused workbench stops on native failure and preserves worker exit',
    () async {
      const arguments = [
        'test',
        '--target=$interactions',
        '--file=app/$workbench',
        '--plain-name=one Run',
      ];
      fixture.environment['ADELE_TEST_FAIL_CODEFORGE_NATIVE'] = '1';
      final failed = await fixture.invoke(arguments);
      expect(failed.exitCode, 1);
      expect(failed.stderr, contains('CodeForge rustup failed (35)'));
      expect(failed.stdout, isNot(contains('START test:')));
      expect(fixture.appTestInvocations(), isEmpty);

      fixture.environment.remove('ADELE_TEST_FAIL_CODEFORGE_NATIVE');
      fixture.environment['ADELE_TEST_FAIL_INTERACTION'] = '1';
      final result = await fixture.invoke(arguments);
      expect(result.exitCode, 36, reason: '${result.stderr}');
      expect(fixture.appTestInvocations(), [
        ['test', '--plain-name=one Run', workbench],
      ]);
    },
  );

  for (final (shard, files, needsEditor) in [
    (1, [review], true),
    (2, [workbench, selectors, inspection], true),
    (3, [stockPortable, capture, retry], false),
  ]) {
    test(
      'interaction CI shard $shard/3 runs its files (CodeForge=$needsEditor)',
      () async {
        if (!needsEditor) {
          fixture.environment['ADELE_TEST_FAIL_CODEFORGE_NATIVE'] = '1';
          fixture.environment['ADELE_TEST_EXPECT_NO_CODEFORGE'] = '1';
        }
        final result = await fixture.invoke([
          'test',
          '--target=$interactions',
          '--ci',
          '--shard=$shard',
        ]);
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(fixture.commands.readAsLinesSync(), [
          'inspect-sdk',
          'generate|dart',
          'test|flutter|${fixture.root.path}/app',
        ]);
        expect(fixture.appTestInvocations(), [
          ['test', '--concurrency', '1', ...files],
        ]);
        if (!needsEditor) expectNoNativeBuild();
      },
    );
  }

  test(
    'new file on an otherwise exempt shard requires a working build',
    () async {
      const added =
          'plugin_interactions_test/z/durable_chat_openai_retry_interaction_test.dart';
      File('${fixture.root.path}/app/$added').createSync(recursive: true);
      fixture.environment['ADELE_TEST_FAIL_CODEFORGE_NATIVE'] = '1';
      final result = await fixture.invoke([
        'test',
        '--target=$interactions',
        '--ci',
        '--shard=3',
      ]);
      expect(result.exitCode, 1);
      expect(
        result.stdout,
        contains('  $stockPortable\n  $capture\n  $retry\n  $added\n'),
      );
      expect(result.stderr, contains('CodeForge rustup failed (35)'));
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        'generate|dart',
      ]);
      expect(result.stdout, isNot(contains('START test:')));
    },
  );

  test(
    'normal product workbench supplies CodeForge without Diff/Git',
    () async {
      // Workbench is the only native consumer in this fixture. The mock
      // Flutter worker requires the built library and its loader directory.
      final app = Directory('${fixture.root.path}/app');
      File('${app.path}/$review').deleteSync();
      final target = tooling.lookupTestTarget(interactions);
      final shards = partitionTestFiles(
        app,
        target.ciShards,
        testDirectory: target.testDirectory,
        costs: target.ciTestFileCosts,
      );
      final shard = shards.indexWhere((files) => files.contains(workbench)) + 1;
      final admitted = await fixture.invoke([
        'test',
        '--target=$interactions',
        '--ci',
        '--shard=$shard',
      ]);
      expect(
        admitted.exitCode,
        0,
        reason: '${admitted.stdout}\n${admitted.stderr}',
      );
      expect(fixture.appTestInvocations(), [
        ['test', '--concurrency', '1', ...shards[shard - 1]],
      ]);
    },
  );

  test('tools CI shards pass only their selected paths to root Dart', () async {
    final target = tooling.lookupTestTarget('adele_tools');
    final heavy = target.ciTestFileCosts!.entries
        .firstWhere((entry) => entry.value > 1)
        .key;
    const existing = 'test/tools/nested/example_test.dart';
    const added = 'test/tools/new directory/deep/unhinted_test.dart';
    for (final path in [
      heavy,
      added,
      'test/tools/helper.dart',
      'test/other_test.dart',
    ]) {
      File('${fixture.root.path}/$path').createSync(recursive: true);
    }
    // A single measured suite outweighs either unhinted file. No production
    // partition result is used as the oracle for the worker's argv.
    final shards = [
      [heavy],
      [existing, added],
    ];
    for (final (index, files) in shards.indexed) {
      final shard = index + 1;
      if (shard == 2) fixture.environment['ADELE_TEST_FAIL_TOOLS'] = '1';
      final result = await fixture.invoke([
        'test',
        '--target=adele_tools',
        '--ci',
        '--shard=$shard',
      ]);
      expect(result.exitCode, shard == 1 ? 0 : 39, reason: '${result.stderr}');
      expect(fixture.toolsTestArguments.readAsLinesSync(), ['test', ...files]);
      final label = 'adele_tools ($shard/2)';
      expect(
        result.stdout,
        contains(
          [
            '==> SELECT test: $label (${files.length} files)',
            for (final file in files) '  $file',
          ].join('\n'),
        ),
      );
      expect(result.stdout, contains('==> START test: $label'));
      if (shard == 2) {
        expect(result.stderr, 'FAILED TEST TARGETS:\n  $label (exit 39)\n');
      }
    }
    expect(fixture.commands.readAsLinesSync(), [
      for (final _ in shards) ...[
        'inspect-sdk',
        'generate|dart',
        'test|dart|${fixture.root.path}',
      ],
    ]);
    expectNoNativeBuild();
  });

  test('desktop CI shard keeps selection and native loader', () async {
    final target = tooling.lookupTestTarget('adele_desktop');
    final app = Directory('${fixture.root.path}/${target.path}');
    for (var i = 0; i < target.ciShards; i++) {
      File(
        '${app.path}/${target.testDirectory}/nested/case_${i}_test.dart',
      ).createSync();
    }
    final shards = partitionTestFiles(
      app,
      target.ciShards,
      testDirectory: target.testDirectory,
      costs: target.ciTestFileCosts,
    );
    final result = await fixture.invoke([
      'test',
      '--target=${target.name}',
      '--ci',
      '--shard=${target.ciShards}',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    expect(fixture.commands.readAsLinesSync(), [
      'inspect-sdk',
      'generate|dart',
      'test|flutter|${app.path}',
    ]);
    expect(fixture.appTestInvocations(), [
      ['test', '--concurrency', '1', ...shards.last],
    ]);
  });

  for (final (label, plugin) in [
    ('Diff', 'diff_viewer'),
    ('Session Evaluator', 'session_evaluator'),
  ]) {
    test(
      '$label frontend CI runs its package without building CodeForge',
      () async {
        final result = await fixture.invoke([
          'test',
          '--target=${plugin}_frontend',
          '--ci',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(fixture.commands.readAsLinesSync(), [
          'inspect-sdk',
          'generate|dart',
          'test|flutter|${fixture.root.path}/plugins/$plugin/packages/frontend',
        ]);
        expectNoNativeBuild();
      },
    );
  }

  for (final ci in [false, true]) {
    test(
      'Git hosted tests run the whole package without CodeForge (ci=$ci)',
      () async {
        final result = await fixture.invoke([
          'test',
          '--target=$gitHosted',
          if (ci) '--ci',
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(fixture.commands.readAsLinesSync(), [
          if (ci) ...['inspect-sdk', 'generate|dart'] else ...localPreparation,
          'test|flutter|${fixture.root.path}/$gitHostedPath',
        ]);
        expect(fixture.gitHostedArguments.readAsLinesSync(), [
          'test',
          if (ci) ...['--concurrency', '1'],
        ]);
        expectNoNativeBuild();
      },
    );
  }

  test(
    'test batch prepares once and runs only requested workers in order',
    () async {
      final result = await fixture.invoke([
        'test',
        '--target',
        gitHosted,
        '--target=$interactions',
        '--target=adele_tools',
        '--target=$gitHosted',
        '--target=adele_desktop',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(fixture.commands.readAsLinesSync(), [
        ...localPreparation,
        'test|flutter|${fixture.root.path}/$gitHostedPath',
        'test|flutter|${fixture.root.path}/app',
        'test|dart|${fixture.root.path}',
        'test|flutter|${fixture.root.path}/app',
      ]);
      expect(fixture.nativeBuildDirectories.readAsLinesSync(), hasLength(1));
      expect(fixture.gitHostedArguments.readAsLinesSync(), ['test']);
      expect(fixture.appTestInvocations(), unorderedEquals(wholeAppRuns));
      expect(fixture.toolsTestArguments.readAsLinesSync(), [
        'test',
        'test/tools',
      ]);
      expectTimedSummary(result, 'TEST SUMMARY: total 4, passed 4, failed 0,');
    },
  );

  test(
    'test batch reports all failures and returns the first exit code',
    () async {
      fixture.environment['ADELE_TEST_FAIL_CREDENTIAL_NATIVE'] = '1';
      fixture.environment['ADELE_TEST_FAIL_TOOLS'] = '1';
      final result = await fixture.invoke([
        'test',
        '--target=adele_credential_store_native',
        '--target=adele_tools',
        '--target=$contract',
      ]);
      expect(result.exitCode, 37, reason: '${result.stderr}');
      expect(
        result.stderr,
        'FAILED TEST TARGETS:\n'
        '  adele_credential_store_native (exit 37)\n'
        '  adele_tools (exit 39)\n',
      );
      expect(result.stdout, contains('==> PASS test: $contract'));
      expectTimedSummary(result, 'TEST SUMMARY: total 3, passed 1, failed 2,');
      expectNoNativeBuild();
    },
  );

  for (final targetName in [
    'adele_tools',
    'adele_desktop',
    interactions,
    'adele_credential_store_native',
    null,
  ]) {
    test('test ${targetName ?? 'all'} generates once before workers', () async {
      final result = await fixture.invoke([
        'test',
        if (targetName != null) ...[
          '--target',
          targetName,
        ] else ...[
          '--jobs',
          '2',
        ],
      ]);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      final targets = targetName == null
          ? tooling.testTargets
          : [tooling.lookupTestTarget(targetName)];
      final recorded = fixture.commands.readAsLinesSync();
      expect(recorded.take(localPreparation.length), localPreparation);
      expect(
        recorded.skip(localPreparation.length),
        unorderedEquals([
          for (final target in targets)
            'test|${target.executable}|${fixture.root.path}${target.path == '.' ? '' : '/${target.path}'}'
                '${target.name == 'adele_credential_store_native' ? '|${target.arguments.join(' ')}' : ''}',
        ]),
      );
      expect(
        result.stdout
            .toString()
            .split('\n')
            .where((line) => line.startsWith('==> START test:')),
        unorderedEquals([
          for (final target in targets) '==> START test: ${target.name}',
        ]),
      );
      if (targetName == null) {
        expect(fixture.appTestInvocations(), unorderedEquals(wholeAppRuns));
        expect(fixture.nativeBuildDirectories.readAsLinesSync(), hasLength(1));
      } else if (targetName == interactions) {
        expect(fixture.appTestInvocations(), [
          ['test', 'plugin_interactions_test'],
        ]);
      }
      if (targetName == null || targetName == 'adele_tools') {
        expect(fixture.toolsTestArguments.readAsLinesSync(), [
          'test',
          'test/tools',
        ]);
      }
      fixture.expectGenerationArguments(['--incremental'], true);
    });
  }

  test('test all propagates a simulated native credential failure', () async {
    fixture.environment['ADELE_TEST_FAIL_CREDENTIAL_NATIVE'] = '1';
    final result = await fixture.invoke(['test', '--jobs', '2']);
    expect(result.exitCode, 37, reason: '${result.stdout}\n${result.stderr}');
    expect(
      result.stderr,
      'FAILED TEST TARGETS:\n  adele_credential_store_native (exit 37)\n',
    );
    final recorded = fixture.commands.readAsLinesSync();
    expect(recorded.take(localPreparation.length), localPreparation);
    expect(
      recorded.skip(localPreparation.length),
      unorderedEquals([
        for (final target in tooling.testTargets)
          'test|${target.executable}|${fixture.root.path}${target.path == '.' ? '' : '/${target.path}'}'
              '${target.name == 'adele_credential_store_native' ? '|${target.arguments.join(' ')}' : ''}',
      ]),
    );
    expectTimedSummary(
      result,
      'TEST SUMMARY: total ${tooling.testTargets.length}, '
      'passed ${tooling.testTargets.length - 1}, failed 1,',
    );
    fixture.expectGenerationArguments(['--incremental'], true);
  });

  for (final (name, failure, code) in [
    (interactions, 'ADELE_TEST_FAIL_INTERACTION', 36),
    (gitHosted, 'ADELE_TEST_FAIL_GIT_HOSTED', 38),
  ]) {
    test(
      'check runs both app categories and hosted Git, propagating a $name failure',
      () async {
        fixture.generatedContract.writeAsStringSync(
          fixture.contractSource.readAsStringSync(),
        );
        fixture.environment[failure] = '1';
        final result = await fixture.invoke(['check']);
        expect(
          result.exitCode,
          code,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(result.stdout, contains('==> PASS test: adele_desktop ('));
        final output = result.stdout.toString();
        // The initial --check and the two validation phases each generate once.
        expect(generationTiming.allMatches(output), hasLength(3));
        expect(
          fixture.commands.readAsLinesSync().where(
            (s) => s.startsWith('generate|'),
          ),
          ['generate|dart|--check', 'generate|dart', 'generate|dart'],
        );
        expect('ANALYZE TIMING: elapsed '.allMatches(output), hasLength(1));
        expect('TEST SUMMARY:'.allMatches(output), hasLength(1));
        expect(
          fixture.commands.readAsLinesSync().where(
            (line) => line == 'inspect-sdk',
          ),
          hasLength(1),
        );
        expect(
          fixture.commands.readAsLinesSync().where(
            (line) => line.startsWith('analyze|'),
          ),
          fullAnalysis(),
        );
        expect(result.stderr, 'FAILED TEST TARGETS:\n  $name (exit $code)\n');
        expect(fixture.appTestInvocations(), unorderedEquals(wholeAppRuns));
        expect(fixture.nativeBuildDirectories.readAsLinesSync(), hasLength(1));
        expect(fixture.gitHostedArguments.readAsLinesSync(), ['test']);
        expect(fixture.toolsTestArguments.readAsLinesSync(), [
          'test',
          'test/tools',
        ]);
      },
    );
  }

  for (final (arguments, code) in [
    (['tools/adele.dart', 'unexpected-native-command'], 99),
    (['tools/adele.dart', 'test-credential-store-native', '--unexpected'], 97),
  ]) {
    test('mock dart rejects ${arguments.join(' ')}', () async {
      final result = await Process.run(
        '${fixture.sdkBin.path}/dart',
        arguments,
        workingDirectory: fixture.root.path,
        environment: {
          ...fixture.environment,
          'FLUTTER_ROOT': fixture.flutterRoot,
          'PATH': '${fixture.flutterRoot}/bin:${fixture.environment['PATH']}',
        }..remove('FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR'),
        includeParentEnvironment: false,
      );
      expect(result.exitCode, code);
      expect(fixture.commands.existsSync(), isFalse);
      expect(fixture.generatedContract.existsSync(), isFalse);
    });
  }

  test(
    'generate materializes and --check verifies without rewriting',
    () async {
      final result = await fixture.invoke(['generate']);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        'generate|dart',
      ]);
      fixture.expectGenerationArguments();
      expect(
        fixture.generatedContract.readAsStringSync(),
        'generated contracts\n',
      );
      fixture.generatedContract.setLastModifiedSync(DateTime.utc(2000));
      final modified = fixture.generatedContract.lastModifiedSync();

      final checked = await fixture.invoke(['generate', '--check']);
      expect(checked.exitCode, 0, reason: checked.stderr.toString());
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        'generate|dart',
        'inspect-sdk',
        'generate|dart|--check',
      ]);
      fixture.expectGenerationArguments(['--check']);
      expect(
        fixture.generatedContract.readAsStringSync(),
        'generated contracts\n',
      );
      expect(fixture.generatedContract.lastModifiedSync(), modified);
    },
  );

  for (final command in [
    <String>['generate', '--check'],
    <String>['check'],
  ]) {
    for (final stale in [false, true]) {
      test(
        '${command.join(' ')} does not repair ${stale ? 'stale' : 'missing'} outputs',
        () async {
          if (stale) {
            fixture.generatedContract.writeAsStringSync('stale contract');
          }
          final result = await fixture.invoke(command);
          expect(result.exitCode, 31);
          expect(
            result.stderr,
            contains('contract outputs are missing or stale'),
          );
          expect(fixture.commands.readAsLinesSync(), [
            'inspect-sdk',
            'generate|dart|--check',
          ]);
          fixture.expectGenerationArguments(['--check']);
          if (stale) {
            expect(
              fixture.generatedContract.readAsStringSync(),
              'stale contract',
            );
          } else {
            expect(fixture.generatedContract.existsSync(), isFalse);
          }
        },
      );
    }
  }

  test(
    'clean-contracts forwards only --clean without generating first',
    () async {
      fixture.generatedContract.writeAsStringSync('stale contract');
      final result = await fixture.invoke(['clean-contracts']);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(fixture.commands.readAsLinesSync(), [
        'inspect-sdk',
        'generate|dart|--clean',
      ]);
      fixture.expectGenerationArguments(['--clean']);
      expect(fixture.generatedContract.existsSync(), isFalse);
    },
  );

  for (final target in ['macos', 'windows']) {
    for (final command in ['run', 'build']) {
      test(
        '$command $target generates once with bundled Dart before Flutter',
        () async {
          final result = await fixture.invoke([command, target]);
          expect(result.exitCode, 0, reason: result.stderr.toString());
          expect(fixture.commands.readAsLinesSync(), [
            'inspect-sdk',
            'generate|dart',
            'flutter-launch',
          ]);
          fixture.expectGenerationArguments();
          expect(fixture.launchArguments.readAsLinesSync(), [
            command,
            if (command == 'run') '-d',
            target,
            '--debug',
          ]);
        },
      );
    }
  }

  for (final arguments in <List<String>>[
    ['bootstrap'],
    ['analyze'],
    ['analyze', '--target=$frontend', '--target=$contract'],
    ['test', '--target', 'adele_tools'],
    ['test', '--target', 'adele_desktop', '--ci'],
    ['test', '--jobs', '2'],
    ['run', 'linux'],
    ['build', 'linux'],
    ['run', 'macos'],
    ['build', 'windows'],
    ['smoke', 'linux'],
  ]) {
    final resolveFirst =
        arguments.first == 'analyze' || arguments.contains('--ci');
    test(
      '${resolveFirst ? 'resolve-workspace then ' : ''}${arguments.join(' ')} stops consumers on generation failure',
      () async {
        final desktop =
            arguments.contains('linux') && arguments.first != 'smoke';
        final local =
            arguments.first == 'analyze' ||
            arguments.first == 'test' && !arguments.contains('--ci');
        final incremental = desktop || local;
        fixture.environment['ADELE_TEST_FAIL_GENERATION'] = '1';
        // Even retained output must not let consumers bypass failed generation.
        fixture.generatedContract.writeAsStringSync('retained contract');
        if (resolveFirst) await resolveWorkspace();
        if (arguments.first == 'smoke') {
          fixture.environment.addAll({
            'ADELE_DEVELOPMENT_REPOSITORY_ROOT': fixture.root.path,
            'ADELE_DEVELOPMENT_PLUGIN_DIRECTORY':
                '${fixture.root.path}/plugins/workspace_demo',
            'ADELE_DEVELOPMENT_DIRECTORY': '${fixture.root.path}/development',
          });
        }
        final result = await fixture.invoke(arguments);
        expect(result.exitCode, 29);
        expect(result.stdout, contains('contract generator output'));
        final output = result.stdout.toString();
        expect(generationTiming.allMatches(output).map((m) => m[1]), [
          'failed',
        ]);
        expect(output, isNot(contains('TEST SUMMARY:')));
        expect(output, isNot(contains('ANALYZE TIMING:')));
        expect(result.stderr, contains('contract generator failed'));
        expect(
          result.stderr,
          contains('contract-generation failed with exit code 29'),
        );
        expect(fixture.commands.readAsLinesSync(), [
          'inspect-sdk',
          if (arguments.first == 'bootstrap' || resolveFirst)
            ...dependencyCommands,
          if (resolveFirst) 'inspect-sdk',
          if (desktop) ...toolCompilationEvents,
          if (local) ...generatorCompilation,
          incremental ? 'generate|aot|--incremental' : 'generate|dart',
        ]);
        fixture.expectGenerationArguments([
          if (incremental) '--incremental',
        ], incremental);
        expect(result.stdout, isNot(contains('START test:')));
        if (resolveFirst) expectNoNativeBuild();
        expect(
          fixture.generatedContract.readAsStringSync(),
          'retained contract',
        );
        expect(fixture.launchArguments.existsSync(), isFalse);
        expect(fixture.frontendArguments.existsSync(), isFalse);
        fixture.expectNoPublishedInstallations();
      },
    );
  }

  test('generation failure retains structured process diagnostics', () async {
    final dart = File('${fixture.root.path}/bin/failing-dart');
    writeExecutableScript(dart, '''
printf 'generator stdout'
printf 'generator stderr' >&2
exit 27
''');
    try {
      await runContractCodegen(
        repositoryRoot: fixture.root,
        dartExecutable: dart.path,
        environment: fixture.environment,
        options: ['--check'],
      );
      fail('Expected generation to fail.');
    } on PluginBuildFailure catch (failure) {
      expect(
        failure.message,
        contains('contract-generation failed with exit code 27'),
      );
      final diagnostic = failure.diagnostic!;
      expect(diagnostic.stage, 'contract-generation');
      expect(diagnostic.command, [
        dart.path,
        'run',
        codegenEntrypoint,
        '--check',
      ]);
      expect(diagnostic.workingDirectory, fixture.root.path);
      expect(diagnostic.exitCode, 27);
      expect(diagnostic.stdoutText, 'generator stdout');
      expect(diagnostic.stderrText, 'generator stderr');
    }
  });

  test('generation process start failure is a PluginBuildFailure', () async {
    await expectLater(
      runContractCodegen(
        repositoryRoot: fixture.root,
        dartExecutable: '${fixture.root.path}/missing-dart',
        environment: fixture.environment,
      ),
      throwsA(
        isA<PluginBuildFailure>().having(
          (failure) => failure.message,
          'message',
          contains('contract-generation could not start'),
        ),
      ),
    );
    expect(fixture.commands.existsSync(), isFalse);
  });

  test(
    'Linux smoke builds the tool entrypoint and runs the matching bundle',
    () async {
      final developmentEnvironment = <String, String>{
        'ADELE_DEVELOPMENT_REPOSITORY_ROOT': fixture.root.path,
        'ADELE_DEVELOPMENT_PLUGIN_DIRECTORY':
            '${fixture.root.path}/plugins/workspace_demo',
        'ADELE_DEVELOPMENT_DIRECTORY': '${fixture.root.path}/development',
      };
      fixture.environment.addAll(developmentEnvironment);
      for (final (flag, mode) in [
        (null, 'profile'),
        ('--debug', 'profile'),
        ('--profile', 'profile'),
        ('--release', 'release'),
      ]) {
        final executable = File(
          '${fixture.root.path}/app/build/linux/x64/$mode/bundle/adele_desktop',
        );
        executable.parent.createSync(recursive: true);
        writeExecutableScript(executable, '''
test "\$PWD" = '${fixture.root.path}' || exit 98
test "\$#" = 0 || exit 97
test -z "\${FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR+x}" || exit 96
test "\$FLUTTER_ROOT" = '${fixture.flutterRoot}' || exit 95
test "\$PATH" = '${fixture.flutterRoot}/bin:${fixture.environment['PATH']}' || exit 94
printf 'smoke-runtime|$mode\n' >> '${fixture.commands.path}'
''');
        final result = await fixture.invoke(['smoke', 'linux', ?flag]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        expect(fixture.commands.readAsLinesSync(), [
          'inspect-sdk',
          'generate|dart',
          'flutter-launch',
          'smoke-runtime|$mode',
        ]);
        fixture.expectGenerationArguments();
        expect(fixture.launchArguments.readAsLinesSync(), [
          'build',
          'linux',
          '--$mode',
          '--target=tool/development_runtime_smoke/main.dart',
          for (final entry in developmentEnvironment.entries)
            '--dart-define=${entry.key}=${entry.value}',
          '--dart-define=ADELE_DEVELOPMENT_DART_EXECUTABLE=${fixture.sdkBin.path}/dart',
          '--dart-define=ADELE_DEVELOPMENT_DARTAOTRUNTIME_EXECUTABLE=${fixture.sdkBin.path}/dartaotruntime',
          '--dart-define=ADELE_DEVELOPMENT_FLUTTER_EXECUTABLE=${fixture.flutterRoot}/bin/flutter',
        ]);
        fixture.commands.deleteSync();
      }
    },
  );

  for (final arguments in [
    ['run', 'linux', '--profile'],
    ['run', 'linux', '--release'],
    ['build', 'linux', '--release'],
  ]) {
    test(
      '${arguments.join(' ')} selects the ordinary app entrypoint',
      () async {
        final result = await fixture.invoke(arguments);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        final run = arguments.first == 'run';
        expect(fixture.launchArguments.readAsLinesSync().take(run ? 5 : 4), [
          arguments.first,
          if (run) '-d',
          'linux',
          arguments.last,
          '--target=lib/main.dart',
        ]);
        expect(
          fixture.commands.readAsLinesSync(),
          contains('compiled|$sessionEvaluatorEntrypoint'),
        );
      },
    );
  }

  test('missing matched runtime fails before compiling or launching', () async {
    File('${fixture.sdkBin.path}/dartaotruntime').deleteSync();
    final ProcessResult result = await fixture.invoke(<String>['run', 'linux']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Required SDK executable is missing'));
    expect(fixture.commands.readAsLinesSync(), <String>['inspect-sdk']);
    expect(fixture.launchArguments.existsSync(), isFalse);
    fixture.expectNoPublishedInstallations();
  });
}
