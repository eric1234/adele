import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('application runtime remains usable without a Flutter engine', () async {
    final temporary = Directory.systemTemp.createTempSync('adele-runtime-');
    addTearDown(() => temporary.deleteSync(recursive: true));
    final probe = File('${temporary.path}/runtime.dart')
      ..writeAsStringSync('''
import 'package:adele_desktop/core/adele_runtime.dart';

Future<void> main() async {
  await AdeleRuntime().close();
}
''');
    final result = await Process.run(Platform.resolvedExecutable, [
      'run',
      '--packages=${File('.dart_tool/package_config.json').absolute.path}',
      probe.path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });

  group('production app plugin boundary', () {
    late Set<String> pluginNames;

    setUpAll(() {
      pluginNames = _pluginPackageNames(Directory('plugins'));
    });

    test('production dependencies contain no plugin packages', () {
      expect(
        _productionPluginDependencies(
          File('app/pubspec.yaml').readAsStringSync(),
          pluginNames,
        ),
        isEmpty,
        reason: 'Plugin packages belong only in app dev_dependencies.',
      );
    });

    test('app/lib directives neither link plugins nor escape app/lib', () {
      final files = Directory('app/lib')
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .toList();
      expect(files, isNotEmpty);
      final violations = <String>[
        for (final file in files)
          for (final uri in _forbiddenAppUris(
            file.readAsStringSync(),
            file.absolute.uri,
            pluginNames,
          ))
            '${file.path}: $uri',
      ];
      expect(violations, isEmpty);
    });
  });

  test('Git hosted tests and app test support stay development-only', () {
    const hosted = 'git_desktop_tests';
    // The AOT plugin may use its public contracts, not the test package's host.
    const backendDependencies = {
      'adele_capabilities',
      'adele_contract',
      'adele_environment',
      'adele_plugin_api',
      'adele_plugin_backend_support',
      'adele_product',
      'adele_project_storage',
      'crypto',
      'diff_viewer_contract',
      'glob',
      'path',
    };
    final hostedRoot = Directory(
      'plugins/git/packages/desktop_tests',
    ).absolute.uri;
    final appTestSupport = Directory('app/test/support').absolute.uri;
    final pending = [Directory.current];
    while (pending.isNotEmpty) {
      final root = pending.removeLast();
      final manifestFile = File.fromUri(root.uri.resolve('pubspec.yaml'));
      final manifest = loadYaml(manifestFile.readAsStringSync()) as YamlMap;
      for (final member
          in (manifest['workspace'] as YamlList?)?.cast<String>() ??
              const <String>[]) {
        pending.add(Directory.fromUri(root.uri.resolve('$member/')));
      }
      expect(
        (manifest['dependencies'] as YamlMap?)?.containsKey(hosted) ?? false,
        isFalse,
        reason: manifestFile.path,
      );
      if (manifest['name'] == hosted) {
        final devDependencies = manifest['dev_dependencies'] as YamlMap;
        final tests = Directory.fromUri(hostedRoot.resolve('test/'));
        for (final file
            in tests
                .listSync(recursive: true, followLinks: false)
                .whereType<File>()) {
          if (!file.path.endsWith('.dart')) continue;
          for (final uri in _directiveUris(file)) {
            if (uri.scheme != 'package') continue;
            expect(
              devDependencies.containsKey(uri.pathSegments.first),
              isTrue,
              reason: '${file.path}: $uri needs a direct dev dependency',
            );
          }
        }
      }
      final backend = manifest['name'] == 'git_backend';
      if (backend) {
        expect(
          (manifest['dependencies'] as YamlMap).keys,
          everyElement(isIn(backendDependencies)),
          reason: manifestFile.path,
        );
      }
      for (final path in ['bin', 'lib', 'hook']) {
        final directory = Directory.fromUri(root.uri.resolve('$path/'));
        if (!directory.existsSync()) continue;
        for (final file
            in directory
                .listSync(recursive: true, followLinks: false)
                .whereType<File>()
                .where((file) => file.path.endsWith('.dart'))) {
          for (final uri in _directiveUris(file)) {
            final package = uri.scheme == 'package'
                ? uri.pathSegments.first
                : null;
            final resolved = file.uri.resolveUri(uri);
            expect(
              package == hosted ||
                  resolved.toString().startsWith(hostedRoot.toString()) ||
                  resolved.toString().startsWith(appTestSupport.toString()),
              isFalse,
              reason: '${file.path}: $uri',
            );
            if (backend) {
              if (package != null && package != manifest['name']) {
                expect(
                  backendDependencies,
                  contains(package),
                  reason: '${file.path}: $uri',
                );
              }
              expect(uri.toString(), isNot('dart:ui'), reason: file.path);
              if (resolved.isScheme('file')) {
                expect(
                  resolved.toString(),
                  startsWith(root.uri.toString()),
                  reason: '${file.path}: $uri',
                );
              }
            }
          }
        }
      }
    }
  });

  for (final (label, plugin, allowedPackages) in [
    (
      'Chat',
      'chat_strategy',
      {'adele_ui', 'chat_strategy_contract', 'flutter'},
    ),
    (
      'Local Directory Project',
      'local_directory_project',
      {'adele_ui', 'flutter'},
    ),
    (
      'Model Preset',
      'model_configuration',
      {
        'adele_model_provider',
        'adele_ui',
        'flutter',
        'model_configuration_contract',
      },
    ),
    ('OpenAI', 'openai', {'adele_ui', 'flutter', 'openai_contract'}),
    (
      'Resource Inspector',
      'resource_inspector',
      {'flutter', 'resource_inspector_contract'},
    ),
    (
      'Session Evaluator',
      'session_evaluator',
      {'adele_ui', 'session_evaluator_contract'},
    ),
    ('Task Browser', 'task_browser', {'adele_ui', 'flutter'}),
    (
      'Workspace Demo',
      'workspace_demo',
      {'flutter', 'workspace_demo_contract'},
    ),
  ]) {
    test('$label frontend uses only its public presentation dependencies', () {
      final component = plugin == 'resource_inspector'
          ? 'consumer'
          : 'frontend';
      final root = Directory('plugins/$plugin/packages/$component');
      final manifest =
          loadYaml(
                File.fromUri(
                  root.uri.resolve('pubspec.yaml'),
                ).readAsStringSync(),
              )
              as YamlMap;
      expect(
        (manifest['dependencies'] as YamlMap).keys,
        unorderedEquals(allowedPackages),
      );
      final devDependencies = (manifest['dev_dependencies'] as YamlMap).keys;
      final example =
          plugin == 'resource_inspector' || plugin == 'workspace_demo';
      if (example) {
        expect(
          devDependencies,
          unorderedEquals([
            'flutter_test',
            if (plugin == 'workspace_demo') ...[
              'adele_plugin_api',
              'dart_eval',
              'flutter_eval',
              'plugin_runtime',
            ],
          ]),
        );
      } else if (plugin == 'local_directory_project' ||
          plugin == 'task_browser') {
        // The hosted suites also import shared app fixtures and EVC compilers.
        expect(
          devDependencies,
          unorderedEquals([
            'adele_capabilities',
            'adele_contract',
            'adele_core_extensions',
            'adele_desktop',
            'adele_environment',
            'adele_model_provider',
            if (plugin == 'task_browser') 'adele_plugin_api',
            'adele_product',
            'dart_eval',
            if (plugin == 'local_directory_project')
              'file_selector_platform_interface',
            'flutter_eval',
            'flutter_test',
            if (plugin == 'local_directory_project') 'plugin_builder',
            'plugin_runtime',
          ]),
        );
      }
      final testPackages = {
        ...allowedPackages,
        ...devDependencies,
        manifest['name'],
      };
      final tests = Directory.fromUri(
        root.uri.resolve(example ? 'test/' : 'test/desktop/'),
      );
      for (final file in tests.listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        for (final uri in _directiveUris(file)) {
          if (uri.scheme != 'package') continue;
          expect(
            testPackages,
            contains(uri.pathSegments.first),
            reason: '${file.path}: $uri needs a direct dependency',
          );
        }
      }
      final lib = Directory.fromUri(root.absolute.uri.resolve('lib/'));
      final files = lib
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));
      expect(files, isNotEmpty);
      for (final file in files) {
        for (final uri in _directiveUris(file)) {
          final allowed = switch (uri.scheme) {
            'package' when uri.pathSegments.first == 'adele_model_provider' =>
              allowedPackages.contains('adele_model_provider') &&
                  uri.path == 'adele_model_provider/adele_model_catalog.dart',
            'package' =>
              allowedPackages.contains(uri.pathSegments.first) ||
                  uri.pathSegments.first == manifest['name'],
            'dart' => {
              'core',
              'async',
              'collection',
              'math',
              // The prepared sign-in button decodes an embedded image only.
              if (manifest['name'] == 'openai_frontend' &&
                  file.absolute.uri ==
                      lib.uri.resolve('chatgpt_button.dart')) ...[
                'convert',
                'typed_data',
              ],
            }.contains(uri.path),
            '' =>
              file.uri
                  .resolveUri(uri)
                  .toString()
                  .startsWith(lib.uri.toString()),
            _ => false,
          };
          expect(allowed, isTrue, reason: '${file.path}: $uri');
        }
      }
    });
  }

  test(
    'plugin production code cannot access the internal credential store',
    () {
      final credentialRoot = Directory(
        'packages/credential_store',
      ).absolute.uri.toString();
      for (final manifest in _pluginManifests(Directory('plugins')).values) {
        expect(
          _productionPluginDependencies(manifest.readAsStringSync(), {
            'adele_credential_store',
          }),
          isEmpty,
          reason: manifest.path,
        );
        for (final path in ['lib', 'bin']) {
          final directory = Directory('${manifest.parent.path}/$path');
          if (!directory.existsSync()) continue;
          for (final file
              in directory
                  .listSync(recursive: true, followLinks: false)
                  .whereType<File>()
                  .where((file) => file.path.endsWith('.dart'))) {
            for (final uri in _directiveUris(file)) {
              expect(
                uri.scheme == 'package' &&
                        uri.pathSegments.first == 'adele_credential_store' ||
                    file.absolute.uri
                        .resolveUri(uri)
                        .toString()
                        .startsWith(credentialRoot),
                isFalse,
                reason: '${file.path}: $uri',
              );
            }
          }
        }
      }
    },
  );

  test(
    'settings host imports only the pure credential reference entrypoint',
    () {
      final files = Directory('packages/settings_host/lib')
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .toList();
      expect(files, isNotEmpty);
      expect([
        for (final file in files)
          for (final uri in _forbiddenCredentialUris(
            file.readAsStringSync(),
            file.absolute.uri,
          ))
            '${file.path}: $uri',
      ], isEmpty);
    },
  );

  test(
    'credential reference identity cannot transitively expose native access',
    () {
      final file = File(
        'packages/credential_store/lib/credential_reference.dart',
      );
      final unit = parseString(content: file.readAsStringSync()).unit;
      for (final directive in unit.directives) {
        expect(directive, isA<ImportDirective>());
        final imported = directive as ImportDirective;
        for (final uri in [
          imported.uri,
          ...imported.configurations.map((configuration) => configuration.uri),
        ]) {
          expect(
            uri.stringValue,
            anyOf('dart:core', 'dart:math'),
            reason:
                'Identity must not import native, host, or application APIs.',
          );
        }
      }
    },
  );

  test('credential boundary checks conditional and relative backdoors', () {
    final sourceUri = File(
      'packages/settings_host/lib/src/example.dart',
    ).absolute.uri;
    expect(
      _forbiddenCredentialUris('''
import 'package:adele_credential_store/credential_reference.dart';
import 'package:adele_credential_store/adele_credential_store.dart';
export 'package:adele_credential_store/credential_reference.dart'
    if (dart.library.io) 'package:adele_credential_store/src/native.dart';
import '../../../credential_store/lib/adele_credential_store.dart';
export '../../../credential_store/lib/credential_reference.dart';
// import 'package:adele_credential_store/comment.dart';
import 'package:adele_credential_store_extra/api.dart';
part '../../../credential_store/lib/src/native.dart';
const text = "import 'package:adele_credential_store/string.dart';";
''', sourceUri),
      [
        'package:adele_credential_store/adele_credential_store.dart',
        'package:adele_credential_store/src/native.dart',
        '../../../credential_store/lib/adele_credential_store.dart',
        '../../../credential_store/lib/credential_reference.dart',
        '../../../credential_store/lib/src/native.dart',
      ],
    );
  });

  group('plugin boundary helpers', () {
    test('discovers YAML names recursively, excluding output and symlinks', () {
      final root = Directory.systemTemp.createTempSync('adele-boundary-');
      addTearDown(() => root.deleteSync(recursive: true));
      final plugins = Directory('${root.path}/plugins')..createSync();
      final manifests = <String, String>{
        'example/pubspec.yaml':
            "name: 'example_plugin' # not the directory name\n",
        'example/packages/backend/pubspec.yaml':
            'name: >-\n  example_backend\n',
        'external/pubspec.yaml': 'name: external_plugin\n',
        for (final directory in [
          '.dart_tool',
          '.adele-build',
          '.symlinks',
          'build',
          'cache',
          'coverage',
          'generated',
          'ephemeral',
        ])
          'example/$directory/nested/pubspec.yaml': 'not: [valid YAML',
      };
      for (final entry in manifests.entries) {
        final file = File('${plugins.path}/${entry.key}');
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(entry.value);
      }
      final external = Directory(
        '${plugins.path}/external',
      ).renameSync('${root.path}/external');
      if (!Platform.isWindows) {
        Link('${plugins.path}/linked-directory').createSync(external.path);
        final linkedPackage = Directory('${plugins.path}/linked-package')
          ..createSync();
        Link(
          '${linkedPackage.path}/pubspec.yaml',
        ).createSync('${external.path}/pubspec.yaml');
      }
      expect(
        _pluginPackageNames(plugins),
        unorderedEquals(['example_plugin', 'example_backend']),
      );
    });

    test('empty package discovery cannot silently pass', () {
      final root = Directory.systemTemp.createTempSync('adele-boundary-empty-');
      addTearDown(() => root.deleteSync(recursive: true));
      expect(() => _pluginPackageNames(root), throwsA(isA<TestFailure>()));
    });

    test(
      'YAML dependencies reject plugins but allow development dependencies',
      () {
        expect(
          _productionPluginDependencies(
            '''
dev_dependencies: {example_plugin: any}
dependencies:
  "example_backend":
    path: ../plugins/example/packages/backend
  example_plugin_extra: any
description: 'example_plugin: any'
# example_plugin: any
''',
            {'example_plugin', 'example_backend'},
          ),
          ['example_backend'],
        );
        expect(
          _productionPluginDependencies(
            '''
dev_dependencies: {example_plugin: any}
dependencies: {public_api: any}
''',
            {'example_plugin'},
          ),
          isEmpty,
        );
      },
    );

    final sourceUri = File('app/lib/core/example.dart').absolute.uri;

    test('checks import/export defaults and every conditional URI', () {
      expect(
        _forbiddenAppUris(
          r'''
import 'package:example_plugin/default.dart'
    if (dart.library.io) 'package:example_plugin/io.dart'
    if (dart.library.html) 'package:example_plugin/web.dart';
export 'package:example_plugin/export.dart'
    if (dart.library.io) 'package:example_plugin/export_io.dart'
    if (dart.library.html) 'package:example_plugin/export_web.dart';
import 'package:public_api/default.dart'
    if (dart.library.io) 'package:example_plugin/conditional_only.dart';
export 'package:public_api/default.dart'
    if (dart.library.html) 'package:example_plugin/export_conditional_only.dart';
import 'package:\u0065xample_plugin/escaped.dart';
''',
          sourceUri,
          {'example_plugin'},
        ),
        [
          'package:example_plugin/default.dart',
          'package:example_plugin/io.dart',
          'package:example_plugin/web.dart',
          'package:example_plugin/export.dart',
          'package:example_plugin/export_io.dart',
          'package:example_plugin/export_web.dart',
          'package:example_plugin/conditional_only.dart',
          'package:example_plugin/export_conditional_only.dart',
          'package:example_plugin/escaped.dart',
        ],
      );
    });

    test('ignores comments, strings, and package-name lookalikes', () {
      expect(
        _forbiddenAppUris(
          '''
// import 'package:example_plugin/comment.dart';
/* export 'package:example_plugin/comment.dart'; */
import 'dart:io';
import 'package:example_plugin_extra/api.dart';
export 'package:public_api/example_plugin/api.dart';
const text = "import 'package:example_plugin/string.dart';";
const escapedPath = "export '../../tool/development.dart';";
''',
          sourceUri,
          {'example_plugin'},
        ),
        isEmpty,
      );
    });

    test(
      'rejects relative development backdoors but allows app/lib siblings',
      () {
        expect(
          _forbiddenAppUris(
            '''
import 'local.dart';
export '../ui/../core/public.dart';
import '../../tool/development.dart';
export '../public.dart'
    if (dart.library.io) '../../test/fixture.dart'
    if (dart.library.html) '../../lib_extra/backdoor.dart';
''',
            sourceUri,
            {},
          ),
          [
            '../../tool/development.dart',
            '../../test/fixture.dart',
            '../../lib_extra/backdoor.dart',
          ],
        );
      },
    );
  });
}

Set<String> _pluginPackageNames(Directory root) =>
    _pluginManifests(root).keys.toSet();

Iterable<Uri> _directiveUris(File file) sync* {
  final unit = parseString(
    content: file.readAsStringSync(),
    path: file.absolute.path,
  ).unit;
  for (final directive in unit.directives.whereType<UriBasedDirective>()) {
    yield Uri.parse(directive.uri.stringValue!);
    if (directive is NamespaceDirective) {
      for (final config in directive.configurations) {
        yield Uri.parse(config.uri.stringValue!);
      }
    }
  }
}

Map<String, File> _pluginManifests(Directory root) {
  final manifests = <String, File>{};
  final pending = <Directory>[root];
  while (pending.isNotEmpty) {
    for (final entity in pending.removeLast().listSync(followLinks: false)) {
      final name = entity.uri.pathSegments
          .where((part) => part.isNotEmpty)
          .last;
      if (entity is Directory) {
        if (!name.startsWith('.') &&
            !const {
              'build',
              'cache',
              'coverage',
              'generated',
              'ephemeral',
              'Pods',
            }.contains(name)) {
          pending.add(entity);
        }
      } else if (entity is File && name == 'pubspec.yaml') {
        final manifest =
            loadYaml(entity.readAsStringSync(), sourceUrl: entity.uri)
                as YamlMap;
        final packageName = manifest['name'];
        expect(packageName, isA<String>(), reason: entity.path);
        expect(packageName as String, isNotEmpty, reason: entity.path);
        manifests[packageName] = entity;
      }
    }
  }
  expect(
    manifests,
    isNotEmpty,
    reason: 'No plugin pubspec.yaml files discovered.',
  );
  return manifests;
}

Iterable<String> _productionPluginDependencies(
  String source,
  Set<String> pluginNames,
) {
  final manifest = loadYaml(source) as YamlMap;
  final dependencies = manifest['dependencies'] as YamlMap?;
  return (dependencies?.keys.cast<String>() ?? const <String>[]).where(
    pluginNames.contains,
  );
}

List<String> _forbiddenAppUris(
  String source,
  Uri sourceUri,
  Set<String> pluginNames,
) {
  final libRoot = Directory('app/lib').absolute.uri.toString();
  final unit = parseString(content: source, path: sourceUri.toFilePath()).unit;
  final forbidden = <String>[];
  for (final directive in unit.directives.whereType<NamespaceDirective>()) {
    for (final literal in [
      directive.uri,
      for (final configuration in directive.configurations) configuration.uri,
    ]) {
      final value = literal.stringValue!;
      final uri = Uri.parse(value);
      if ((uri.scheme == 'package' &&
              pluginNames.contains(uri.pathSegments.first)) ||
          (!uri.hasScheme &&
              !sourceUri.resolveUri(uri).toString().startsWith(libRoot))) {
        forbidden.add(value);
      }
    }
  }
  return forbidden;
}

List<String> _forbiddenCredentialUris(String source, Uri sourceUri) {
  const identity = 'package:adele_credential_store/credential_reference.dart';
  final credentialRoot = Directory('packages/credential_store').absolute.uri;
  final unit = parseString(content: source, path: sourceUri.toFilePath()).unit;
  final forbidden = <String>[];
  for (final directive in unit.directives.whereType<UriBasedDirective>()) {
    for (final literal in [
      directive.uri,
      if (directive is NamespaceDirective)
        ...directive.configurations.map((configuration) => configuration.uri),
    ]) {
      final value = literal.stringValue!;
      final uri = Uri.parse(value);
      final credentialImport =
          uri.scheme == 'package' &&
              uri.pathSegments.first == 'adele_credential_store' ||
          sourceUri
              .resolveUri(uri)
              .toString()
              .startsWith(credentialRoot.toString());
      if (credentialImport && value != identity) forbidden.add(value);
    }
  }
  return forbidden;
}
