import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/commands.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../tools/stock_frontend_descriptors.dart';

void main() {
  late Directory temporary;
  late Directory root;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('prepared catalog ');
    root = await Directory.fromUri(
      temporary.uri.resolve('installations/'),
    ).create();
  });
  tearDown(() => temporary.delete(recursive: true));

  Future<Directory> install(String name, Object? manifest) async {
    final directory = await Directory.fromUri(
      root.uri.resolve('$name/'),
    ).create();
    await File.fromUri(
      directory.uri.resolve('adele_plugin.installation.json'),
    ).writeAsString(jsonEncode(manifest));
    await File.fromUri(
      directory.uri.resolve('backend.aot'),
    ).writeAsString('aot');
    await File.fromUri(
      directory.uri.resolve('frontend.evc'),
    ).writeAsString('not bytecode; decoding belongs to the view');
    return directory;
  }

  test(
    'empty, missing, and empty-directory roots are empty catalogs',
    () async {
      for (final path in ['', '${root.path}/missing', root.path]) {
        final catalog = await PreparedPluginCatalog.discover(path);
        expect(catalog.installations, isEmpty);
        expect(catalog.issues, isEmpty);
      }
    },
  );

  test(
    'existing non-directory roots throw instead of becoming empty',
    () async {
      final file = await File.fromUri(
        root.uri.resolve('not-a-directory'),
      ).writeAsString('file');
      await expectLater(
        PreparedPluginCatalog.discover(file.path),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'genuine root I/O failures propagate',
    () async {
      final loop = Link.fromUri(temporary.uri.resolve('loop'));
      await loop.create(loop.path);
      await expectLater(
        PreparedPluginCatalog.discover(loop.path),
        throwsA(isA<FileSystemException>()),
      );
    },
    skip: Platform.isWindows ? 'Symlink creation requires privileges.' : false,
  );

  test(
    'discovers arbitrary IDs and metadata in sorted directory order',
    () async {
      final z = await install(
        'z-first-created',
        _manifest(id: 'org.example.alpha'),
      );
      final a = await install('a-second-created', {
        'manifestVersion': 1,
        'metadata': {
          'id': 'org.example.zulu',
          'version': 'opaque-version',
          'displayName': 'Metadata Only',
          'description': 'No prepared backend',
        },
        'components': <String, Object?>{},
      });
      await File.fromUri(
        root.uri.resolve('unrelated.txt'),
      ).writeAsString('ignored');
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      expect(catalog.installations.map((item) => item.metadata.id), [
        PluginId('org.example.zulu'),
        PluginId('org.example.alpha'),
      ]);
      final metadataOnly = catalog.installations.first;
      expect(metadataOnly.metadata, isA<PluginMetadata>());
      expect(metadataOnly.metadata.version, 'opaque-version');
      expect(metadataOnly.metadata.displayName, 'Metadata Only');
      expect(metadataOnly.metadata.description, 'No prepared backend');
      expect(metadataOnly.installationDirectory.uri, a.uri);
      expect(metadataOnly.backendArtifactUri, isNull);
      final backend = catalog.installations.last;
      expect(backend.metadata.description, isNull);
      expect(backend.installationDirectory.uri, z.uri);
      expect(backend.backendArtifactUri, z.uri.resolve('backend.aot'));
      expect(backend.backendArtifactUri!.scheme, 'file');
      expect(backend.backendArtifactUri!.isAbsolute, isTrue);
      expect(() => catalog.installations.clear(), throwsUnsupportedError);
      expect(() => catalog.issues.clear(), throwsUnsupportedError);
    },
  );

  test(
    'source manifests are never interpreted as installed manifests',
    () async {
      final source = await Directory.fromUri(
        root.uri.resolve('source/'),
      ).create();
      await File.fromUri(
        source.uri.resolve('adele_plugin.yaml'),
      ).writeAsString('id: org.example.source\nbackend: backend.aot\n');
      await install('prepared', _manifest());
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, hasLength(1));
      expect(catalog.issues.single.installationDirectory.uri, source.uri);
    },
  );

  for (final backend in [false, true]) {
    for (final frontend in [false, true]) {
      test('discovers backend=$backend, frontend=$frontend', () async {
        final directory = await install(
          'plugin',
          _manifest(
            components: {
              if (backend) 'backend': {'artifact': 'backend.aot'},
              if (frontend) 'frontend': _frontend(),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.metadata.id, PluginId('org.example.plugin'));
        expect(installation.installationDirectory.uri, directory.uri);
        expect(
          installation.backendArtifactUri,
          backend ? directory.uri.resolve('backend.aot') : isNull,
        );
        expect(installation.backendConsumedCapabilities, isEmpty);
        expect(installation.backendConsumedRecordTypes, isEmpty);
        expect(installation.authorizationPolicies, isEmpty);
        expect(installation.authorizationPolicyEnabledSettings, isEmpty);
        expect(installation.runModelPreferenceSource, isNull);
        expect(
          () => installation.authorizationPolicies.clear(),
          throwsUnsupportedError,
        );
        expect(
          () => installation.backendConsumedCapabilities.clear(),
          throwsUnsupportedError,
        );
        if (frontend) {
          expect(
            installation.frontend!.artifactUri,
            directory.uri.resolve('frontend.evc'),
          );
          expect(installation.frontend!.presentations, isEmpty);
          expect(installation.frontend!.extensions, isEmpty);
        } else {
          expect(installation.frontend, isNull);
        }
      });
    }
  }

  const consumedCapability = {'id': 'org.example.read', 'majorVersion': 1};

  PreparedPluginInstallation backendConsumer({
    Iterable<CapabilityKey> capabilities = const [],
    Iterable<ExtensionId> authorizationPolicies = const [],
    ExtensionId? runModelPreferenceSource,
    bool backend = true,
  }) => PreparedPluginInstallation(
    metadata: PluginMetadata(
      id: PluginId('org.example.consumer'),
      version: '1',
      displayName: 'Consumer',
    ),
    installationDirectory: root,
    backendArtifactUri: backend ? root.uri.resolve('backend.aot') : null,
    backendConsumedCapabilities: capabilities,
    authorizationPolicies: authorizationPolicies,
    runModelPreferenceSource: runModelPreferenceSource,
  );

  group('Run model preference source', () {
    const field = 'runModelPreferenceSource';
    const declaration = {'extensionId': 'org.other.run-preference'};
    final expected = ExtensionId(declaration['extensionId']!);

    test('programmatic expectation requires a backend', () {
      expect(
        backendConsumer(
          runModelPreferenceSource: expected,
        ).runModelPreferenceSource,
        expected,
      );
      expect(
        () =>
            backendConsumer(backend: false, runModelPreferenceSource: expected),
        throwsFormatException,
      );
    });

    test(
      'valid singleton belongs to its installation, not a service or namespace',
      () async {
        final owner = await install('a', {
          ..._manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(
                presentations: [
                  {
                    ..._session,
                    'operations': {field: 'runOperation'},
                  },
                ],
              ),
            },
          ),
          field: declaration,
        });
        await install(
          'b',
          _manifest(id: 'org.example.other', artifact: 'missing.aot'),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final source = catalog.installations.first;
        expect(source.installationDirectory.uri, owner.uri);
        expect(source.runModelPreferenceSource, expected);
        expect(source.frontend, isNotNull);
        expect(catalog.installations.last.runModelPreferenceSource, isNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.backend,
        );
        expect(catalog.issues.single.isRunModelPreferenceSourceIssue, isFalse);
      },
    );

    for (final invalid in <Object?>[
      null,
      [],
      [declaration, declaration],
      {},
      {'extensionId': false},
      {'extensionId': ' Not.An.Id '},
      {...declaration, 'serviceId': 'wrong'},
    ]) {
      test(
        'rejects ${jsonEncode(invalid)} without discarding healthy siblings',
        () async {
          final owner = await install('a', {
            ..._manifest(
              components: {
                'backend': {'artifact': 'backend.aot'},
                'frontend': _frontend(),
              },
            ),
            'recordsSchema': 'records.json',
            field: invalid,
          });
          await File.fromUri(owner.uri.resolve('records.json')).writeAsString(
            jsonEncode({'schemaVersion': 1, 'recordTypes': <Object?>[]}),
          );
          await install('b', {
            ..._manifest(id: 'org.example.other'),
            field: declaration,
          });
          final catalog = await PreparedPluginCatalog.discover(root.path);
          final issue = catalog.issues.single;
          expect(issue.installationDirectory.uri, owner.uri);
          expect(issue.isRunModelPreferenceSourceIssue, isTrue);
          expect(issue.message, contains(field));
          expect(issue.component, isNull);
          expect(issue.isAuthorizationPolicyIssue, isFalse);
          final source = catalog.installations.first;
          expect(source.runModelPreferenceSource, isNull);
          expect(source.recordsSchema, isNotNull);
          expect(source.frontend, isNotNull);
          expect(source.backendArtifactUri, isNotNull);
          expect(catalog.installations.last.runModelPreferenceSource, expected);
        },
      );
    }

    for (final members in [
      '"$field":null,"$field":${jsonEncode(declaration)}',
      r'"runModelPreferenceSource":{"extensionId":"org.other.one","extensi\u006fnId":"org.other.two"}',
    ]) {
      test(
        'duplicate JSON members cannot select a last writer: $members',
        () async {
          final directory = await install('plugin', _manifest());
          await File.fromUri(
            directory.uri.resolve('adele_plugin.installation.json'),
          ).writeAsString('{$members,${jsonEncode(_manifest()).substring(1)}');
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.installations.single.runModelPreferenceSource, isNull);
          expect(catalog.installations.single.backendArtifactUri, isNotNull);
          expect(catalog.issues.single.isRunModelPreferenceSourceIssue, isTrue);
          expect(catalog.issues.single.message, contains('Duplicate'));
        },
      );
    }

    for (final backend in [
      null,
      {'artifact': 'missing.aot'},
      {'unknown': true},
    ]) {
      test(
        'retains expectation despite unavailable backend $backend',
        () async {
          final directory = await install('plugin', {
            ..._manifest(
              components: {'frontend': _frontend(), 'backend': ?backend},
            ),
            field: declaration,
          });
          final catalog = await PreparedPluginCatalog.discover(root.path);
          final source = catalog.installations.single;
          expect(source.installationDirectory.uri, directory.uri);
          expect(source.runModelPreferenceSource, expected);
          expect(source.backendArtifactUri, isNull);
          expect(source.frontend, isNotNull);
          expect(
            catalog.issues.single.component,
            backend == null ? null : PreparedPluginComponent.backend,
          );
          expect(catalog.issues.single.isRunModelPreferenceSourceIssue, isTrue);
        },
      );
    }

    test(
      'excluded envelopes and duplicate PluginIds leave expectation diagnostics',
      () async {
        final excluded = await install('a', {
          ..._manifest(),
          'manifestVersion': 2,
          field: null,
        });
        await install('b', _manifest());
        await install('c', _manifest(id: 'org.example.healthy'));
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(
          catalog.installations.single.metadata.id.value,
          'org.example.healthy',
        );
        final issues = catalog.issues.where(
          (issue) => issue.isRunModelPreferenceSourceIssue,
        );
        expect(issues.map((issue) => issue.installationDirectory.uri), [
          excluded.uri,
          excluded.uri,
        ]);
        expect(issues.last.message, contains('Duplicate PluginId'));
        expect(catalog.issues, hasLength(3));
      },
    );

    test(
      'different owners declaring the same ID cannot hide each other',
      () async {
        for (final name in ['one', 'two']) {
          await install(name, {
            ..._manifest(id: 'org.example.$name'),
            field: declaration,
          });
        }
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.map((i) => i.runModelPreferenceSource), [
          expected,
          expected,
        ]);
        expect(
          catalog.issues.map((i) => i.pluginId),
          catalog.installations.map((i) => i.metadata.id),
        );
        expect(
          catalog.issues.map((i) => i.isRunModelPreferenceSourceIssue),
          everyElement(isTrue),
        );
      },
    );
  });

  const authorizationPolicy = {'extensionId': 'org.other.safety-policy'};
  final policyId = ExtensionId(authorizationPolicy['extensionId']!);
  const enabledId = 'org.example.plugin.safety.enabled';
  const toggle = {
    'id': enabledId,
    'type': 'boolean',
    'default': false,
    'label': 'Enable checks',
    'category': 'Tests',
    'section': 'Policies',
  };
  const conditional = {...authorizationPolicy, 'enabledSettingId': enabledId};
  const unconditional = {'extensionId': 'org.example.always'};

  Future<void> writeSettings(Directory directory, List<Object?> definitions) =>
      File.fromUri(directory.uri.resolve('settings.json')).writeAsString(
        jsonEncode({'schemaVersion': 1, 'definitions': definitions}),
      );

  test(
    'conditional policy metadata is an immutable declaration, not a resolved expectation',
    () async {
      final directory = await install('policy', {
        ..._manifest(),
        'settingsSchema': 'settings.json',
        'authorizationPolicies': [conditional, unconditional],
      });
      await writeSettings(directory, [toggle]);
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final policy = catalog.installations.single;
      final settingId = SettingId(enabledId);
      expect(policy.authorizationPolicies, [
        policyId,
        ExtensionId(unconditional['extensionId']!),
      ]);
      expect(policy.authorizationPolicyEnabledSettings, {policyId: settingId});
      expect(
        () => policy.authorizationPolicyEnabledSettings.clear(),
        throwsUnsupportedError,
      );

      PreparedPluginInstallation copy(Map<ExtensionId, SettingId> conditions) =>
          PreparedPluginInstallation(
            metadata: policy.metadata,
            installationDirectory: directory,
            backendArtifactUri: policy.backendArtifactUri,
            settingsSchema: policy.settingsSchema,
            authorizationPolicies: policy.authorizationPolicies,
            authorizationPolicyEnabledSettings: conditions,
          );
      final input = {policyId: settingId};
      final copied = copy(input);
      input.clear();
      expect(copied.authorizationPolicyEnabledSettings, {policyId: settingId});
      expect(
        () => copy({ExtensionId('org.example.undeclared'): settingId}),
        throwsFormatException,
      );
      expect(
        () => copy({policyId: SettingId('org.example.plugin.undeclared')}),
        throwsFormatException,
      );
    },
  );

  for (final (reason, reference, definitions)
      in <(String, Object?, List<Object?>?)>[
        for (final reference in <Object?>[
          null,
          1,
          true,
          [],
          {},
          '',
          'not a setting id',
        ])
          ('malformed reference ${jsonEncode(reference)}', reference, [toggle]),
        ('undeclared setting', 'org.example.plugin.missing', [toggle]),
        ('foreign owner', 'org.example.plugin.nested.enabled', [toggle]),
        (
          'non-boolean setting',
          enabledId,
          [
            {...toggle, 'type': 'integer', 'default': 1},
          ],
        ),
        ('no settings schema', enabledId, null),
        (
          'rejected settings schema',
          enabledId,
          [
            {...toggle, 'default': 0},
          ],
        ),
      ]) {
    test(
      '$reason leaves installed policy IDs, healthy components and a policy issue',
      () async {
        final directory = await install('policy', {
          ..._manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(),
            },
          ),
          if (definitions != null) 'settingsSchema': 'settings.json',
          'authorizationPolicies': [
            {...authorizationPolicy, 'enabledSettingId': reference},
            unconditional,
          ],
        });
        if (definitions != null) await writeSettings(directory, definitions);
        // Belongs to a different installation despite the shared ID prefix.
        final sibling = await install('sibling', {
          ..._manifest(id: 'org.example.plugin.nested'),
          'settingsSchema': 'settings.json',
          'authorizationPolicies': [authorizationPolicy],
        });
        await writeSettings(sibling, [
          {...toggle, 'id': 'org.example.plugin.nested.enabled'},
        ]);

        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, hasLength(2));
        final policy = catalog.installations.first;
        expect(policy.authorizationPolicies, [
          policyId,
          ExtensionId(unconditional['extensionId']!),
        ]);
        expect(policy.authorizationPolicyEnabledSettings, isEmpty);
        expect(policy.backendArtifactUri, isNotNull);
        expect(policy.frontend, isNotNull);
        expect(catalog.installations.last.authorizationPolicies, [policyId]);
        final issue = catalog.issues.singleWhere(
          (issue) => issue.isAuthorizationPolicyIssue,
        );
        expect(
          issue.message,
          contains('authorizationPolicies[0].enabledSettingId'),
        );
        expect(issue.pluginId, policy.metadata.id);
        expect(issue.component, isNull);
        expect(issue.isSettingsSchemaIssue, isFalse);
        expect(
          catalog.issues.where((issue) => issue.isSettingsSchemaIssue),
          hasLength(reason == 'rejected settings schema' ? 1 : 0),
        );
      },
    );
  }

  for (final alwaysRequired in [true, false]) {
    test(
      'backend failure retains conditions and installed identities (unconditional=$alwaysRequired)',
      () async {
        final directory = await install('policy', {
          ..._manifest(
            components: {
              'backend': {'artifact': 'missing.aot'},
            },
          ),
          'settingsSchema': 'settings.json',
          'authorizationPolicies': [
            conditional,
            if (alwaysRequired) unconditional,
          ],
        });
        await writeSettings(directory, [toggle]);
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final policy = catalog.installations.single;
        expect(policy.authorizationPolicies, [
          policyId,
          if (alwaysRequired) ExtensionId(unconditional['extensionId']!),
        ]);
        expect(policy.authorizationPolicyEnabledSettings, {
          policyId: SettingId(enabledId),
        });
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.backend,
        );
        expect(
          catalog.issues.single.isAuthorizationPolicyIssue,
          alwaysRequired,
        );
      },
    );
  }

  for (final declarations in <List<Object?>?>[
    null,
    [],
    [authorizationPolicy],
  ]) {
    test(
      'authorization policies default or parse ${jsonEncode(declarations)}',
      () async {
        await install('policy', {
          ..._manifest(),
          'authorizationPolicies': ?declarations,
        });
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(
          installation.authorizationPolicies,
          declarations?.isNotEmpty == true ? [policyId] : isEmpty,
        );
        expect(
          () => installation.authorizationPolicies.add(policyId),
          throwsUnsupportedError,
        );
      },
    );
  }

  test(
    'authorization policies constructor snapshots immutable IDs in order',
    () {
      final ids = [policyId, ExtensionId('org.example.another-policy')];
      final installation = backendConsumer(authorizationPolicies: ids);
      expect(installation.authorizationPolicies, ids);
      ids.clear();
      expect(installation.authorizationPolicies, [
        policyId,
        ExtensionId('org.example.another-policy'),
      ]);
      expect(
        () => installation.authorizationPolicies.clear(),
        throwsUnsupportedError,
      );
      expect(
        () => installation.authorizationPolicies[0] =
            installation.authorizationPolicies[1],
        throwsUnsupportedError,
      );
    },
  );

  for (final frontend in [false, true]) {
    test(
      'empty authorization policies need no backend, frontend=$frontend',
      () async {
        await install('empty', {
          ..._manifest(components: {if (frontend) 'frontend': _frontend()}),
          'authorizationPolicies': <Object?>[],
        });
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        expect(catalog.installations.single.authorizationPolicies, isEmpty);
        expect(catalog.installations.single.backendArtifactUri, isNull);
      },
    );
  }

  test(
    'authorization policies constructor rejects duplicates and no backend',
    () {
      expect(
        () => backendConsumer(
          authorizationPolicies: [policyId, ExtensionId(policyId.value)],
        ),
        throwsFormatException,
      );
      expect(
        () =>
            backendConsumer(authorizationPolicies: [policyId], backend: false),
        throwsFormatException,
      );
      for (final backend in [false, true]) {
        expect(
          backendConsumer(backend: backend).authorizationPolicies,
          isEmpty,
        );
        expect(
          backendConsumer(
            backend: backend,
            authorizationPolicies: [],
          ).authorizationPolicies,
          isEmpty,
        );
      }
      expect(
        PreparedPluginCatalogIssue(
          installationDirectory: root,
          message: 'Unrelated issue',
        ).isAuthorizationPolicyIssue,
        isFalse,
      );
    },
  );

  final invalidAuthorizationPolicies = <String, Object?>{
    for (final value in <Object?>[null, false, '', 1, {}])
      'non-array ${jsonEncode(value)}': value,
    for (final value in <Object?>[
      null,
      false,
      policyId.value,
      1,
      [],
      {},
      for (final id in <Object?>[
        null,
        1,
        false,
        [],
        {},
        '',
        '  ',
        'policy',
        'Org.example.policy',
        'org.example.policy ',
        'org.example..policy',
        'org.example.policy_name',
        'org.example.polic\u00e9',
      ])
        {'extensionId': id},
      for (final field in [
        'unknown',
        'routeId',
        'configuration',
        'configurationContextId',
        'authority',
        'serviceId',
        'pluginId',
        'permissions',
      ])
        {...authorizationPolicy, field: 'org.example.value'},
    ])
      'invalid entry ${jsonEncode(value)}': [authorizationPolicy, value],
    'duplicate IDs': [
      authorizationPolicy,
      {...authorizationPolicy},
    ],
  };
  for (final entry in invalidAuthorizationPolicies.entries) {
    test(
      'authorization policies reject ${entry.key} without losing siblings',
      () async {
        await install('invalid', {
          ..._manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(),
            },
          ),
          'authorizationPolicies': entry.value,
        });
        await install('sibling', {
          ..._manifest(id: 'org.example.sibling'),
          'authorizationPolicies': [authorizationPolicy],
        });
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, hasLength(2));
        final invalid = catalog.installations.first;
        expect(invalid.authorizationPolicies, isEmpty);
        expect(invalid.backendArtifactUri, isNotNull);
        expect(invalid.frontend, isNotNull);
        final sibling = catalog.installations.last;
        expect(sibling.authorizationPolicies, [policyId]);
        expect(sibling.backendArtifactUri, isNotNull);
        final issue = catalog.issues.single;
        expect(issue.pluginId, invalid.metadata.id);
        expect(issue.isAuthorizationPolicyIssue, isTrue);
        expect(issue.component, isNull);
        expect(issue.message, contains('authorizationPolicies'));
        expect(issue.isSettingsSchemaIssue, isFalse);
        expect(issue.isRecordsSchemaIssue, isFalse);
      },
    );
  }

  for (final entry in <String, Map<String, Object?>>{
    'absent backend': {},
    'null backend': {'backend': null},
    'missing artifact': {
      'backend': {'artifact': 'missing.aot'},
    },
    'invalid artifact': {
      'backend': {'artifact': '../outside.aot'},
    },
    'invalid backend': {
      'backend': {'artifact': 'backend.aot', 'unknown': true},
    },
    'invalid consumption': {
      'backend': {'artifact': 'backend.aot', 'consumesCapabilities': null},
    },
  }.entries) {
    test(
      'authorization policies retain expectations with ${entry.key}',
      () async {
        await install('policy', {
          ..._manifest(components: {...entry.value, 'frontend': _frontend()}),
          'authorizationPolicies': [
            authorizationPolicy,
            {'extensionId': 'org.example.another-policy'},
          ],
        });
        await install('sibling', _manifest(id: 'org.example.sibling'));
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, hasLength(2));
        final installation = catalog.installations.first;
        expect(installation.authorizationPolicies, [
          policyId,
          ExtensionId('org.example.another-policy'),
        ]);
        expect(installation.backendArtifactUri, isNull);
        expect(installation.frontend, isNotNull);
        expect(
          () => installation.authorizationPolicies.clear(),
          throwsUnsupportedError,
        );
        final issue = catalog.issues.single;
        expect(issue.pluginId, installation.metadata.id);
        expect(issue.isAuthorizationPolicyIssue, isTrue);
        expect(
          issue.component,
          entry.value.isEmpty ? isNull : PreparedPluginComponent.backend,
        );
        if (entry.value.isEmpty) {
          expect(
            issue.message,
            'authorizationPolicies requires a backend component.',
          );
        }
        final sibling = catalog.installations.last;
        expect(sibling.authorizationPolicies, isEmpty);
        expect(sibling.backendArtifactUri, isNotNull);
      },
    );
  }

  test(
    'authorization policies persist without startup or ready advertisements',
    () async {
      final directory = await install('policy', {
        ..._manifest(),
        'authorizationPolicies': [authorizationPolicy],
      });
      // The fixture artifact is deliberately not executable. Discovery only reads
      // declarations; no backend can start or advertise these registrations here.
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.authorizationPolicies, [policyId]);
      await File.fromUri(directory.uri.resolve('backend.aot')).delete();
      final unavailable = await PreparedPluginCatalog.discover(root.path);
      expect(unavailable.installations.single.authorizationPolicies, [
        policyId,
      ]);
      expect(unavailable.issues.single.isAuthorizationPolicyIssue, isTrue);
      await File.fromUri(
        directory.uri.resolve('adele_plugin.installation.json'),
      ).writeAsString(jsonEncode(_manifest()));
      expect(installation.authorizationPolicies, [policyId]);
      expect(unavailable.installations.single.authorizationPolicies, [
        policyId,
      ]);
      final withoutDeclaration = await PreparedPluginCatalog.discover(
        root.path,
      );
      expect(
        withoutDeclaration.installations.single.authorizationPolicies,
        isEmpty,
      );
      expect(
        withoutDeclaration.issues.single.isAuthorizationPolicyIssue,
        isFalse,
      );
    },
  );

  test(
    'invalid frontend preserves authorization policies and healthy backend',
    () async {
      await install('policy', {
        ..._manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': {..._frontend(), 'unknown': true},
          },
        ),
        'authorizationPolicies': [authorizationPolicy],
      });
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.authorizationPolicies, [policyId]);
      expect(catalog.installations.single.backendArtifactUri, isNotNull);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
      expect(catalog.issues.single.isAuthorizationPolicyIssue, isFalse);
    },
  );

  for (final entry in <String, Map<String, Object?>>{
    'version': {..._manifest(), 'manifestVersion': 2},
    'envelope': {..._manifest(), 'unknown': true},
    'missing metadata': {..._manifest()}..remove('metadata'),
    'invalid metadata': {
      ..._manifest(),
      'metadata': {'id': 'org.example.plugin'},
    },
    'invalid identity': _manifest(id: 'invalid'),
    'components': {..._manifest(), 'components': null},
    'unknown component': _manifest(components: {'unknown': true}),
  }.entries) {
    for (final declaration in <Object?>[
      [authorizationPolicy],
      null,
      <Object?>[],
    ]) {
      test(
        'excluded ${entry.key} classifies policy issue for ${jsonEncode(declaration)}',
        () async {
          await install('invalid', {
            ...entry.value,
            'authorizationPolicies': declaration,
          });
          await install('sibling', _manifest(id: 'org.example.sibling'));
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(
            catalog.installations.single.metadata.id,
            PluginId('org.example.sibling'),
          );
          expect(catalog.installations.single.backendArtifactUri, isNotNull);
          expect(
            catalog.issues.single.isAuthorizationPolicyIssue,
            declaration is! List<Object?> || declaration.isNotEmpty,
          );
          expect(catalog.issues.single.component, isNull);
        },
      );
    }
  }

  for (final policyFirst in [false, true]) {
    for (final invalidEnvelope in [null, 'policy', 'peer']) {
      test(
        'duplicate PluginId preserves policy issue, first=$policyFirst invalid=$invalidEnvelope',
        () async {
          final policy = await install(policyFirst ? 'a' : 'z', {
            ..._manifest(),
            'authorizationPolicies': [authorizationPolicy],
            if (invalidEnvelope == 'policy') 'unknown': true,
          });
          await install(policyFirst ? 'z' : 'a', {
            ..._manifest(),
            if (invalidEnvelope == 'peer') 'unknown': true,
          });
          await install('sibling', _manifest(id: 'org.example.sibling'));
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(
            catalog.installations.single.metadata.id,
            PluginId('org.example.sibling'),
          );
          final conflicts = catalog.issues.where(
            (issue) => issue.message.contains('Duplicate PluginId'),
          );
          expect(conflicts, hasLength(2));
          final policyIssue = conflicts.singleWhere(
            (issue) => issue.isAuthorizationPolicyIssue,
          );
          expect(policyIssue.installationDirectory.uri, policy.uri);
          expect(policyIssue.pluginId, PluginId('org.example.plugin'));
          expect(policyIssue.component, isNull);
        },
      );
    }
  }

  test('excluded explicit empty policies do not become expectations', () async {
    await install('valid', {
      ..._manifest(),
      'authorizationPolicies': <Object?>[],
    });
    await install('invalid', {
      ..._manifest(),
      'authorizationPolicies': <Object?>[],
      'unknown': true,
    });
    await install('sibling', {
      ..._manifest(id: 'org.example.sibling'),
      'authorizationPolicies': [authorizationPolicy],
    });
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(
      catalog.installations.single.metadata.id,
      PluginId('org.example.sibling'),
    );
    expect(catalog.installations.single.authorizationPolicies, [policyId]);
    expect(catalog.issues, hasLength(3));
    expect(
      catalog.issues.map((issue) => issue.isAuthorizationPolicyIssue),
      everyElement(isFalse),
    );
  });

  test('backend consumption snapshots and serializes distinct keys', () async {
    final keys = [
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 2),
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
      CapabilityKey(id: CapabilityId('org.example.write'), majorVersion: 1),
    ];
    final installation = backendConsumer(capabilities: keys);
    expect(installation.backendConsumedCapabilities, keys);
    keys.clear();
    expect(installation.backendConsumedCapabilities, hasLength(3));
    expect(
      () => installation.backendConsumedCapabilities.clear(),
      throwsUnsupportedError,
    );
    expect(
      () => installation.backendConsumedCapabilities[0] =
          installation.backendConsumedCapabilities[1],
      throwsUnsupportedError,
    );
    final json = installation.backendConsumedCapabilitiesToJson();
    expect(json, [
      {'id': 'org.example.read', 'majorVersion': 2},
      consumedCapability,
      {'id': 'org.example.write', 'majorVersion': 1},
    ]);
    expect(
      jsonEncode(installation.backendConsumedCapabilitiesToJson()),
      jsonEncode(json),
    );
    await install(
      'consumer-only',
      _manifest(
        components: {
          'backend': {'artifact': 'backend.aot', 'consumesCapabilities': json},
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final parsed = catalog.installations.single;
    expect(parsed.frontend, isNull);
    expect(parsed.backendArtifactUri, isNotNull);
    expect(
      parsed.backendConsumedCapabilities,
      installation.backendConsumedCapabilities,
    );
    expect(parsed.backendConsumedCapabilitiesToJson(), json);
    json.first['majorVersion'] = 0;
    json.clear();
    expect(installation.backendConsumedCapabilities.first.majorVersion, 2);
    expect(installation.backendConsumedCapabilities, hasLength(3));
    expect(parsed.backendConsumedCapabilitiesToJson(), hasLength(3));
  });

  test('backend consumption constructor rejects duplicates and no backend', () {
    final key = CapabilityKey(
      id: CapabilityId('org.example.read'),
      majorVersion: 1,
    );
    expect(
      () => backendConsumer(
        capabilities: [
          key,
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
        ],
      ),
      throwsFormatException,
    );
    expect(
      () => backendConsumer(capabilities: [key], backend: false),
      throwsFormatException,
    );
    for (final backend in [false, true]) {
      final empty = backendConsumer(backend: backend);
      expect(empty.backendConsumedCapabilities, isEmpty);
      expect(empty.backendConsumedCapabilitiesToJson(), isEmpty);
      expect(
        () => empty.backendConsumedCapabilities.add(key),
        throwsUnsupportedError,
      );
    }
  });

  for (final count in [
    0,
    PreparedPluginInstallation.maxBackendConsumedCapabilities,
    PreparedPluginInstallation.maxBackendConsumedCapabilities + 1,
  ]) {
    test(
      'backend consumption enforces $count keys at both boundaries',
      () async {
        final keys = [
          for (var index = 0; index < count; index++)
            CapabilityKey(
              id: CapabilityId('org.example.read'),
              majorVersion: index + 1,
            ),
        ];
        final allowed =
            count <= PreparedPluginInstallation.maxBackendConsumedCapabilities;
        if (allowed) {
          expect(
            backendConsumer(capabilities: keys).backendConsumedCapabilities,
            keys,
          );
        } else {
          expect(
            () => backendConsumer(capabilities: keys),
            throwsFormatException,
          );
        }
        await install(
          'bounded',
          _manifest(
            components: {
              'backend': {
                'artifact': 'backend.aot',
                'consumesCapabilities': [
                  for (final key in keys)
                    {'id': key.id.value, 'majorVersion': key.majorVersion},
                ],
              },
              'frontend': _frontend(),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final installation = catalog.installations.single;
        expect(installation.frontend, isNotNull);
        if (allowed) {
          expect(catalog.issues, isEmpty);
          expect(installation.backendArtifactUri, isNotNull);
          expect(installation.backendConsumedCapabilities, keys);
        } else {
          expect(
            catalog.issues.single.component,
            PreparedPluginComponent.backend,
          );
          expect(catalog.issues.single.message, contains('must not exceed'));
          expect(installation.backendArtifactUri, isNull);
          expect(installation.backendConsumedCapabilities, isEmpty);
        }
      },
    );
  }

  final invalidBackendConsumption = <String, Object?>{
    for (final value in <Object?>[null, false, '', 1, {}])
      'non-array ${jsonEncode(value)}': value,
    for (final value in <Object?>[
      null,
      false,
      '',
      1,
      [],
      {},
      for (final field in consumedCapability.keys)
        {...consumedCapability}..remove(field),
      for (final id in <Object?>[
        null,
        1,
        false,
        [],
        {},
        '',
        '  ',
        'read',
        'Org.example.read',
        'org.example.read ',
        'org.example..read',
        'org.example.r\u00e9ad',
      ])
        {...consumedCapability, 'id': id},
      for (final version in <Object?>[null, false, '1', 1.0, [], {}, 0, -1])
        {...consumedCapability, 'majorVersion': version},
      for (final field in [
        'unknown',
        'providerId',
        'serviceId',
        'pluginId',
        'configuration',
        'environmentId',
        'permissions',
      ])
        {...consumedCapability, field: 'org.example.value'},
    ])
      'invalid entry ${jsonEncode(value)}': [value],
    'duplicate keys': [
      consumedCapability,
      {...consumedCapability},
    ],
  };
  for (final entry in invalidBackendConsumption.entries) {
    test('backend consumption rejects ${entry.key} in backend only', () async {
      await install(
        'invalid-consumer',
        _manifest(
          components: {
            'backend': {
              'artifact': 'backend.aot',
              'consumesCapabilities': entry.value,
            },
            'frontend': _frontend(),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      expect(installation.backendConsumedCapabilities, isEmpty);
      expect(installation.frontend, isNotNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.backend);
      expect(catalog.issues.single.message, contains('consumesCapabilities'));
    });
  }

  test('missing backend artifact drops consumption metadata with it', () async {
    await install(
      'missing-backend',
      _manifest(
        components: {
          'backend': {
            'artifact': 'missing.aot',
            'consumesCapabilities': [consumedCapability],
          },
          'frontend': _frontend(),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.installations.single.backendArtifactUri, isNull);
    expect(catalog.installations.single.backendConsumedCapabilities, isEmpty);
    expect(catalog.installations.single.frontend, isNotNull);
    expect(catalog.issues.single.component, PreparedPluginComponent.backend);
  });

  test('invalid frontend does not drop valid backend consumption', () async {
    await install(
      'invalid-frontend',
      _manifest(
        components: {
          'backend': {
            'artifact': 'backend.aot',
            'consumesCapabilities': [consumedCapability],
          },
          'frontend': {..._frontend(), 'consumesCapabilities': <Object?>[]},
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.installations.single.backendArtifactUri, isNotNull);
    expect(catalog.installations.single.backendConsumedCapabilitiesToJson(), [
      consumedCapability,
    ]);
    expect(catalog.installations.single.frontend, isNull);
    expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
  });

  for (final location in ['manifest', 'metadata', 'components']) {
    for (final field in [
      'consumesCredentialSlots',
      'managesCredentialSlots',
      'appliesRecordTypes',
    ]) {
      test('$field is rejected at $location level', () async {
        final manifest = _manifest();
        final target = location == 'manifest'
            ? manifest
            : Map<String, Object?>.of(
                manifest[location]! as Map<String, Object?>,
              );
        target[field] = <Object?>[];
        if (location != 'manifest') manifest[location] = target;
        await install('misplaced', manifest);
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, isEmpty);
        expect(catalog.issues.single.component, isNull);
        expect(catalog.issues.single.message, contains('unsupported fields'));
      });
    }
    test('record consumption is rejected at $location level', () async {
      final manifest = _manifest();
      final target = location == 'manifest'
          ? manifest
          : Map<String, Object?>.of(
              manifest[location]! as Map<String, Object?>,
            );
      target['consumesRecordTypes'] = <Object?>[];
      if (location != 'manifest') manifest[location] = target;
      await install('misplaced', manifest);
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, isEmpty);
      expect(catalog.issues.single.component, isNull);
      expect(catalog.issues.single.message, contains('unsupported fields'));
    });
    test('backend consumption is rejected at $location level', () async {
      final manifest = _manifest();
      final target = location == 'manifest'
          ? manifest
          : Map<String, Object?>.of(
              manifest[location]! as Map<String, Object?>,
            );
      target['consumesCapabilities'] = <Object?>[];
      if (location != 'manifest') manifest[location] = target;
      await install('misplaced', manifest);
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, isEmpty);
      expect(catalog.issues.single.component, isNull);
      expect(catalog.issues.single.message, contains('unsupported fields'));
    });
  }

  test(
    'frontend component cannot request records or activate a backend',
    () async {
      await install(
        'frontend-only',
        _manifest(
          components: {
            'frontend': {..._frontend(), 'consumesRecordTypes': <Object?>[]},
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.backendArtifactUri, isNull);
      expect(catalog.installations.single.backendConsumedRecordTypes, isEmpty);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    },
  );

  for (final backend in [false, true]) {
    for (final field in ['consumesCredentialSlots', 'managesCredentialSlots']) {
      test('frontend rejects $field with backend=$backend', () async {
        await install(
          'frontend',
          _manifest(
            components: {
              if (backend) 'backend': {'artifact': 'backend.aot'},
              'frontend': {..._frontend(), field: <Object?>[]},
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, backend ? isNotNull : isNull);
        expect(installation.backendConsumedCredentialSlots, isEmpty);
        expect(installation.backendManagedCredentialSlots, isEmpty);
        expect(installation.frontend, isNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      });
    }
  }

  test(
    'decodes ordered typed descriptors without decoding EVC bytes',
    () async {
      final directory = await install(
        'frontend',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [_toolActivity, _session, _modelNativeActivity],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final frontend = catalog.installations.single.frontend!;
      expect(frontend.artifactUri, directory.uri.resolve('frontend.evc'));
      expect(frontend.artifactUri.scheme, 'file');
      expect(frontend.artifactUri.isAbsolute, isTrue);
      expect(frontend.presentations, hasLength(3));
      expect(frontend.extensions, isEmpty);
      expect(() => frontend.extensions.clear(), throwsUnsupportedError);
      final tool =
          frontend.presentations[0] as PreparedToolActivityPresentation;
      expect(tool.library, _toolActivity['library']);
      expect(tool.toolId, ToolId(_toolActivity['toolId']!));
      expect(
        tool.inspectionExtensionId,
        ExtensionId(_toolActivity['inspectionExtensionId']!),
      );
      expect(
        tool.compactExtensionId,
        ExtensionId(_toolActivity['compactExtensionId']!),
      );
      expect(tool.inspectionEntrypoint, _toolActivity['inspectionEntrypoint']);
      expect(tool.compactEntrypoint, _toolActivity['compactEntrypoint']);
      expect(tool.backendServices, isEmpty);
      expect(tool.consoleExtensions, isEmpty);
      final session =
          frontend.presentations[1] as PreparedMainContentPresentation;
      expect(session.library, _session['library']);
      expect(
        session.extensionId,
        ExtensionId(_session['extensionId']! as String),
      );
      expect(session.entrypoint, _session['entrypoint']);
      expect(session.initialize, _session['initialize']);
      expect(session.sessionExecution, isFalse);
      expect(session.sessionFeedback, isFalse);
      expect(session.backendServices, isEmpty);
      expect(session.optionalBackendServices, isEmpty);
      expect(session.capabilities, isEmpty);
      expect(session.environmentReadCapabilities, isEmpty);
      expect(session.environmentBufferedProcessCapabilities, isEmpty);
      expect(session.strategyAffinity, PreparedStrategyAffinity.independent);
      expect(() => session.backendServices.clear(), throwsUnsupportedError);
      expect(() => session.capabilities.clear(), throwsUnsupportedError);
      expect(
        () => session.environmentReadCapabilities.clear(),
        throwsUnsupportedError,
      );
      expect(
        () => session.environmentBufferedProcessCapabilities.clear(),
        throwsUnsupportedError,
      );
      expect(session.actions, isEmpty);
      expect(session.operations, isEmpty);
      expect(session.closeOperation, isNull);
      expect(session.exitOperation, isNull);
      expect(session.displaySourceFileOperation, isNull);
      expect(session.retainedData, isFalse);
      expect(session.nativeCodeEditor, isFalse);
      expect(session.richDocumentEditor, isFalse);
      expect(session.environmentTextFiles, isFalse);
      expect(session.canRequestSourceDisplay, isFalse);
      expect(session.canInspectSessionContent, isFalse);
      expect(() => session.actions.clear(), throwsUnsupportedError);
      expect(() => session.operations.clear(), throwsUnsupportedError);
      final native =
          frontend.presentations[2] as PreparedModelNativeActivityPresentation;
      expect(native.library, _modelNativeActivity['library']);
      expect(native.presentationKind, _modelNativeActivity['presentationKind']);
      expect(
        native.inspectionExtensionId,
        ExtensionId(_modelNativeActivity['inspectionExtensionId']!),
      );
      expect(
        native.compactExtensionId,
        ExtensionId(_modelNativeActivity['compactExtensionId']!),
      );
      expect(
        native.inspectionEntrypoint,
        _modelNativeActivity['inspectionEntrypoint'],
      );
      expect(
        native.compactEntrypoint,
        _modelNativeActivity['compactEntrypoint'],
      );
      expect(() => frontend.presentations.clear(), throwsUnsupportedError);

      final descriptors = frontend.presentations.toList();
      final copy = PreparedFrontendComponent(
        artifactUri: frontend.artifactUri,
        presentations: descriptors,
      );
      descriptors.clear();
      expect(copy.presentations, frontend.presentations);
      expect(() => copy.presentations.clear(), throwsUnsupportedError);
      expect(copy.extensions, isEmpty);
      expect(() => copy.extensions.clear(), throwsUnsupportedError);
    },
  );

  test(
    'Tool Inspection allowlists are optional, explicit and immutable',
    () async {
      await install(
        'inspection',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {
                  ..._toolActivity,
                  'backendServices': ['example.read'],
                  'consoleExtensions': ['org.example.output'],
                },
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final descriptor =
          catalog.installations.single.frontend!.presentations.single
              as PreparedToolActivityPresentation;
      expect(descriptor.backendServices, ['example.read']);
      expect(descriptor.consoleExtensions, [ExtensionId('org.example.output')]);
      expect(() => descriptor.backendServices.clear(), throwsUnsupportedError);
      expect(
        () => descriptor.consoleExtensions.clear(),
        throwsUnsupportedError,
      );
    },
  );

  for (final entry in <String, Object?>{
    'non-list services': 'example.read',
    'non-string service': [1],
    'blank service': [''],
    'duplicate services': ['example.read', 'example.read'],
  }.entries) {
    test('Tool Inspection rejects ${entry.key}', () async {
      await install(
        'inspection',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {..._toolActivity, 'backendServices': entry.value},
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }

  for (final targets in <Object?>[
    'org.example.output',
    [1],
    ['not-an-extension-id'],
    ['org.example.output', 'org.example.output'],
  ]) {
    test('Tool Inspection rejects invalid console targets $targets', () async {
      await install(
        'inspection',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {..._toolActivity, 'consoleExtensions': targets},
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }

  const editor = {
    'role': 'settingsFieldEditor',
    'extensionId': 'org.example.plugin.editor',
    'library': 'package:example_frontend/editor.dart',
    'entrypoint': 'buildEditor',
  };
  const behavior = {
    'kind': 'settingsFormBehavior',
    'extensionId': 'org.example.plugin.form',
    'library': 'package:example_frontend/form.dart',
    'entrypoint': 'evaluate',
  };
  Future<PreparedPluginCatalog> withBehaviors(List<Object?> extensions) async {
    await install(
      'form',
      _manifest(
        components: {
          'frontend': {..._frontend(), 'extensions': extensions},
        },
      ),
    );
    return PreparedPluginCatalog.discover(root.path);
  }

  test(
    'form behavior round trips without a backend or active record declaration',
    () async {
      final catalog = await withBehaviors([behavior]);
      expect(catalog.issues, isEmpty);
      final descriptor =
          catalog.installations.single.frontend!.extensions.single
              as PreparedSettingsFormBehaviorExtension;
      expect(descriptor.toJson(), behavior);
    },
  );
  for (final (name, entries) in <(String, List<Object?>)>[
    ('duplicate', [behavior, behavior]),
    for (final key in behavior.keys)
      (
        'missing $key',
        [
          {...behavior}..remove(key),
        ],
      ),
    for (final (key, value) in <(String, Object?)>[
      ('extensionId', 'org.example.other'),
      ('extensionId', 'org.example.plugin.extra.form'),
      ('library', 'package:example/../escape.dart'),
      ('entrypoint', 'Factory.method'),
      ('capabilities', []),
      ('backendServices', []),
      ('associatedAccess', []),
    ])
      (
        '$key $value',
        [
          {...behavior, key: value},
        ],
      ),
  ]) {
    test('form behavior rejects $name', () async {
      final catalog = await withBehaviors(entries);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }
  const observe = {
    'id': 'example.source',
    'majorVersion': 1,
    'serviceId': 'source',
  };
  const invoke = {
    'id': 'example.lookup',
    'majorVersion': 2,
    'serviceId': 'lookup',
  };
  const associated = {'observe': observe, 'invokeAssociated': invoke};

  test(
    'associated access roundtrips only the declared pair and roles',
    () async {
      final declaration = {
        ...editor,
        'associatedAccess': [associated],
      };
      await install(
        'editor',
        _manifest(
          components: {
            'frontend': _frontend(presentations: [declaration]),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final descriptor =
          catalog.installations.single.frontend!.presentations.single
              as PreparedSettingsFieldEditorPresentation;
      expect(descriptor.toJson(), declaration);
      expect(
        descriptor.associatedAccess.single.associatedCapability.majorVersion,
        2,
      );
      expect(descriptor.associatedAccess.clear, throwsUnsupportedError);
    },
  );
  test(
    'settings field editor roundtrips without a backend or schema',
    () async {
      await install(
        'editor',
        _manifest(
          components: {
            'frontend': _frontend(presentations: [editor]),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      expect(installation.recordsSchema, isNull);
      final descriptor =
          installation.frontend!.presentations.single
              as PreparedSettingsFieldEditorPresentation;
      expect(descriptor.extensionId, ExtensionId('org.example.plugin.editor'));
      expect(descriptor.associatedAccess, isEmpty);
      expect(descriptor.toJson(), editor);
    },
  );

  test(
    'constructed installations reject foreign and duplicate field editor IDs',
    () {
      final descriptor = PreparedSettingsFieldEditorPresentation(
        extensionId: ExtensionId('org.example.plugin.editor'),
        library: 'package:example_frontend/editor.dart',
        entrypoint: 'buildEditor',
      );
      for (final (owner, editors) in [
        ('org.example', [descriptor]),
        ('org.example.plugin', [descriptor, descriptor]),
      ]) {
        expect(
          () => PreparedPluginInstallation(
            metadata: PluginMetadata(
              id: PluginId(owner),
              version: '1',
              displayName: 'Example',
            ),
            installationDirectory: root,
            backendArtifactUri: null,
            frontend: PreparedFrontendComponent(
              artifactUri: root.uri.resolve('frontend.evc'),
              presentations: editors,
            ),
          ),
          throwsFormatException,
        );
      }
    },
  );

  for (final (name, presentations) in <(String, List<Object?>)>[
    for (final key in editor.keys)
      (
        'missing $key',
        [
          {...editor}..remove(key),
        ],
      ),
    for (final (key, value) in <(String, Object?)>[
      ('extensionId', null),
      ('extensionId', 'org.example.plugin.Bad'),
      ('extensionId', 'org.example.plugin'),
      ('extensionId', 'org.example.plugin-other.editor'),
      ('extensionId', 'org.example.plugin.nested.editor'),
      ('extensionId', 'org.example.editor'),
      ('library', 'package:example_frontend/../other.dart'),
      ('entrypoint', 'Editor.build'),
      ('backendServices', []),
      ('providerField', 'provider'),
      ('capabilities', [observe]),
      ('associatedAccess', null),
      ('associatedAccess', associated),
      ('associatedAccess', [associated, associated]),
      ('associatedAccess', List.filled(9, associated)),
      (
        'associatedAccess',
        [
          {'observe': observe},
        ],
      ),
      (
        'associatedAccess',
        [
          {'invokeAssociated': invoke},
        ],
      ),
      (
        'associatedAccess',
        [
          {...associated, 'backend': 'foreign'},
        ],
      ),
      (
        'associatedAccess',
        [
          {...associated, 'invokeAssociated': observe},
        ],
      ),
      for (final side in ['observe', 'invokeAssociated'])
        for (final invalid in [
          null,
          'example.source',
          for (final key in observe.keys) {...observe}..remove(key),
          {...observe, 'method': '*'},
          {...observe, 'id': 'invalid ID'},
          {...observe, 'majorVersion': 0},
          {...observe, 'majorVersion': '1'},
          {...observe, 'serviceId': '*'},
          {...observe, 'serviceId': 'a' * 257},
        ])
          (
            'associatedAccess',
            [
              {...associated, side: invalid},
            ],
          ),
    ])
      (
        '$key = $value',
        [
          {...editor, key: value},
        ],
      ),
    (
      'duplicate ID',
      [
        editor,
        {...editor, 'entrypoint': 'buildOtherEditor'},
      ],
    ),
    (
      'another role requesting associated access',
      [
        {
          ...editor,
          'role': 'sessionAccessory',
          'location': 'execution-configuration',
          'order': 0,
          'associatedAccess': [associated],
        },
      ],
    ),
  ]) {
    test('malformed field editor ($name) rejects only the frontend', () async {
      await install(
        'invalid',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(presentations: presentations),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.installations.single.backendArtifactUri, isNotNull);
    });
  }

  test(
    'Session accessory is frontend-only, with an immutable allowlist',
    () async {
      final services = ['example.read', 'example.configure'];
      final descriptor = PreparedSessionAccessoryPresentation(
        extensionId: ExtensionId('org.example.accessory'),
        location: 'execution-configuration',
        order: -1,
        library: 'package:example_frontend/accessory.dart',
        entrypoint: 'buildAccessory',
        backendServices: services,
      );
      services.clear();
      final json = descriptor.toJson();
      expect(json, {
        ..._sessionAccessory,
        'backendServices': ['example.read', 'example.configure'],
      });
      await install(
        'accessory',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                _sessionAccessory,
                {
                  ...json,
                  'extensionId': 'org.example.with-backend',
                  'observesRecordTypes': <String>[],
                },
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      final parsed = installation.frontend!.presentations
          .cast<PreparedSessionAccessoryPresentation>();
      expect(parsed.first.toJson(), {
        ..._sessionAccessory,
        'backendServices': <String>[],
      });
      expect(parsed.last.toJson(), {
        ...json,
        'extensionId': 'org.example.with-backend',
      });
      expect(parsed.first.observesRecordTypes, isEmpty);
      expect(parsed.last.observesRecordTypes, isEmpty);
      expect(parsed.last.backendServices.clear, throwsUnsupportedError);
      expect(descriptor.backendServices.clear, throwsUnsupportedError);
    },
  );

  test(
    'record observation field is exclusive to Session accessories',
    () async {
      await install(
        'invalid',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {..._session, 'observesRecordTypes': <String>[]},
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    },
  );

  for (final entry in <String, Map<String, Object?>>{
    for (final field in _sessionAccessory.keys)
      'missing $field': {..._sessionAccessory}..remove(field),
    for (final (field, invalidValues) in <(String, List<Object?>)>[
      ('extensionId', ['not-an-id', null]),
      ('location', ['unknown', ' execution-configuration', null]),
      ('order', [null, 1.0, '1', false]),
      ('library', ['accessory.dart', 'package:example/../accessory.dart']),
      ('entrypoint', ['Accessory.build', 'build()', '']),
      (
        'observesRecordTypes',
        [
          null,
          'org.example.plugin.api',
          {},
          [false],
          [null],
          [''],
          ['bad/id'],
          ['org.example.plugin.${'a' * PreparedRecordsSchema.maxIdLength}'],
        ],
      ),
      (
        'backendServices',
        [
          null,
          'example.read',
          [false],
          [''],
          ['example/read'],
          ['a', 'a'],
        ],
      ),
    ])
      for (final value in invalidValues)
        '$field = ${jsonEncode(value)}': {..._sessionAccessory, field: value},
    for (final field in [
      'sessionId',
      'configurationContext',
      'strategyId',
      'strategyAffinity',
      'sessionExecution',
      'sessionFeedback',
      'optionalBackendServices',
      'operations',
      'actions',
      'retainedData',
      'unknown',
    ])
      'unsupported $field': {..._sessionAccessory, field: true},
  }.entries) {
    test(
      'Session accessory rejects ${entry.key} without losing backend',
      () async {
        await install(
          'invalid',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(presentations: [_session, entry.value]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      },
    );
  }

  PreparedSessionContentInspection sessionContentInspection({
    String contentKind = 'org.example.review-comments',
    String library = 'package:example_frontend/inspection.dart',
    String entrypoint = 'buildInspection',
    Iterable<String> backendServices = const [],
  }) => PreparedSessionContentInspection(
    extensionId: ExtensionId('org.example.session-content-inspection'),
    contentKind: contentKind,
    library: library,
    entrypoint: entrypoint,
    backendServices: backendServices,
  );

  for (final explicitServices in [false, true]) {
    test(
      'Session content Inspection is frontend-only with explicit defaults=$explicitServices',
      () async {
        await install(
          'inspection',
          _manifest(
            components: {
              'frontend': _frontend(
                presentations: [
                  {
                    ..._sessionContentInspection,
                    if (explicitServices) 'backendServices': <String>[],
                  },
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, isNull);
        final parsed =
            installation.frontend!.presentations.single
                as PreparedSessionContentInspection;
        expect(
          parsed.extensionId,
          ExtensionId('org.example.session-content-inspection'),
        );
        expect(parsed.contentKind, _sessionContentInspection['contentKind']);
        expect(parsed.library, _sessionContentInspection['library']);
        expect(parsed.entrypoint, _sessionContentInspection['entrypoint']);
        expect(parsed.backendServices, isEmpty);
        expect(parsed.backendServices.clear, throwsUnsupportedError);
        expect(parsed.toJson(), {
          ..._sessionContentInspection,
          'backendServices': <String>[],
        });
        expect(sessionContentInspection().toJson(), parsed.toJson());
      },
    );
  }

  test(
    'Session content Inspection snapshots and roundtrips supporting services',
    () async {
      final services = ['example.read', 'example.watch'];
      final descriptor = sessionContentInspection(backendServices: services);
      services.clear();
      expect(descriptor.backendServices, ['example.read', 'example.watch']);
      expect(descriptor.backendServices.clear, throwsUnsupportedError);
      final json = descriptor.toJson();
      await install(
        'inspection',
        _manifest(
          components: {
            'frontend': _frontend(presentations: [json]),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final parsed =
          catalog.installations.single.frontend!.presentations.single
              as PreparedSessionContentInspection;
      expect(parsed.toJson(), json);
      (json['backendServices']! as List).clear();
      json.clear();
      expect(descriptor.backendServices, ['example.read', 'example.watch']);
      expect(parsed.backendServices, descriptor.backendServices);
      expect(parsed.backendServices.clear, throwsUnsupportedError);
    },
  );

  test(
    'Session content Inspection accepts the public content-kind bound',
    () async {
      expect(PreparedSessionContentInspection.maxContentKindLength, 128);
      for (final kind in ['a.b', 'org.example.review-v2', 'a.${'b' * 126}']) {
        final descriptor = sessionContentInspection(contentKind: kind);
        expect(descriptor.contentKind, kind);
        await install(
          'kind-${kind.length}',
          _manifest(
            id: 'org.example.kind-${kind.length}',
            components: {
              'frontend': _frontend(presentations: [descriptor.toJson()]),
            },
          ),
        );
      }
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      expect(catalog.installations, hasLength(3));
    },
  );

  for (final kind in [
    '',
    'review',
    'Org.example.review',
    'org.example.2review',
    'org..review',
    '.org.review',
    'org.review.',
    'org.review-',
    'org.-review',
    'org.re--view',
    'org.re_view',
    'org.re/view',
    'org.re:view',
    ' org.review',
    'org.review ',
    'org.review\n',
    'org.re\tview',
    'org.re\u0000view',
    'org.re\u007fview',
    'org.r\u00e9view',
    'a.${'b' * 127}',
    'private-payload' * 10000,
  ]) {
    test(
      'Session content Inspection rejects kind ${kind.length > 128 ? 'length ${kind.length}' : jsonEncode(kind)} safely',
      () async {
        expect(
          () => sessionContentInspection(contentKind: kind),
          throwsA(
            isA<FormatException>()
                .having((error) => error.source, 'source', isNull)
                .having(
                  (error) => error.toString(),
                  'safe diagnostic',
                  kind.isEmpty ? isNotEmpty : isNot(contains(kind)),
                ),
          ),
        );
        await install(
          'invalid-kind',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(
                presentations: [
                  {..._sessionContentInspection, 'contentKind': kind},
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
        expect(catalog.issues.single.message, contains('contentKind'));
        if (kind.isNotEmpty) {
          expect(catalog.issues.single.message, isNot(contains(kind)));
        }
      },
    );
  }

  test(
    'Session content Inspection constructor validates presentation and services',
    () {
      for (final create in <Object Function()>[
        () => sessionContentInspection(library: 'inspection.dart'),
        () => sessionContentInspection(
          library: 'package:example/../inspection.dart',
        ),
        () => sessionContentInspection(entrypoint: 'Inspection.build'),
        () => sessionContentInspection(entrypoint: 'build()'),
        () => sessionContentInspection(backendServices: ['']),
        () => sessionContentInspection(backendServices: ['example/read']),
        () => sessionContentInspection(
          backendServices: ['example.read', 'example.read'],
        ),
      ]) {
        expect(create, throwsFormatException);
      }
    },
  );

  final invalidSessionContentInspection = <String, Object?>{
    for (final field in _sessionContentInspection.keys)
      'missing $field': {..._sessionContentInspection}..remove(field),
    for (final field in _sessionContentInspection.keys)
      for (final value in <Object?>[null, false, 1, [], {}])
        'invalid $field ${jsonEncode(value)}': {
          ..._sessionContentInspection,
          field: value,
        },
    'unknown role': {..._sessionContentInspection, 'role': 'sessionInspection'},
    'invalid extension': {
      ..._sessionContentInspection,
      'extensionId': 'inspection',
    },
    for (final library in [
      'inspection.dart',
      'file:///inspection.dart',
      'package:example/../inspection.dart',
      'package:example//inspection.dart',
      'package:example/inspection.dart?query',
    ])
      'invalid library $library': {
        ..._sessionContentInspection,
        'library': library,
      },
    for (final entrypoint in [
      'Inspection.build',
      'build()',
      '1build',
      'build\n',
    ])
      'invalid entrypoint ${jsonEncode(entrypoint)}': {
        ..._sessionContentInspection,
        'entrypoint': entrypoint,
      },
    for (final services in <Object?>[
      null,
      'example.read',
      false,
      1,
      {},
      [null],
      [1],
      [''],
      ['example/read'],
      ['example.read', 'example.read'],
    ])
      'invalid services ${jsonEncode(services)}': {
        ..._sessionContentInspection,
        'backendServices': services,
      },
    for (final field in [
      'unknown',
      'libraryUri',
      'sessionId',
      'occurrenceId',
      'sessionExecution',
      'sessionFeedback',
      'strategyId',
      'strategyAffinity',
      'environmentId',
      'environmentTextFiles',
      'optionalBackendServices',
      'consoleExtensions',
      'actions',
      'operations',
      'retainedData',
      'nativeCodeEditor',
    ])
      'unsupported $field': {..._sessionContentInspection, field: true},
  };
  for (final entry in invalidSessionContentInspection.entries) {
    test(
      'Session content Inspection ${entry.key} rejects only frontend',
      () async {
        await install(
          'invalid-inspection',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(presentations: [_session, entry.value]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      },
    );
  }

  test('Main Content is data-only, ordered and frontend-only', () async {
    await install(
      'panes',
      _manifest(
        components: {
          'frontend': _frontend(presentations: [_mainContent]),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.backendArtifactUri, isNull);
    final descriptor =
        installation.frontend!.presentations.single
            as PreparedMainContentPresentation;
    expect(descriptor.extensionId, ExtensionId('org.example.main-content'));
    expect(descriptor.order, 200);
    expect(descriptor.library, 'package:example_frontend/main_content.dart');
    expect(descriptor.initialize, 'initializePanes');
    expect(descriptor.entrypoint, 'buildPane');
    for (final order in [-200, 0, 100, 200]) {
      expect(
        PreparedMainContentPresentation(
          extensionId: descriptor.extensionId,
          order: order,
          library: descriptor.library,
          initialize: descriptor.initialize,
          entrypoint: descriptor.entrypoint,
        ).order,
        order,
      );
    }
  });

  test(
    'Main Content constructor validates both callable names and library',
    () {
      for (final (library, initialize, entrypoint) in [
        ('pane.dart', 'initializePanes', 'buildPane'),
        ('package:example/../pane.dart', 'initializePanes', 'buildPane'),
        ('package:example/pane.dart', 'Pane.initialize', 'buildPane'),
        ('package:example/pane.dart', 'initializePanes', 'buildPane()'),
      ]) {
        expect(
          () => PreparedMainContentPresentation(
            extensionId: ExtensionId('org.example.main-content'),
            order: 200,
            library: library,
            initialize: initialize,
            entrypoint: entrypoint,
          ),
          throwsFormatException,
        );
      }
    },
  );

  const mainContentAction = {
    'id': 'open',
    'label': 'Open Source...',
    'entrypoint': 'openSourceInput',
  };
  const mainContentOperations = {
    'display': 'displaySource',
    'save': 'saveSource',
    'close': 'closeSource',
    'exit': 'closeSources',
  };
  const mainContentCapability = {'id': 'org.example.read', 'majorVersion': 1};
  const capabilityFields = [
    'capabilities',
    'environmentReadCapabilities',
    'environmentBufferedProcessCapabilities',
  ];

  for (final field in capabilityFields) {
    for (final capabilities in [
      <Map<String, Object?>>[],
      [
        mainContentCapability,
        {'id': 'org.example.read', 'majorVersion': 2},
        {'id': 'org.example.write', 'majorVersion': 1},
      ],
    ]) {
      test(
        'Main Content accepts ${capabilities.length} $field keys without backend or providers',
        () async {
          await install(
            'capability-consumer',
            _manifest(
              components: {
                'frontend': _frontend(
                  presentations: [
                    {..._mainContent, field: capabilities},
                  ],
                ),
              },
            ),
          );
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.issues, isEmpty);
          final installation = catalog.installations.single;
          expect(installation.backendArtifactUri, isNull);
          final descriptor =
              installation.frontend!.presentations.single
                  as PreparedMainContentPresentation;
          final declarations = {
            'capabilities': descriptor.capabilities,
            'environmentReadCapabilities':
                descriptor.environmentReadCapabilities,
            'environmentBufferedProcessCapabilities':
                descriptor.environmentBufferedProcessCapabilities,
          };
          final keys = declarations[field]!;
          for (final other in capabilityFields.where(
            (other) => other != field,
          )) {
            expect(declarations[other], isEmpty);
          }
          expect(keys, [
            for (final capability in capabilities)
              CapabilityKey(
                id: CapabilityId(capability['id']! as String),
                majorVersion: capability['majorVersion']! as int,
              ),
          ]);
          expect(() => keys.clear(), throwsUnsupportedError);
          expect(descriptor.sessionExecution, isFalse);
          expect(descriptor.backendServices, isEmpty);
          expect(
            descriptor.strategyAffinity,
            PreparedStrategyAffinity.independent,
          );
        },
      );
    }
  }

  test(
    'Main Content decodes explicit actions, operations and permissions',
    () async {
      await install(
        'source',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {
                  ..._mainContent,
                  'actions': [mainContentAction],
                  'operations': mainContentOperations,
                  'closeOperation': 'close',
                  'exitOperation': 'exit',
                  'displaySourceFileOperation': 'display',
                  'retainedData': true,
                  'nativeCodeEditor': true,
                  'environmentTextFiles': true,
                },
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      final descriptor =
          installation.frontend!.presentations.single
              as PreparedMainContentPresentation;
      expect(descriptor.actions.single.id, 'open');
      expect(descriptor.actions.single.label, 'Open Source...');
      expect(descriptor.actions.single.entrypoint, 'openSourceInput');
      expect(descriptor.operations, mainContentOperations);
      expect(descriptor.closeOperation, 'close');
      expect(descriptor.exitOperation, 'exit');
      expect(descriptor.displaySourceFileOperation, 'display');
      expect(descriptor.retainedData, isTrue);
      expect(descriptor.nativeCodeEditor, isTrue);
      expect(descriptor.environmentTextFiles, isTrue);
      expect(descriptor.sessionExecution, isFalse);
      expect(descriptor.backendServices, isEmpty);
      expect(descriptor.strategyAffinity, PreparedStrategyAffinity.independent);
      expect(() => descriptor.actions.clear(), throwsUnsupportedError);
      expect(() => descriptor.operations.clear(), throwsUnsupportedError);
    },
  );

  PreparedMainContentPresentation mainContent({
    Iterable<CapabilityKey> capabilities = const [],
    Iterable<CapabilityKey> environmentReadCapabilities = const [],
    Iterable<CapabilityKey> environmentBufferedProcessCapabilities = const [],
    List<PreparedMainContentAction> actions = const [],
    Map<String, String> operations = const {},
    String? closeOperation,
    String? exitOperation,
    String? displaySourceFileOperation,
    bool retainedData = false,
    bool nativeCodeEditor = false,
    bool richDocumentEditor = false,
    bool environmentTextFiles = false,
    bool canRequestSourceDisplay = false,
    bool canInspectSessionContent = false,
    bool sessionExecution = false,
    bool sessionFeedback = false,
  }) => PreparedMainContentPresentation(
    extensionId: ExtensionId('org.example.main-content'),
    order: 200,
    library: 'package:example_frontend/main_content.dart',
    initialize: 'initializePanes',
    entrypoint: 'buildPane',
    capabilities: capabilities,
    environmentReadCapabilities: environmentReadCapabilities,
    environmentBufferedProcessCapabilities:
        environmentBufferedProcessCapabilities,
    actions: actions,
    operations: operations,
    closeOperation: closeOperation,
    exitOperation: exitOperation,
    displaySourceFileOperation: displaySourceFileOperation,
    retainedData: retainedData,
    nativeCodeEditor: nativeCodeEditor,
    richDocumentEditor: richDocumentEditor,
    environmentTextFiles: environmentTextFiles,
    canRequestSourceDisplay: canRequestSourceDisplay,
    canInspectSessionContent: canInspectSessionContent,
    sessionExecution: sessionExecution,
    sessionFeedback: sessionFeedback,
  );

  test('Session content Inspection requests default denied', () {
    expect(mainContent().canInspectSessionContent, isFalse);
    expect(mainContent().toJson()['canInspectSessionContent'], isFalse);
  });

  for (final granted in [false, true]) {
    for (final execution in [false, true]) {
      test(
        'Session content Inspection opt-in $granted is independent of execution $execution',
        () async {
          final descriptor = mainContent(
            canInspectSessionContent: granted,
            sessionExecution: execution,
          );
          await install(
            'inspection-consumer',
            _manifest(
              components: {
                'frontend': _frontend(presentations: [descriptor.toJson()]),
              },
            ),
          );
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.issues, isEmpty);
          final installation = catalog.installations.single;
          final parsed =
              installation.frontend!.presentations.single
                  as PreparedMainContentPresentation;
          expect(parsed.canInspectSessionContent, granted);
          expect(parsed.sessionExecution, execution);
          expect(parsed.toJson(), descriptor.toJson());
          expect(installation.backendArtifactUri, isNull);
          expect(parsed.backendServices, isEmpty);
          expect(parsed.optionalBackendServices, isEmpty);
          expect(parsed.strategyAffinity, PreparedStrategyAffinity.independent);
          expect(parsed.capabilities, isEmpty);
          expect(parsed.environmentReadCapabilities, isEmpty);
          expect(parsed.environmentBufferedProcessCapabilities, isEmpty);
          expect(parsed.environmentTextFiles, isFalse);
          expect(parsed.sessionFeedback, isFalse);
          expect(parsed.actions, isEmpty);
          expect(parsed.operations, isEmpty);
        },
      );
    }
  }

  test('Session feedback defaults denied without an explicit declaration', () {
    expect(mainContent().sessionFeedback, isFalse);
    expect(mainContent().toJson()['sessionFeedback'], isFalse);
  });

  for (final granted in [false, true]) {
    test(
      'Session feedback is an independent roundtripped opt-in $granted',
      () async {
        final descriptor = mainContent(sessionFeedback: granted);
        await install(
          'feedback',
          _manifest(
            components: {
              'frontend': _frontend(presentations: [descriptor.toJson()]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        final parsed =
            installation.frontend!.presentations.single
                as PreparedMainContentPresentation;
        expect(parsed.sessionFeedback, granted);
        expect(parsed.toJson(), descriptor.toJson());
        expect(installation.backendArtifactUri, isNull);
        expect(parsed.sessionExecution, isFalse);
        expect(parsed.backendServices, isEmpty);
        expect(parsed.optionalBackendServices, isEmpty);
        expect(parsed.strategyAffinity, PreparedStrategyAffinity.independent);
        expect(parsed.actions, isEmpty);
        expect(parsed.operations, isEmpty);
      },
    );
  }

  test(
    'stock Diff alone opts into Session feedback without execution affinity',
    () async {
      for (final entry in stockFrontendDescriptors.entries) {
        await install(
          entry.key,
          _manifest(
            id: entry.key,
            components: {
              'frontend': _frontend(
                presentations: [
                  for (final descriptor in entry.value)
                    // Include out-of-role opt-ins so they cannot evade validation.
                    if (descriptor['role'] == 'mainContent' ||
                        descriptor.containsKey('sessionFeedback'))
                      descriptor,
                ],
              ),
            },
          ),
        );
      }
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final optedIn = [
        for (final installation in catalog.installations)
          for (final descriptor in installation.frontend!.presentations)
            if (descriptor is PreparedMainContentPresentation &&
                descriptor.sessionFeedback)
              (installation, descriptor),
      ];
      expect(optedIn, hasLength(1));
      expect(optedIn.single.$1.metadata.id, PluginId('dev.adele.diff-viewer'));
      expect(optedIn.single.$2.sessionExecution, isFalse);
      expect(
        optedIn.single.$2.strategyAffinity,
        PreparedStrategyAffinity.independent,
      );
      expect(optedIn.single.$2.backendServices, isEmpty);
      expect(optedIn.single.$2.optionalBackendServices, ['diff.reviewDraft']);
    },
  );

  for (final granted in [false, true]) {
    test(
      'Main Content rich-document editor is an independent opt-in $granted',
      () async {
        final descriptor = mainContent(richDocumentEditor: granted);
        expect(descriptor.richDocumentEditor, granted);
        await install(
          'rich-editor',
          _manifest(
            components: {
              'frontend': _frontend(presentations: [descriptor.toJson()]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, isNull);
        final parsed =
            installation.frontend!.presentations.single
                as PreparedMainContentPresentation;
        expect(parsed.richDocumentEditor, granted);
        expect(parsed.toJson()['richDocumentEditor'], granted);
        expect(parsed.actions, isEmpty);
        expect(parsed.operations, isEmpty);
        expect(parsed.backendServices, isEmpty);
        expect(parsed.optionalBackendServices, isEmpty);
        expect(parsed.capabilities, isEmpty);
        expect(parsed.environmentReadCapabilities, isEmpty);
        expect(parsed.environmentBufferedProcessCapabilities, isEmpty);
        expect(parsed.environmentTextFiles, isFalse);
        expect(parsed.sessionExecution, isFalse);
        expect(parsed.nativeCodeEditor, isFalse);
        expect(parsed.retainedData, isFalse);
        expect(parsed.canRequestSourceDisplay, isFalse);
      },
    );

    test(
      'Main Content source-display request is an independent opt-in $granted',
      () async {
        final descriptor = mainContent(canRequestSourceDisplay: granted);
        expect(descriptor.canRequestSourceDisplay, granted);
        await install(
          'source-consumer',
          _manifest(
            components: {
              'frontend': _frontend(presentations: [descriptor.toJson()]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, isNull);
        final parsed =
            installation.frontend!.presentations.single
                as PreparedMainContentPresentation;
        expect(parsed.canRequestSourceDisplay, granted);
        expect(parsed.toJson()['canRequestSourceDisplay'], granted);
        expect(parsed.displaySourceFileOperation, isNull);
        expect(parsed.operations, isEmpty);
        expect(parsed.backendServices, isEmpty);
        expect(parsed.capabilities, isEmpty);
        expect(parsed.environmentReadCapabilities, isEmpty);
        expect(parsed.environmentBufferedProcessCapabilities, isEmpty);
        expect(parsed.environmentTextFiles, isFalse);
        expect(parsed.sessionExecution, isFalse);
        expect(parsed.nativeCodeEditor, isFalse);
        expect(parsed.retainedData, isFalse);
      },
    );
  }

  test('Main Content constructor snapshots distinct Capability keys', () {
    final empty = mainContent();
    expect(empty.capabilities, isEmpty);
    expect(() => empty.capabilities.clear(), throwsUnsupportedError);
    final keys = [
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 2),
      CapabilityKey(id: CapabilityId('org.example.write'), majorVersion: 1),
    ];
    final descriptor = mainContent(capabilities: keys);
    expect(descriptor.capabilities, keys);
    keys.clear();
    expect(descriptor.capabilities, hasLength(3));
    expect(() => descriptor.capabilities.clear(), throwsUnsupportedError);
    expect(
      () => descriptor.capabilities[0] = descriptor.capabilities[1],
      throwsUnsupportedError,
    );
    expect(descriptor.sessionExecution, isFalse);
    expect(descriptor.environmentReadCapabilities, isEmpty);
    expect(descriptor.environmentBufferedProcessCapabilities, isEmpty);
    expect(descriptor.backendServices, isEmpty);
    expect(descriptor.strategyAffinity, PreparedStrategyAffinity.independent);
    expect(
      () => mainContent(
        capabilities: [
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
        ],
      ),
      throwsFormatException,
    );
  });

  test('Main Content snapshots separate Environment read Capability keys', () {
    final empty = mainContent();
    expect(empty.environmentReadCapabilities, isEmpty);
    expect(
      () => empty.environmentReadCapabilities.clear(),
      throwsUnsupportedError,
    );
    final keys = [
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 2),
      CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
      CapabilityKey(id: CapabilityId('org.example.inspect'), majorVersion: 1),
    ];
    final descriptor = mainContent(environmentReadCapabilities: keys);
    expect(descriptor.environmentReadCapabilities, keys);
    expect(descriptor.environmentBufferedProcessCapabilities, isEmpty);
    final both = mainContent(
      capabilities: keys,
      environmentReadCapabilities: keys,
    );
    expect(both.capabilities, both.environmentReadCapabilities);
    expect(both.capabilities, isNot(same(both.environmentReadCapabilities)));
    keys.clear();
    expect(descriptor.environmentReadCapabilities, hasLength(3));
    expect(
      () => descriptor.environmentReadCapabilities.clear(),
      throwsUnsupportedError,
    );
    expect(
      () => descriptor.environmentReadCapabilities[0] =
          descriptor.environmentReadCapabilities[1],
      throwsUnsupportedError,
    );
    expect(descriptor.capabilities, isEmpty);
    expect(descriptor.sessionExecution, isFalse);
    expect(descriptor.backendServices, isEmpty);
    expect(descriptor.strategyAffinity, PreparedStrategyAffinity.independent);
    expect(descriptor.environmentTextFiles, isFalse);
    expect(
      () => mainContent(
        environmentReadCapabilities: [
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
        ],
      ),
      throwsFormatException,
    );
  });

  test('Main Content snapshots separate buffered-process Capability keys', () {
    final empty = mainContent();
    expect(empty.environmentBufferedProcessCapabilities, isEmpty);
    expect(
      () => empty.environmentBufferedProcessCapabilities.clear(),
      throwsUnsupportedError,
    );
    final keys = [
      CapabilityKey(id: CapabilityId('org.example.process'), majorVersion: 2),
      CapabilityKey(id: CapabilityId('org.example.process'), majorVersion: 1),
    ];
    final descriptor = mainContent(
      environmentBufferedProcessCapabilities: keys,
    );
    final all = mainContent(
      capabilities: keys,
      environmentReadCapabilities: keys,
      environmentBufferedProcessCapabilities: keys,
    );
    expect(descriptor.environmentBufferedProcessCapabilities, keys);
    expect(all.environmentBufferedProcessCapabilities, all.capabilities);
    expect(
      all.environmentBufferedProcessCapabilities,
      all.environmentReadCapabilities,
    );
    expect(
      all.environmentBufferedProcessCapabilities,
      isNot(same(all.capabilities)),
    );
    expect(
      all.environmentBufferedProcessCapabilities,
      isNot(same(all.environmentReadCapabilities)),
    );
    keys.clear();
    expect(descriptor.environmentBufferedProcessCapabilities, hasLength(2));
    expect(
      () => descriptor.environmentBufferedProcessCapabilities.clear(),
      throwsUnsupportedError,
    );
    expect(
      () => descriptor.environmentBufferedProcessCapabilities[0] =
          descriptor.environmentBufferedProcessCapabilities[1],
      throwsUnsupportedError,
    );
    expect(descriptor.capabilities, isEmpty);
    expect(descriptor.environmentReadCapabilities, isEmpty);
    expect(descriptor.backendServices, isEmpty);
    expect(descriptor.sessionExecution, isFalse);
    expect(descriptor.environmentTextFiles, isFalse);
    expect(descriptor.strategyAffinity, PreparedStrategyAffinity.independent);
    expect(
      () => mainContent(
        environmentBufferedProcessCapabilities: [
          all.environmentBufferedProcessCapabilities.first,
          all.environmentBufferedProcessCapabilities.first,
        ],
      ),
      throwsFormatException,
    );
  });

  for (final populated in [false, true]) {
    test(
      'Main Content serializes and roundtrips populated=$populated',
      () async {
        final contextFree = CapabilityKey(
          id: CapabilityId('org.example.context-free'),
          majorVersion: 1,
        );
        final contextual = [
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 2),
          CapabilityKey(id: CapabilityId('org.example.read'), majorVersion: 1),
        ];
        final descriptor = populated
            ? PreparedMainContentPresentation(
                extensionId: ExtensionId('org.example.main-content'),
                order: -10,
                library: 'package:example_frontend/main_content.dart',
                initialize: 'initializePanes',
                entrypoint: 'buildPane',
                sessionExecution: true,
                sessionFeedback: true,
                backendServices: ['org.example.session'],
                optionalBackendServices: ['org.example.optional'],
                capabilities: [contextFree, contextual.first],
                environmentReadCapabilities: contextual,
                environmentBufferedProcessCapabilities: [contextual.first],
                strategyAffinity: PreparedStrategyAffinity.owningBackend,
                actions: [
                  PreparedMainContentAction(
                    id: 'open',
                    label: 'Open Source...',
                    entrypoint: 'openSourceInput',
                  ),
                ],
                operations: mainContentOperations,
                closeOperation: 'close',
                exitOperation: 'exit',
                displaySourceFileOperation: 'display',
                retainedData: true,
                nativeCodeEditor: true,
                richDocumentEditor: true,
                environmentTextFiles: true,
                canRequestSourceDisplay: true,
                canInspectSessionContent: true,
              )
            : mainContent();
        final json = descriptor.toJson();
        expect(json, {
          ..._mainContent,
          'order': populated ? -10 : 200,
          'sessionExecution': populated,
          'sessionFeedback': populated,
          'backendServices': populated ? ['org.example.session'] : <String>[],
          'optionalBackendServices': populated
              ? ['org.example.optional']
              : <String>[],
          'capabilities': populated
              ? [
                  {'id': contextFree.id.value, 'majorVersion': 1},
                  {'id': 'org.example.read', 'majorVersion': 2},
                ]
              : <Object?>[],
          'environmentReadCapabilities': populated
              ? [
                  {'id': 'org.example.read', 'majorVersion': 2},
                  {'id': 'org.example.read', 'majorVersion': 1},
                ]
              : <Object?>[],
          'environmentBufferedProcessCapabilities': populated
              ? [
                  {'id': 'org.example.read', 'majorVersion': 2},
                ]
              : <Object?>[],
          'strategyAffinity': populated ? 'owningBackend' : 'independent',
          'actions': populated ? [mainContentAction] : <Object?>[],
          'operations': populated ? mainContentOperations : <String, String>{},
          if (populated) 'closeOperation': 'close',
          if (populated) 'exitOperation': 'exit',
          if (populated) 'displaySourceFileOperation': 'display',
          'retainedData': populated,
          'nativeCodeEditor': populated,
          'richDocumentEditor': populated,
          'environmentTextFiles': populated,
          'canRequestSourceDisplay': populated,
          'canInspectSessionContent': populated,
        });
        expect(jsonEncode(descriptor.toJson()), jsonEncode(json));
        await install(
          'roundtrip',
          _manifest(
            components: {
              'frontend': _frontend(presentations: [json]),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final parsed =
            catalog.installations.single.frontend!.presentations.single
                as PreparedMainContentPresentation;
        expect(parsed.toJson(), json);
        expect(parsed.capabilities, descriptor.capabilities);
        expect(
          parsed.environmentReadCapabilities,
          descriptor.environmentReadCapabilities,
        );
        expect(
          parsed.environmentBufferedProcessCapabilities,
          descriptor.environmentBufferedProcessCapabilities,
        );
        if (populated) {
          (json['capabilities']! as List).clear();
          (json['environmentReadCapabilities']! as List).clear();
          (json['environmentBufferedProcessCapabilities']! as List).clear();
          (json['backendServices']! as List).clear();
          (json['optionalBackendServices']! as List).clear();
          (json['actions']! as List).clear();
          (json['operations']! as Map).clear();
          expect(descriptor.capabilities, hasLength(2));
          expect(descriptor.environmentReadCapabilities, hasLength(2));
          expect(
            descriptor.environmentBufferedProcessCapabilities,
            hasLength(1),
          );
          expect(descriptor.backendServices, hasLength(1));
          expect(descriptor.optionalBackendServices, hasLength(1));
          expect(descriptor.actions, hasLength(1));
          expect(descriptor.operations, mainContentOperations);
        }
      },
    );
  }

  test(
    'Main Content snapshots actions and operations without implicit grants',
    () {
      final actions = [
        PreparedMainContentAction(
          id: 'open',
          label: 'L' * 128,
          entrypoint: 'openInput',
        ),
        PreparedMainContentAction(
          id: 'another',
          label: 'Another',
          entrypoint: r'_input$2',
        ),
      ];
      final operations = {'open': 'openSource'};
      final descriptor = mainContent(actions: actions, operations: operations);
      actions.clear();
      operations.clear();
      expect(descriptor.actions.map((action) => action.id), [
        'open',
        'another',
      ]);
      expect(descriptor.actions.last.entrypoint, r'_input$2');
      expect(descriptor.operations, {'open': 'openSource'});
      expect(descriptor.retainedData, isFalse);
      expect(descriptor.nativeCodeEditor, isFalse);
      expect(descriptor.richDocumentEditor, isFalse);
      expect(descriptor.environmentTextFiles, isFalse);
      expect(mainContent(retainedData: true).operations, isEmpty);
      expect(
        mainContent(
          operations: {'read': 'readSource'},
          environmentTextFiles: true,
        ).retainedData,
        isFalse,
      );
    },
  );

  test('Main Content constructors enforce action and operation invariants', () {
    for (final create in <Object Function()>[
      () =>
          PreparedMainContentAction(id: ' ', label: 'Open', entrypoint: 'open'),
      () =>
          PreparedMainContentAction(id: 'open', label: ' ', entrypoint: 'open'),
      () => PreparedMainContentAction(
        id: 'open',
        label: 'L' * 129,
        entrypoint: 'open',
      ),
      () => PreparedMainContentAction(
        id: 'open',
        label: 'Open',
        entrypoint: 'open()',
      ),
      () => mainContent(
        actions: [
          PreparedMainContentAction(
            id: 'open',
            label: 'Open',
            entrypoint: 'open',
          ),
          PreparedMainContentAction(
            id: 'open',
            label: 'Other',
            entrypoint: 'other',
          ),
        ],
      ),
      () => mainContent(operations: {' ': 'openSource'}),
      () => mainContent(operations: {'open': 'Source.open'}),
      () => mainContent(closeOperation: 'close'),
      () => mainContent(exitOperation: 'exit'),
      () => mainContent(displaySourceFileOperation: 'display'),
      () => mainContent(
        operations: {'close': 'closeSource'},
        closeOperation: 'closeSource',
      ),
      () => mainContent(nativeCodeEditor: true),
      () => mainContent(environmentTextFiles: true),
    ]) {
      expect(create, throwsFormatException);
    }
  });

  const visibility = {
    'paneId': 'review',
    'title': 'Review',
    'defaultVisible': false,
  };
  final paneGrants = {
    'optionalBackendServices': ['org.example.review'],
    'sessionFeedback': true,
    'environmentBufferedProcessCapabilities': [
      {'id': 'org.example.change-source', 'majorVersion': 1},
    ],
    'canRequestSourceDisplay': true,
  };
  final singleton = {
    ..._mainContent,
    ...paneGrants,
    'rememberedVisibility': visibility,
  }..remove('initialize');
  const visibilityCommand = {
    'kind': 'mainContentVisibilityCommand',
    'commandId': 'org.example.toggle',
    'extensionId': 'org.example.toggle-review',
    'mainContentExtensionId': 'org.example.main-content',
    'label': 'Toggle Review',
  };
  test(
    'round-trips remembered singleton and its host-only visibility Command',
    () async {
      await install(
        'singleton',
        _manifest(
          components: {
            'frontend': {
              ..._frontend(presentations: [singleton]),
              'extensions': [visibilityCommand],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final frontend = catalog.installations.single.frontend!;
      final pane =
          frontend.presentations.single as PreparedMainContentPresentation;
      expect(pane.initialize, isNull);
      expect(pane.toJson().containsKey('initialize'), isFalse);
      final serialized = pane.toJson();
      expect(serialized['rememberedVisibility'], visibility);
      for (final field in paneGrants.keys) {
        expect(serialized[field], paneGrants[field]);
      }
      expect(frontend.extensions.single.toJson(), visibilityCommand);
    },
  );
  for (final invalid in <Map<String, Object?>>[
    for (final field in visibilityCommand.keys)
      {...visibilityCommand}..remove(field),
    {...visibilityCommand, 'label': '  '},
    {...visibilityCommand, 'label': 'x' * 161},
    {...visibilityCommand, 'mainContentExtensionId': 'not namespaced'},
    {...visibilityCommand, 'library': _mainContent['library']},
    {...visibilityCommand, 'actionId': 'open'},
  ]) {
    test(
      'rejects malformed visibility Command ${jsonEncode(invalid)}',
      () async {
        await install(
          'invalid',
          _manifest(
            components: {
              'frontend': {
                ..._frontend(presentations: [singleton]),
                'extensions': [invalid],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      },
    );
  }
  final invalidMainContent = <String, Object?>{
    'both forms': {..._mainContent, 'rememberedVisibility': visibility},
    'long preference namespace': {
      ...singleton,
      'extensionId': 'test.${'a' * 251}',
    },
    for (final data in <Object?>[
      null,
      {},
      true,
      {...visibility}..remove('defaultVisible'),
      {...visibility, 'defaultVisible': 1},
      {...visibility, 'paneId': '_invalid'},
      {...visibility, 'title': 'a\nb'},
      {...visibility, 'title': '\u202e'},
      {...visibility, 'extra': true},
    ])
      'invalid singleton ${jsonEncode(data)}': {
        ...singleton,
        'rememberedVisibility': data,
      },
    for (final entry in {
      'actions': [_mainContentAction],
      'operations': {'open': 'open'},
      'closeOperation': 'close',
      'exitOperation': 'exit',
      'retainedData': true,
      'nativeCodeEditor': true,
      'environmentTextFiles': true,
    }.entries)
      'singleton with ${entry.key}': {...singleton, entry.key: entry.value},
    for (final field in _mainContent.keys)
      'missing $field': {..._mainContent}..remove(field),
    for (final field in ['extensionId', 'library', 'initialize', 'entrypoint'])
      for (final value in <Object?>[null, 1, false, [], {}, '', '  '])
        'invalid $field ${jsonEncode(value)}': {..._mainContent, field: value},
    for (final value in <Object?>[null, false, '200', 200.0, [], {}])
      'invalid order ${jsonEncode(value)}': {..._mainContent, 'order': value},
    for (final field in [
      'hostAdapter',
      'strategyId',
      'panes',
      'displayName',
      'consumesCapabilities',
      'consumesRecordTypes',
      'consumesCredentialSlots',
      'managesCredentialSlots',
      'appliesRecordTypes',
      'unknown',
    ])
      'unsupported $field': {..._mainContent, field: 'unsupported'},
    'invalid extension ID': {..._mainContent, 'extensionId': 'not namespaced'},
    for (final library in [
      'main_content.dart',
      'file:///pane.dart',
      'package:example/../pane.dart',
      'package:example//pane.dart',
      'package:example/pane.dart?query',
    ])
      'invalid library $library': {..._mainContent, 'library': library},
    for (final field in ['initialize', 'entrypoint'])
      for (final name in [
        'Pane.build',
        'build()',
        '1build',
        'build pane',
        'build\n',
      ])
        'invalid $field ${jsonEncode(name)}': {..._mainContent, field: name},
    for (final field in [
      'retainedData',
      'nativeCodeEditor',
      'richDocumentEditor',
      'environmentTextFiles',
      'canRequestSourceDisplay',
      'canInspectSessionContent',
      'sessionFeedback',
    ])
      for (final value in <Object?>[null, 'true', 1, [], {}])
        'invalid $field ${jsonEncode(value)}': {..._mainContent, field: value},
    'native editor without retention': {
      ..._mainContent,
      'nativeCodeEditor': true,
    },
    'environment access without operations': {
      ..._mainContent,
      'environmentTextFiles': true,
    },
    for (final field in capabilityFields)
      for (final value in <Object?>[null, false, '', 1, {}])
        'invalid $field ${jsonEncode(value)}': {..._mainContent, field: value},
    for (final field in capabilityFields)
      for (final value in <Object?>[
        null,
        false,
        '',
        1,
        [],
        {},
        for (final field in mainContentCapability.keys)
          {...mainContentCapability}..remove(field),
        for (final id in <Object?>[
          null,
          1,
          false,
          [],
          {},
          '',
          '  ',
          'read',
          'Org.example.read',
          'org.example.read ',
          'org.example..read',
          'org.example.r\u00e9ad',
        ])
          {...mainContentCapability, 'id': id},
        for (final version in <Object?>[null, false, '1', 1.0, [], {}, 0, -1])
          {...mainContentCapability, 'majorVersion': version},
        for (final field in ['unknown', 'providerId', 'serviceId'])
          {...mainContentCapability, field: 'org.example.provider'},
      ])
        'invalid $field entry ${jsonEncode(value)}': {
          ..._mainContent,
          field: [value],
        },
    for (final field in capabilityFields)
      'duplicate $field keys': {
        ..._mainContent,
        field: [
          mainContentCapability,
          {...mainContentCapability},
        ],
      },
    for (final value in <Object?>[null, false, '', 1, {}])
      'invalid actions ${jsonEncode(value)}': {
        ..._mainContent,
        'actions': value,
      },
    for (final value in <Object?>[
      null,
      false,
      '',
      1,
      [],
      {},
      for (final field in mainContentAction.keys)
        {...mainContentAction}..remove(field),
      for (final field in mainContentAction.keys)
        for (final value in <Object?>[null, 1, false, [], {}, '', '  '])
          {...mainContentAction, field: value},
      {...mainContentAction, 'label': 'L' * 129},
      {...mainContentAction, 'entrypoint': 'Source.open'},
      {...mainContentAction, 'unknown': true},
      {...mainContentAction, 'richDocumentEditor': true},
      {
        ...mainContentAction,
        'environmentReadCapabilities': [mainContentCapability],
      },
      {
        ...mainContentAction,
        'environmentBufferedProcessCapabilities': [mainContentCapability],
      },
    ])
      'invalid action ${jsonEncode(value)}': {
        ..._mainContent,
        'actions': [value],
      },
    'duplicate action IDs': {
      ..._mainContent,
      'actions': [mainContentAction, mainContentAction],
    },
    for (final value in <Object?>[
      null,
      false,
      '',
      1,
      [],
      {'': 'displaySource'},
      {'  ': 'displaySource'},
      for (final entrypoint in <Object?>[
        null,
        1,
        false,
        [],
        {},
        '',
        '  ',
        'Source.display',
        'display()',
        '1display',
        'display\n',
      ])
        {'display': entrypoint},
    ])
      'invalid operations ${jsonEncode(value)}': {
        ..._mainContent,
        'operations': value,
      },
    for (final field in [
      'closeOperation',
      'exitOperation',
      'displaySourceFileOperation',
    ])
      for (final value in <Object?>[
        null,
        1,
        false,
        [],
        {},
        '',
        '  ',
        'unknown',
        'displaySource',
      ])
        'invalid $field ${jsonEncode(value)}': {
          ..._mainContent,
          'operations': mainContentOperations,
          field: value,
        },
  };
  for (final entry in invalidMainContent.entries) {
    test('Main Content ${entry.key} invalidates only frontend', () async {
      await install(
        'invalid-panes',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(presentations: [_session, entry.value]),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.installations.single.backendArtifactUri, isNotNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }

  final invalidConsoleActionIds = [
    '',
    '  ',
    'new console',
    ' new-console',
    'new-console ',
    'new-console\n',
    'new\u0000console',
    'n\u00e9w-console',
    '_new-console',
    '.new-console',
    '-new-console',
    'a' * 129,
  ];

  test('Console is frontend-only with ordered immutable actions', () async {
    await install(
      'console',
      _manifest(
        components: {
          'frontend': _frontend(
            presentations: [
              {
                ..._console,
                'actions': [
                  _consoleAction,
                  {
                    'id': 'another-action',
                    'label': 'L' * 128,
                    'entrypoint': r'_anotherAction$2',
                  },
                ],
              },
              {
                ..._console,
                'extensionId': 'org.example.another-console',
                'library': 'package:example_frontend/src/console.g.dart',
                'actions': <Object?>[],
              },
            ],
          ),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.backendArtifactUri, isNull);
    final descriptors = installation.frontend!.presentations
        .cast<PreparedConsolePresentation>();
    final console = descriptors.first;
    expect(console.extensionId, ExtensionId('org.example.console'));
    expect(console.library, 'package:example_frontend/console.dart');
    expect(console.entrypoint, 'buildConsole');
    expect(console.keepAlive, isFalse);
    expect(console.actions.map((action) => action.id), [
      'new-console',
      'another-action',
    ]);
    expect(console.actions.first.label, 'New Console');
    expect(console.actions.first.entrypoint, 'newConsole');
    expect(console.actions.last.label, 'L' * 128);
    expect(console.actions.last.entrypoint, r'_anotherAction$2');
    expect(() => console.actions.clear(), throwsUnsupportedError);
    expect(descriptors.last.actions, isEmpty);
    expect(() => descriptors.last.actions.clear(), throwsUnsupportedError);
  });

  test('Console constructors snapshot actions and validate their ABI', () {
    PreparedConsolePresentation descriptor({
      required List<PreparedConsoleAction> actions,
      String library = 'package:example/console.dart',
      String entrypoint = 'buildConsole',
      bool keepAlive = false,
      bool readOnly = false,
    }) => PreparedConsolePresentation(
      extensionId: ExtensionId('org.example.console'),
      library: library,
      entrypoint: entrypoint,
      actions: actions,
      keepAlive: keepAlive,
      readOnly: readOnly,
    );
    final action = PreparedConsoleAction(
      id: 'new-console',
      label: 'New Console',
      entrypoint: 'newConsole',
    );
    final actions = [action];
    final console = descriptor(actions: actions);
    expect(console.keepAlive, isFalse);
    expect(
      () => descriptor(actions: [], keepAlive: true),
      throwsFormatException,
    );
    expect(
      descriptor(actions: [], readOnly: true, keepAlive: true).keepAlive,
      isTrue,
    );
    actions.clear();
    expect(console.actions, [action]);
    expect(() => console.actions.add(action), throwsUnsupportedError);
    expect(() => descriptor(actions: [action, action]), throwsFormatException);
    expect(
      () => descriptor(actions: [], library: 'package:example/../console.dart'),
      throwsFormatException,
    );
    expect(
      () => descriptor(actions: [], entrypoint: 'Console.build'),
      throwsFormatException,
    );
    for (final (id, label, entrypoint) in [
      ('', 'New Console', 'newConsole'),
      ('  ', 'New Console', 'newConsole'),
      ('new', '', 'newConsole'),
      ('new', '  ', 'newConsole'),
      ('new', 'L' * 129, 'newConsole'),
      ('new', 'New Console', 'Console.new'),
    ]) {
      expect(
        () =>
            PreparedConsoleAction(id: id, label: label, entrypoint: entrypoint),
        throwsFormatException,
      );
    }
  });

  test(
    'read-only console descriptors declare immutable backend services',
    () async {
      await install(
        'read-only',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {
                  ..._console,
                  'readOnly': true,
                  'actions': <Object?>[],
                  'backendServices': ['example.read'],
                },
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final descriptor =
          catalog.installations.single.frontend!.presentations.single
              as PreparedConsolePresentation;
      expect(descriptor.readOnly, isTrue);
      expect(descriptor.keepAlive, isFalse);
      expect(descriptor.actions, isEmpty);
      expect(descriptor.backendServices, ['example.read']);
      expect(() => descriptor.backendServices.clear(), throwsUnsupportedError);
    },
  );

  test('read-only console may opt into keepAlive explicitly', () async {
    await install(
      'resident-console',
      _manifest(
        components: {
          'frontend': _frontend(
            presentations: [
              {
                ..._console,
                'readOnly': true,
                'keepAlive': true,
                'actions': <Object?>[],
              },
            ],
          ),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final descriptor =
        catalog.installations.single.frontend!.presentations.single
            as PreparedConsolePresentation;
    expect(descriptor.keepAlive, isTrue);
    expect(descriptor.readOnly, isTrue);
    expect(descriptor.backendServices, isEmpty);
  });

  for (final fields in <Map<String, Object?>>[
    {'readOnly': true},
    {'readOnly': null},
    {'readOnly': 'true'},
    {'keepAlive': true},
    {'keepAlive': true, 'actions': []},
    for (final value in <Object?>[null, 1, 'true', [], {}])
      {'readOnly': true, 'actions': [], 'keepAlive': value},
    {
      'backendServices': ['example.read'],
    },
    {'readOnly': true, 'actions': [], 'backendServices': null},
    {
      'readOnly': true,
      'actions': [],
      'backendServices': [''],
    },
    {
      'readOnly': true,
      'actions': [],
      'backendServices': ['example.read', 'example.read'],
    },
  ]) {
    test('rejects incompatible read-only console metadata $fields', () async {
      await install(
        'invalid-read-only',
        _manifest(
          components: {
            'frontend': _frontend(
              presentations: [
                {..._console, ...fields},
              ],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }

  final invalidConsoles = <String, Object?>{
    for (final id in invalidConsoleActionIds)
      'invalid action ID ${jsonEncode(id)}': {
        ..._console,
        'actions': [
          {..._consoleAction, 'id': id},
        ],
      },
    for (final field in ['extensionId', 'library', 'entrypoint', 'actions'])
      'missing $field': {..._console}..remove(field),
    for (final field in ['extensionId', 'library', 'entrypoint', 'actions'])
      for (final value in <Object?>[null, 1, false, {}, '', '  '])
        'invalid $field ${jsonEncode(value)}': {..._console, field: value},
    'invalid extension ID': {..._console, 'extensionId': 'not namespaced'},
    for (final field in [
      'displayName',
      'strategyId',
      'strategyAffinity',
      'backendServices',
      'hostAdapter',
      'unknown',
    ])
      'unsupported $field': {..._console, field: 'unsupported'},
    for (final library in [
      'console.dart',
      'file:///console.dart',
      'package://example/console.dart',
      'package:BadPackage/console.dart',
      'package:bad-package/console.dart',
      'package:example/console',
      'package:example/console.txt',
      'package:example/./console.dart',
      'package:example/../console.dart',
      'package:example//console.dart',
      'package:example/%63onsole.dart',
      'package:example/console.dart?query',
      'package:example/console.dart#fragment',
      r'package:example/src\console.dart',
      'package:example/console.dart\n',
    ])
      'invalid library ${jsonEncode(library)}': {
        ..._console,
        'library': library,
      },
    for (final entrypoint in [
      'Console.build',
      'buildConsole()',
      'build-console',
      '1buildConsole',
      'build Console',
      ' buildConsole',
      'buildConsole\n',
    ]) ...{
      'invalid entrypoint ${jsonEncode(entrypoint)}': {
        ..._console,
        'entrypoint': entrypoint,
      },
      'invalid action entrypoint ${jsonEncode(entrypoint)}': {
        ..._console,
        'actions': [
          {..._consoleAction, 'entrypoint': entrypoint},
        ],
      },
    },
    'duplicate action IDs': {
      ..._console,
      'actions': [
        _consoleAction,
        {..._consoleAction, 'label': 'Other', 'entrypoint': 'other'},
      ],
    },
    for (final entry in <String, Object?>{
      for (final field in ['id', 'label', 'entrypoint'])
        'missing $field': {..._consoleAction}..remove(field),
      for (final field in ['id', 'label', 'entrypoint'])
        for (final value in <Object?>[null, 1, false, [], {}, '', ' \t\n'])
          'invalid $field ${jsonEncode(value)}': {
            ..._consoleAction,
            field: value,
          },
      'long label': {..._consoleAction, 'label': 'L' * 129},
      'own library': {
        ..._consoleAction,
        'library': 'package:other/action.dart',
      },
      'unknown field': {..._consoleAction, 'unknown': true},
      'null': null,
      'array': [],
      'string': 'newConsole',
    }.entries)
      'action ${entry.key}': {
        ..._console,
        'actions': [entry.value],
      },
  };
  for (final entry in invalidConsoles.entries) {
    test('Console ${entry.key} invalidates only the frontend', () async {
      await install(
        'console',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(presentations: [_session, entry.value]),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.installations.single.backendArtifactUri, isNotNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
      expect(catalog.issues.single.message, isNotEmpty);
    });
  }

  for (final sameInstallation in [false, true]) {
    test(
      'Console duplicate registration is registry-owned, same installation=$sameInstallation',
      () async {
        await install(
          'first',
          _manifest(
            components: {
              'frontend': _frontend(
                presentations: [_console, if (sameInstallation) _console],
              ),
            },
          ),
        );
        if (!sameInstallation) {
          await install(
            'second',
            _manifest(
              id: 'org.example.second',
              components: {
                'frontend': _frontend(presentations: [_console]),
              },
            ),
          );
        }
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final descriptors = catalog.installations
            .expand((installation) => installation.frontend!.presentations)
            .cast<PreparedConsolePresentation>()
            .toList();
        expect(descriptors, hasLength(2));
        final registry = ExtensionRegistry();
        final point = ExtensionPoint<PreparedConsolePresentation>(
          'org.example.console-presentations',
        );
        final registration = registry.register(
          point: point,
          id: descriptors.first.extensionId,
          value: descriptors.first,
        );
        addTearDown(registration.close);
        expect(
          () => registry.register(
            point: point,
            id: descriptors.last.extensionId,
            value: descriptors.last,
          ),
          throwsA(isA<ExtensionRegistrationException>()),
        );
        expect(registry.discover(point).single.value, same(descriptors.first));
      },
    );
  }

  const browser = <String, Object?>{
    'role': 'taskBrowser',
    'extensionId': 'test.task-browser',
    'displayName': 'Task Browser',
    'library': 'package:example/browser.dart',
    'entrypoint': 'createTaskBrowser',
  };

  for (final descriptor in [
    _console,
    browser,
    _sessionAccessory,
    _toolActivity,
    _modelNativeActivity,
    _sessionContentInspection,
  ]) {
    for (final field in [
      'capabilities',
      'environmentReadCapabilities',
      'environmentBufferedProcessCapabilities',
      'consumesCapabilities',
      'consumesRecordTypes',
      'consumesCredentialSlots',
      'managesCredentialSlots',
      'appliesRecordTypes',
      'canRequestSourceDisplay',
      'canInspectSessionContent',
      'richDocumentEditor',
    ]) {
      test('${descriptor['role']} rejects $field grants', () async {
        await install(
          'invalid-role-grant',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(
                presentations: [
                  {
                    ...descriptor,
                    field:
                        field == 'canRequestSourceDisplay' ||
                            field == 'canInspectSessionContent' ||
                            field == 'richDocumentEditor'
                        ? true
                        : <Object?>[],
                  },
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      });
    }
  }

  for (final descriptor in [
    _projectSelector,
    _command,
    _sessionCommand,
    _consoleActionCommand,
    _mainContentActionCommand,
  ]) {
    for (final field in [
      'environmentReadCapabilities',
      'environmentBufferedProcessCapabilities',
      'consumesCapabilities',
      'consumesRecordTypes',
      'consumesCredentialSlots',
      'managesCredentialSlots',
      'appliesRecordTypes',
      'canRequestSourceDisplay',
      'canInspectSessionContent',
      'richDocumentEditor',
    ]) {
      test('${descriptor['kind']} rejects $field declarations', () async {
        await install(
          'invalid-extension-grant',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': {
                ..._frontend(),
                'extensions': [
                  {
                    ...descriptor,
                    field:
                        field == 'canRequestSourceDisplay' ||
                            field == 'canInspectSessionContent' ||
                            field == 'richDocumentEditor'
                        ? true
                        : <Object?>[],
                  },
                ],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
      });
    }
  }

  test('Task Browser is frontend-only and has no backend metadata', () async {
    await install(
      'browser',
      _manifest(
        components: {
          'frontend': _frontend(presentations: [browser]),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.backendArtifactUri, isNull);
    final descriptor =
        installation.frontend!.presentations.single
            as PreparedTaskBrowserPresentation;
    expect(descriptor.extensionId, ExtensionId('test.task-browser'));
    expect(descriptor.displayName, 'Task Browser');
    expect(descriptor.library, 'package:example/browser.dart');
    expect(descriptor.entrypoint, 'createTaskBrowser');
  });

  for (final field in [
    'backendServices',
    'strategyAffinity',
    'strategyId',
    'hostAdapter',
  ]) {
    test(
      'Task Browser rejects $field without retiring healthy backend',
      () async {
        await install(
          'browser',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(
                presentations: [
                  {...browser, field: 'invalid'},
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.installations.single.backendArtifactUri, isNotNull);
      },
    );
  }

  for (final field in ['extensionId', 'displayName', 'library', 'entrypoint']) {
    for (final invalid in [null, '', 7]) {
      test('Task Browser rejects $field=$invalid', () async {
        await install(
          'browser',
          _manifest(
            components: {
              'frontend': _frontend(
                presentations: [
                  {...browser, field: invalid},
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(
          catalog.issues.single.component,
          PreparedPluginComponent.frontend,
        );
        expect(catalog.installations.single.frontend, isNull);
      });
    }
  }

  for (final presentations in [
    <Object?>[],
    [_toolActivity, _session, _modelNativeActivity],
  ]) {
    test(
      'round-trips frontend-only selectors with ${presentations.length} presentations',
      () async {
        final PreparedFrontendExtension selector =
            PreparedProjectSelectorExtension(
              extensionId: ExtensionId(_projectSelector['extensionId']!),
              projectProviderId: ProviderId(
                _projectSelector['projectProviderId']!,
              ),
              displayName: _projectSelector['displayName']!,
              library: _projectSelector['library']!,
              entrypoint: _projectSelector['entrypoint']!,
            );
        final secondSelector = PreparedProjectSelectorExtension(
          extensionId: ExtensionId('org.example.another-selector'),
          projectProviderId: ProviderId('org.example.another-provider'),
          displayName: ' Another Project... ',
          library: 'package:example_frontend/src/another_selector.g.dart',
          entrypoint: '_selectAnotherProject2',
        );
        expect(selector.toJson(), _projectSelector);
        final serialized = [selector.toJson(), secondSelector.toJson()];
        final directory = await install(
          'frontend',
          _manifest(
            components: {
              'frontend': {
                ..._frontend(presentations: presentations),
                'extensions': [selector, secondSelector],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, isNull);
        final frontend = installation.frontend!;
        expect(frontend.artifactUri, directory.uri.resolve('frontend.evc'));
        expect(frontend.presentations, hasLength(presentations.length));
        expect(frontend.extensions, hasLength(2));
        final decoded =
            frontend.extensions.first as PreparedProjectSelectorExtension;
        expect(
          decoded.extensionId,
          ExtensionId(_projectSelector['extensionId']!),
        );
        expect(decoded.displayName, _projectSelector['displayName']);
        expect(
          decoded.projectProviderId,
          ProviderId(_projectSelector['projectProviderId']!),
        );
        expect(decoded.library, _projectSelector['library']);
        expect(decoded.entrypoint, _projectSelector['entrypoint']);
        expect(
          frontend.extensions.map((extension) => extension.toJson()),
          serialized,
        );
        expect(() => frontend.extensions.clear(), throwsUnsupportedError);

        final extensions = frontend.extensions.toList();
        final copy = PreparedFrontendComponent(
          artifactUri: frontend.artifactUri,
          presentations: frontend.presentations,
          extensions: extensions,
        );
        extensions.clear();
        expect(copy.extensions, frontend.extensions);
        expect(() => copy.extensions.clear(), throwsUnsupportedError);
      },
    );
  }

  PreparedCommandExtension command({
    String label = 'Run Command',
    String library = 'package:example_frontend/command.dart',
    String entrypoint = 'runCommand',
  }) => PreparedCommandExtension(
    extensionId: ExtensionId(_command['extensionId']!),
    commandId: CommandId(_command['commandId']!),
    label: label,
    library: library,
    entrypoint: entrypoint,
  );

  test('round-trips frontend-only commands with zero presentations', () async {
    final PreparedFrontendExtension descriptor = command();
    expect(descriptor.toJson(), _command);
    final commands = [
      descriptor,
      for (final label in [
        '  Command with spaces  ',
        'Ouvrir le projet \u00e9tendu',
        'L' * 160,
        '\u{1f680}' * 80,
      ])
        command(
          label: label,
          library: 'package:example_frontend/src/another_command.g.dart',
          entrypoint: r'_runCommand$2',
        ),
    ];
    final directory = await install(
      'commands',
      _manifest(
        components: {
          'frontend': {..._frontend(), 'extensions': commands},
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.backendArtifactUri, isNull);
    final frontend = installation.frontend!;
    expect(frontend.artifactUri, directory.uri.resolve('frontend.evc'));
    expect(frontend.presentations, isEmpty);
    expect(frontend.extensions, everyElement(isA<PreparedCommandExtension>()));
    final decoded = frontend.extensions.first as PreparedCommandExtension;
    expect(decoded.extensionId, ExtensionId(_command['extensionId']!));
    expect(decoded.commandId, CommandId(_command['commandId']!));
    expect(decoded.label, _command['label']);
    expect(decoded.library, _command['library']);
    expect(decoded.entrypoint, _command['entrypoint']);
    expect(
      frontend.extensions.map((extension) => extension.toJson()),
      commands.map((extension) => extension.toJson()),
    );
    expect(() => frontend.extensions.clear(), throwsUnsupportedError);
  });

  PreparedSessionCommandExtension sessionCommand({
    String label = 'Run Session Command',
    String library = 'package:example_frontend/command.dart',
    String entrypoint = 'runSessionCommand',
    Iterable<String> backendServices = const [],
  }) => PreparedSessionCommandExtension(
    extensionId: ExtensionId(_sessionCommand['extensionId']!),
    commandId: CommandId(_sessionCommand['commandId']!),
    label: label,
    library: library,
    entrypoint: entrypoint,
    backendServices: backendServices,
  );

  for (final explicitServices in [false, true]) {
    test(
      'Session Command defaults are frontend-only with explicit services=$explicitServices',
      () async {
        await install(
          'session-command',
          _manifest(
            components: {
              'frontend': {
                ..._frontend(),
                'extensions': [
                  {
                    ..._sessionCommand,
                    if (explicitServices) 'backendServices': <String>[],
                  },
                ],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final installation = catalog.installations.single;
        expect(installation.backendArtifactUri, isNull);
        expect(installation.frontend!.presentations, isEmpty);
        final parsed =
            installation.frontend!.extensions.single
                as PreparedSessionCommandExtension;
        expect(
          parsed.extensionId,
          ExtensionId(_sessionCommand['extensionId']!),
        );
        expect(parsed.commandId, CommandId(_sessionCommand['commandId']!));
        expect(parsed.clipboardWrite, isFalse);
        expect(parsed.feedback, isFalse);
        expect(parsed.label, _sessionCommand['label']);
        expect(parsed.library, _sessionCommand['library']);
        expect(parsed.entrypoint, _sessionCommand['entrypoint']);
        expect(parsed.backendServices, isEmpty);
        expect(parsed.backendServices.clear, throwsUnsupportedError);
        expect(parsed.toJson(), {
          ..._sessionCommand,
          'backendServices': <String>[],
        });
        final descriptor = sessionCommand();
        expect(descriptor.toJson(), parsed.toJson());
        expect(descriptor.backendServices.clear, throwsUnsupportedError);
      },
    );
  }

  test('Session Command snapshots and roundtrips service allowlists', () async {
    final services = ['example.session', 'testService', 'V1_read-write'];
    final descriptor = sessionCommand(backendServices: services);
    services.clear();
    expect(descriptor.backendServices, [
      'example.session',
      'testService',
      'V1_read-write',
    ]);
    expect(descriptor.backendServices.clear, throwsUnsupportedError);
    expect(
      () => descriptor.backendServices[0] = 'other.service',
      throwsUnsupportedError,
    );
    final commands = [
      descriptor,
      for (final label in [
        '  Session Command with spaces  ',
        'Ouvrir le projet \u00e9tendu',
        'L' * 160,
        '\u{1f680}' * 80,
      ])
        sessionCommand(
          label: label,
          library: 'package:example_frontend/src/another_command.g.dart',
          entrypoint: r'_runSessionCommand$2',
        ),
    ];
    final json = commands.map((command) => command.toJson()).toList();
    await install(
      'session-commands',
      _manifest(
        components: {
          'frontend': {..._frontend(), 'extensions': json},
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.backendArtifactUri, isNull);
    final parsed = installation.frontend!.extensions
        .cast<PreparedSessionCommandExtension>();
    expect(parsed.map((command) => command.toJson()), json);
    (json.first['backendServices']! as List)[0] = 'changed.service';
    json.first.clear();
    expect(descriptor.toJson()['backendServices'], [
      'example.session',
      'testService',
      'V1_read-write',
    ]);
    expect(parsed.first.toJson(), descriptor.toJson());
    expect(parsed.first.backendServices.clear, throwsUnsupportedError);
  });

  for (final clipboardWrite in [false, true]) {
    for (final feedback in [false, true]) {
      test(
        'Session Command native opt-ins $clipboardWrite/$feedback',
        () async {
          await install(
            'command-opt-ins',
            _manifest(
              components: {
                'frontend': {
                  ..._frontend(),
                  'extensions': [
                    {
                      ..._sessionCommand,
                      'clipboardWrite': clipboardWrite,
                      'feedback': feedback,
                    },
                  ],
                },
              },
            ),
          );
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.issues, isEmpty);
          final parsed =
              catalog.installations.single.frontend!.extensions.single
                  as PreparedSessionCommandExtension;
          expect(parsed.clipboardWrite, clipboardWrite);
          expect(parsed.feedback, feedback);
          expect(parsed.toJson(), {
            ..._sessionCommand,
            'backendServices': <String>[],
            if (clipboardWrite) 'clipboardWrite': true,
            if (feedback) 'feedback': true,
          });
        },
      );
    }
  }

  PreparedConsoleActionCommandExtension consoleActionCommand({
    String actionId = 'new-console',
  }) => PreparedConsoleActionCommandExtension(
    extensionId: ExtensionId(_consoleActionCommand['extensionId']!),
    commandId: CommandId(_consoleActionCommand['commandId']!),
    consoleExtensionId: ExtensionId(
      _consoleActionCommand['consoleExtensionId']!,
    ),
    actionId: actionId,
  );

  test(
    'round-trips Console action Commands without resolving targets',
    () async {
      final PreparedFrontendExtension descriptor = consoleActionCommand();
      expect(descriptor.toJson(), _consoleActionCommand);
      final directory = await install(
        'console-command',
        _manifest(
          components: {
            'frontend': {
              ..._frontend(),
              'extensions': [descriptor],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      final frontend = installation.frontend!;
      expect(frontend.artifactUri, directory.uri.resolve('frontend.evc'));
      expect(frontend.presentations, isEmpty);
      final decoded =
          frontend.extensions.single as PreparedConsoleActionCommandExtension;
      expect(
        decoded.extensionId,
        ExtensionId(_consoleActionCommand['extensionId']!),
      );
      expect(decoded.commandId, CommandId(_consoleActionCommand['commandId']!));
      expect(decoded.consoleExtensionId, ExtensionId('org.example.console'));
      expect(decoded.actionId, 'new-console');
      expect(decoded.toJson(), _consoleActionCommand);
      expect(() => frontend.extensions.clear(), throwsUnsupportedError);
    },
  );

  test('Console actions and Command references share bounded ASCII IDs', () {
    for (final id in ['a', '0', 'A0._-', 'a' * 128]) {
      expect(consoleActionCommand(actionId: id).actionId, id);
      expect(
        PreparedConsoleAction(
          id: id,
          label: 'New Console',
          entrypoint: 'newConsole',
        ).id,
        id,
      );
    }
    for (final id in invalidConsoleActionIds) {
      expect(() => consoleActionCommand(actionId: id), throwsFormatException);
      expect(
        () => PreparedConsoleAction(
          id: id,
          label: 'New Console',
          entrypoint: 'newConsole',
        ),
        throwsFormatException,
      );
    }
  });

  test('commands coexist with selectors and presentations in order', () async {
    await install(
      'mixed',
      _manifest(
        components: {
          'frontend': {
            ..._frontend(
              presentations: [
                _session,
                _console,
                {
                  ..._mainContent,
                  'actions': [_mainContentAction],
                },
              ],
            ),
            'extensions': [
              _command,
              _sessionCommand,
              _consoleActionCommand,
              _mainContentActionCommand,
              _projectSelector,
              _command,
            ],
          },
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final frontend = catalog.installations.single.frontend!;
    expect(
      frontend.presentations.first,
      isA<PreparedMainContentPresentation>(),
    );
    expect(frontend.presentations[1], isA<PreparedConsolePresentation>());
    expect(
      (frontend.presentations.last as PreparedMainContentPresentation)
          .actions
          .single
          .id,
      _mainContentActionCommand['actionId'],
    );
    expect(frontend.extensions.map((extension) => extension.toJson()), [
      _command,
      {..._sessionCommand, 'backendServices': <String>[]},
      _consoleActionCommand,
      _mainContentActionCommand,
      _projectSelector,
      _command,
    ]);
  });

  test(
    'Console action Command target semantics remain activation-owned',
    () async {
      for (final (index, console) in [
        {..._console, 'extensionId': 'org.example.other-console'},
        {..._console, 'actions': <Object?>[]},
        {..._console, 'actions': <Object?>[], 'readOnly': true},
      ].indexed) {
        await install(
          'unresolved-$index',
          _manifest(
            id: 'org.example.unresolved-$index',
            components: {
              'frontend': {
                ..._frontend(presentations: [console]),
                'extensions': [_consoleActionCommand],
              },
            },
          ),
        );
      }
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      expect(catalog.installations, hasLength(3));
      expect(
        catalog.installations.map((item) => item.frontend!.extensions.single),
        everyElement(isA<PreparedConsoleActionCommandExtension>()),
      );
    },
  );

  final invalidConsoleActionCommands = <String, Object?>{
    'case-sensitive kind': {
      ..._consoleActionCommand,
      'kind': 'ConsoleActionCommand',
    },
    for (final field in [
      'unknown',
      'role',
      'library',
      'entrypoint',
      'label',
      'displayName',
      'projectProviderId',
      'backendServices',
      'optionalBackendServices',
      'strategyAffinity',
      'sessionExecution',
      'hostAdapter',
      'configuration',
      'availability',
      'arguments',
      'sessionId',
      'environmentId',
      'authority',
    ])
      'unsupported $field': {..._consoleActionCommand, field: 'unsupported'},
    for (final field in ['extensionId', 'commandId', 'consoleExtensionId'])
      for (final id in [
        'console',
        'not namespaced',
        'org.Example.console',
        'org.example..console',
        'org.example.console-',
        'org.example.-console',
        'org.example_console',
        'org.ex\u00e4mple.console',
        ' org.example.console',
        'org.example.console ',
        'org.example.console\n',
      ])
        'invalid $field ${jsonEncode(id)}': {
          ..._consoleActionCommand,
          field: id,
        },
    for (final id in invalidConsoleActionIds)
      'invalid actionId ${jsonEncode(id)}': {
        ..._consoleActionCommand,
        'actionId': id,
      },
  };
  for (final entry in invalidConsoleActionCommands.entries) {
    test(
      'Console action Command ${entry.key} invalidates only frontend',
      () async {
        final directory = await install(
          'console-commands',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': {
                ..._frontend(presentations: [_console]),
                'extensions': [_command, entry.value, _projectSelector],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final installation = catalog.installations.single;
        expect(installation.frontend, isNull);
        expect(
          installation.backendArtifactUri,
          directory.uri.resolve('backend.aot'),
        );
        final issue = catalog.issues.single;
        expect(issue.component, PreparedPluginComponent.frontend);
        expect(issue.pluginId, installation.metadata.id);
        expect(issue.installationDirectory.uri, directory.uri);
        expect(issue.message, isNotEmpty);
        if (entry.key.startsWith('invalid actionId')) {
          expect(issue.message, contains('frontend.extensions[1].actionId'));
        }
      },
    );
  }

  PreparedMainContentActionCommandExtension mainContentActionCommand({
    String actionId = 'open',
  }) => PreparedMainContentActionCommandExtension(
    extensionId: ExtensionId(_mainContentActionCommand['extensionId']!),
    commandId: CommandId(_mainContentActionCommand['commandId']!),
    mainContentExtensionId: ExtensionId(
      _mainContentActionCommand['mainContentExtensionId']!,
    ),
    actionId: actionId,
  );

  test(
    'round-trips Main Content action Commands without resolving targets',
    () async {
      final PreparedFrontendExtension descriptor = mainContentActionCommand();
      expect(descriptor.toJson(), _mainContentActionCommand);
      final directory = await install(
        'main-content-command',
        _manifest(
          components: {
            'frontend': {
              ..._frontend(),
              'extensions': [descriptor],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendArtifactUri, isNull);
      final frontend = installation.frontend!;
      expect(frontend.artifactUri, directory.uri.resolve('frontend.evc'));
      expect(frontend.presentations, isEmpty);
      final decoded =
          frontend.extensions.single
              as PreparedMainContentActionCommandExtension;
      expect(
        decoded.extensionId,
        ExtensionId(_mainContentActionCommand['extensionId']!),
      );
      expect(
        decoded.commandId,
        CommandId(_mainContentActionCommand['commandId']!),
      );
      expect(
        decoded.mainContentExtensionId,
        ExtensionId('org.example.main-content'),
      );
      expect(decoded.actionId, 'open');
      expect(decoded.toJson(), _mainContentActionCommand);
      expect(() => frontend.extensions.clear(), throwsUnsupportedError);
    },
  );

  test(
    'Main Content action Command IDs retain owning action semantics',
    () async {
      final ids = [
        'open',
        ' open source ',
        '_open/source:1',
        'open\nsource',
        '\u00e9',
        '\u0000',
        'a' * 129,
      ];
      final descriptors = [
        for (final id in ids) mainContentActionCommand(actionId: id),
      ];
      for (final id in ids) {
        expect(
          PreparedMainContentAction(
            id: id,
            label: 'Open',
            entrypoint: 'openInput',
          ).id,
          id,
        );
      }
      for (final id in ['', ' ', '\t\n', '\u00a0']) {
        expect(
          () => mainContentActionCommand(actionId: id),
          throwsFormatException,
        );
        expect(
          () => PreparedMainContentAction(
            id: id,
            label: 'Open',
            entrypoint: 'openInput',
          ),
          throwsFormatException,
        );
      }
      await install(
        'main-content-action-ids',
        _manifest(
          components: {
            'frontend': {..._frontend(), 'extensions': descriptors},
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      expect(
        catalog.installations.single.frontend!.extensions
            .cast<PreparedMainContentActionCommandExtension>()
            .map((descriptor) => descriptor.actionId),
        ids,
      );
    },
  );

  test(
    'Main Content action Command target semantics remain activation-owned',
    () async {
      final target = {
        ..._mainContent,
        'actions': [_mainContentAction],
      };
      final cases = [
        [
          {...target, 'extensionId': 'org.example.other-main-content'},
        ],
        [_mainContent],
        [target, target],
        [
          {..._console, 'extensionId': _mainContent['extensionId']},
        ],
      ];
      for (final (index, presentations) in cases.indexed) {
        await install(
          'unresolved-$index',
          _manifest(
            id: 'org.example.unresolved-$index',
            components: {
              'frontend': {
                ..._frontend(presentations: presentations),
                'extensions': [_mainContentActionCommand],
              },
            },
          ),
        );
      }
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.issues, isEmpty);
      expect(catalog.installations, hasLength(cases.length));
      expect(
        catalog.installations.map((item) => item.frontend!.extensions.single),
        everyElement(isA<PreparedMainContentActionCommandExtension>()),
      );
    },
  );

  final invalidMainContentActionCommands = <String, Object?>{
    'case-sensitive kind': {
      ..._mainContentActionCommand,
      'kind': 'MainContentActionCommand',
    },
    for (final field in [
      'unknown',
      'role',
      'library',
      'entrypoint',
      'initialize',
      'label',
      'displayName',
      'consoleExtensionId',
      'projectProviderId',
      'backendServices',
      'optionalBackendServices',
      'strategyAffinity',
      'sessionExecution',
      'retainedData',
      'nativeCodeEditor',
      'environmentTextFiles',
      'operations',
      'hostAdapter',
      'configuration',
      'availability',
      'arguments',
      'context',
      'projectId',
      'taskId',
      'sessionId',
      'environmentId',
      'environmentKey',
      'authority',
      'hostServices',
      'hostContext',
      'hostInvocationContext',
      'hostInfrastructureContext',
    ])
      'unsupported $field': {
        ..._mainContentActionCommand,
        field: 'unsupported',
      },
    for (final field in ['extensionId', 'commandId', 'mainContentExtensionId'])
      for (final id in [
        'main-content',
        'not namespaced',
        'org.Example.main-content',
        'org.example..main-content',
        'org.example.main-content-',
        'org.example.-main-content',
        'org.example_main-content',
        'org.ex\u00e4mple.main-content',
        ' org.example.main-content',
        'org.example.main-content ',
        'org.example.main-content\n',
      ])
        'invalid $field ${jsonEncode(id)}': {
          ..._mainContentActionCommand,
          field: id,
        },
  };
  for (final entry in invalidMainContentActionCommands.entries) {
    test(
      'Main Content action Command ${entry.key} invalidates only frontend',
      () async {
        final directory = await install(
          'main-content-commands',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': {
                ..._frontend(presentations: [_mainContent]),
                'extensions': [_command, entry.value, _projectSelector],
              },
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final installation = catalog.installations.single;
        expect(installation.frontend, isNull);
        expect(
          installation.backendArtifactUri,
          directory.uri.resolve('backend.aot'),
        );
        final issue = catalog.issues.single;
        expect(issue.component, PreparedPluginComponent.frontend);
        expect(issue.pluginId, installation.metadata.id);
        expect(issue.installationDirectory.uri, directory.uri);
        expect(issue.message, isNotEmpty);
      },
    );
  }

  final invalidCommandLabels = [
    '',
    '   ',
    '\u00a0',
    'L' * 161,
    '\u{1f680}' * 81,
    'before\u2028after',
    'before\u2029after',
    for (var unit = 0; unit <= 0x9f; unit++)
      if (unit < 0x20 || unit >= 0x7f)
        'before${String.fromCharCode(unit)}after',
  ];
  final invalidCommandOperations = {
    'library': [
      '',
      ' ',
      'lib/command.dart',
      'file:///command.dart',
      'package://example/command.dart',
      'package:bad-package/command.dart',
      'package:BadPackage/command.dart',
      'package:1example/command.dart',
      'package:example/',
      'package:example/command',
      'package:example/command.txt',
      'package:example/command.dart/',
      'package:example//command.dart',
      'package:example/./command.dart',
      'package:example/nested/../command.dart',
      'package:example/../../command.dart',
      r'package:example/src\command.dart',
      'package:example/%63ommand.dart',
      'package:example/%2e%2e/command.dart',
      'package:example/command.dart?query',
      'package:example/command.dart#fragment',
      'package:example/my command.dart',
      ' package:example/command.dart',
      'package:example/command.dart\n',
    ],
    'entrypoint': [
      '',
      ' ',
      'Command.run',
      'runCommand()',
      'run-command',
      '1runCommand',
      'run Command',
      ' runCommand',
      'runCommand ',
      'runCommand\n',
      r'run\u0043ommand',
    ],
  };

  test('Command constructor validates labels and canonical operations', () {
    for (final label in invalidCommandLabels) {
      expect(() => command(label: label), throwsArgumentError);
    }
    for (final library in invalidCommandOperations['library']!) {
      expect(() => command(library: library), throwsFormatException);
    }
    for (final entrypoint in invalidCommandOperations['entrypoint']!) {
      expect(() => command(entrypoint: entrypoint), throwsFormatException);
    }
  });

  final invalidCommands = <String, Object?>{
    'case-sensitive kind': {..._command, 'kind': 'Command'},
    for (final field in [
      'unknown',
      'role',
      'displayName',
      'projectProviderId',
      'backendServices',
      'optionalBackendServices',
      'strategyAffinity',
      'sessionExecution',
      'hostAdapter',
      'configuration',
      'availability',
      'arguments',
    ])
      'unsupported $field': {..._command, field: 'unsupported'},
    for (final field in ['extensionId', 'commandId'])
      for (final id in [
        'command',
        'not namespaced',
        'org.Example.command',
        'org.example..command',
        'org.example.command-',
        'org.example.-command',
        'org.example_command',
        'org.ex\u00e4mple.command',
        ' org.example.command',
        'org.example.command ',
        'org.example.command\n',
      ])
        'invalid $field ${jsonEncode(id)}': {..._command, field: id},
    for (final label in invalidCommandLabels)
      'invalid label ${jsonEncode(label)}': {..._command, 'label': label},
    for (final field in invalidCommandOperations.entries)
      for (final value in field.value)
        'invalid ${field.key} ${jsonEncode(value)}': {
          ..._command,
          field.key: value,
        },
  };
  for (final entry in invalidCommands.entries) {
    test('Command ${entry.key} invalidates only frontend', () async {
      final directory = await install(
        'commands',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': {
              ..._frontend(presentations: [_session]),
              'extensions': [_projectSelector, entry.value, _command],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      final installation = catalog.installations.single;
      expect(installation.frontend, isNull);
      expect(
        installation.backendArtifactUri,
        directory.uri.resolve('backend.aot'),
      );
      final issue = catalog.issues.single;
      expect(issue.component, PreparedPluginComponent.frontend);
      expect(issue.pluginId, installation.metadata.id);
      expect(issue.installationDirectory.uri, directory.uri);
      expect(issue.message, isNotEmpty);
      if (entry.key.startsWith('invalid label')) {
        expect(issue.message, contains('frontend.extensions[1].label'));
      }
    });
  }

  final invalidSessionCommandServices = <Object?>[
    null,
    false,
    1,
    'example.session',
    {},
    [null],
    [false],
    [1],
    [<Object?>[]],
    [<String, Object?>{}],
    for (final service in [
      '',
      ' ',
      ' example.session',
      'example.session ',
      'example.session\n',
      'example/session',
      'example..session',
      '.example.session',
      'example.session-',
      'example.s\u00e9ssion',
    ])
      [service],
    ['example.session', 'example.session'],
  ];

  test('Session Command constructor validates operation and services', () {
    for (final label in invalidCommandLabels) {
      expect(() => sessionCommand(label: label), throwsArgumentError);
    }
    for (final library in invalidCommandOperations['library']!) {
      expect(() => sessionCommand(library: library), throwsFormatException);
    }
    for (final entrypoint in invalidCommandOperations['entrypoint']!) {
      expect(
        () => sessionCommand(entrypoint: entrypoint),
        throwsFormatException,
      );
    }
    for (final services
        in invalidSessionCommandServices.whereType<List<String>>()) {
      expect(
        () => sessionCommand(backendServices: services),
        throwsFormatException,
      );
    }
  });

  final invalidSessionCommands = <String, Object?>{
    for (final field in ['clipboardWrite', 'feedback'])
      for (final invalid in [null, 'true', 1, <Object?>[], <String, Object?>{}])
        'invalid $field $invalid': {..._sessionCommand, field: invalid},
    'case-sensitive kind': {..._sessionCommand, 'kind': 'SessionCommand'},
    for (final field in [
      'unknown',
      'role',
      'displayName',
      'projectProviderId',
      'providerId',
      'pluginId',
      'backendId',
      'optionalBackendServices',
      'capabilities',
      'strategyId',
      'strategyAffinity',
      'sessionExecution',
      'sessionFeedback',
      'requiresSession',
      'environmentTextFiles',
      'hostAdapter',
      'configuration',
      'availability',
      'arguments',
      'context',
      'projectId',
      'taskId',
      'sessionId',
      'environmentId',
      'environmentKey',
      'authority',
      'grants',
      'permissions',
      'hostServices',
      'hostContext',
      'hostInvocationContext',
      'hostInfrastructureContext',
    ])
      'unsupported $field': {..._sessionCommand, field: 'unsupported'},
    for (final field in ['extensionId', 'commandId'])
      for (final id in [
        'command',
        'not namespaced',
        'org.Example.command',
        'org.example..command',
        'org.example.command-',
        'org.example.-command',
        'org.example_command',
        'org.ex\u00e4mple.command',
        ' org.example.command',
        'org.example.command ',
        'org.example.command\n',
      ])
        'invalid $field ${jsonEncode(id)}': {..._sessionCommand, field: id},
    for (final label in invalidCommandLabels)
      'invalid label ${jsonEncode(label)}': {
        ..._sessionCommand,
        'label': label,
      },
    for (final field in invalidCommandOperations.entries)
      for (final value in field.value)
        'invalid ${field.key} ${jsonEncode(value)}': {
          ..._sessionCommand,
          field.key: value,
        },
    for (final services in invalidSessionCommandServices)
      'invalid services ${jsonEncode(services)}': {
        ..._sessionCommand,
        'backendServices': services,
      },
  };
  for (final entry in invalidSessionCommands.entries) {
    test('Session Command ${entry.key} invalidates only frontend', () async {
      final directory = await install(
        'invalid-session-command',
        _manifest(
          components: {
            'backend': {
              'artifact': 'backend.aot',
              'consumesCapabilities': [consumedCapability],
            },
            'frontend': {
              ..._frontend(presentations: [_session]),
              'extensions': [_command, entry.value, _projectSelector],
            },
          },
        ),
      );
      final healthyDirectory = await install(
        'healthy',
        _manifest(
          id: 'org.example.healthy',
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': {
              ..._frontend(),
              'extensions': [_command],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, hasLength(2));
      final installation = catalog.installations.last;
      expect(installation.frontend, isNull);
      expect(
        installation.backendArtifactUri,
        directory.uri.resolve('backend.aot'),
      );
      expect(installation.backendConsumedCapabilitiesToJson(), [
        consumedCapability,
      ]);
      final healthy = catalog.installations.first;
      expect(healthy.metadata.id, PluginId('org.example.healthy'));
      expect(
        healthy.backendArtifactUri,
        healthyDirectory.uri.resolve('backend.aot'),
      );
      expect(healthy.frontend!.extensions.single.toJson(), _command);
      final issue = catalog.issues.single;
      expect(issue.component, PreparedPluginComponent.frontend);
      expect(issue.pluginId, installation.metadata.id);
      expect(issue.installationDirectory.uri, directory.uri);
      expect(issue.message, isNotEmpty);
      if (entry.key.startsWith('invalid label')) {
        expect(issue.message, contains('frontend.extensions[1].label'));
      }
      if (entry.key.startsWith('unsupported')) {
        expect(issue.message, contains('unsupported fields'));
      }
    });
  }

  test('explicit empty extensions coexist with presentations', () async {
    await install(
      'frontend',
      _manifest(
        components: {
          'frontend': {
            ..._frontend(presentations: [_session]),
            'extensions': <Object?>[],
          },
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final frontend = catalog.installations.single.frontend!;
    expect(
      frontend.presentations.single,
      isA<PreparedMainContentPresentation>(),
    );
    expect(frontend.extensions, isEmpty);
    expect(() => frontend.extensions.clear(), throwsUnsupportedError);
  });

  for (final affinity in PreparedStrategyAffinity.values) {
    test(
      'Main Content metadata decodes ${affinity.name} and opt-in services',
      () async {
        await install(
          'session',
          _manifest(
            components: {
              'frontend': _frontend(
                presentations: [
                  {
                    ..._session,
                    'strategyAffinity': affinity.name,
                    'sessionExecution': true,
                    'backendServices': ['history.v1', 'testService'],
                    'optionalBackendServices': ['draft.v1'],
                  },
                ],
              ),
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        final descriptor =
            catalog.installations.single.frontend!.presentations.single
                as PreparedMainContentPresentation;
        expect(descriptor.sessionExecution, isTrue);
        expect(descriptor.strategyAffinity, affinity);
        expect(descriptor.backendServices, ['history.v1', 'testService']);
        expect(descriptor.optionalBackendServices, ['draft.v1']);
      },
    );
  }

  test(
    'Main Content constructor snapshots and validates the service allowlist',
    () {
      PreparedMainContentPresentation descriptor(
        List<String> services, [
        List<String> optionalServices = const [],
      ]) => PreparedMainContentPresentation(
        extensionId: ExtensionId(_session['extensionId']! as String),
        order: 100,
        initialize: _session['initialize']! as String,
        library: _session['library']! as String,
        entrypoint: _session['entrypoint']! as String,
        backendServices: services,
        optionalBackendServices: optionalServices,
      );
      final services = ['history.v1'];
      final prepared = descriptor(services);
      services.clear();
      expect(prepared.backendServices, ['history.v1']);
      expect(
        () => prepared.backendServices.add('other'),
        throwsUnsupportedError,
      );
      expect(() => descriptor(['a', 'a']), throwsFormatException);
      expect(() => descriptor(['not a service']), throwsFormatException);
      final optionalServices = ['draft.v1'];
      final optional = descriptor([], optionalServices);
      optionalServices.clear();
      expect(optional.optionalBackendServices, ['draft.v1']);
      expect(optional.backendServices, isEmpty);
      expect(optional.sessionExecution, isFalse);
      expect(optional.strategyAffinity, PreparedStrategyAffinity.independent);
      expect(
        () => optional.optionalBackendServices.clear(),
        throwsUnsupportedError,
      );
      expect(() => descriptor([], ['a', 'a']), throwsFormatException);
      expect(() => descriptor([], ['not a service']), throwsFormatException);
      expect(() => descriptor(['a'], ['a']), throwsFormatException);
    },
  );

  test('OpenAI backend and native frontend are one installation', () async {
    final directory = await install(
      'openai',
      _manifest(
        id: 'dev.adele.openai',
        components: {
          'backend': {'artifact': 'backend.aot'},
          'frontend': _frontend(presentations: [_modelNativeActivity]),
        },
      ),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final installation = catalog.installations.single;
    expect(installation.metadata.id, PluginId('dev.adele.openai'));
    expect(
      installation.backendArtifactUri,
      directory.uri.resolve('backend.aot'),
    );
    expect(
      installation.frontend!.artifactUri,
      directory.uri.resolve('frontend.evc'),
    );
    expect(
      installation.frontend!.presentations.single,
      isA<PreparedModelNativeActivityPresentation>(),
    );
  });

  for (final component in PreparedPluginComponent.values) {
    final invalidComponents = <String, Object?>{
      'null': null,
      'array': [],
      'string': 'invalid',
      'missing artifact': component == PreparedPluginComponent.backend
          ? <String, Object?>{}
          : {'presentations': <Object?>[]},
      'missing artifact file': component == PreparedPluginComponent.backend
          ? {'artifact': 'missing.aot'}
          : _frontend(artifact: 'missing.evc'),
      'unknown key': component == PreparedPluginComponent.backend
          ? {'artifact': 'backend.aot', 'entrypoint': 'bin/main.dart'}
          : {..._frontend(), 'source': 'lib/frontend.dart'},
      if (component == PreparedPluginComponent.frontend) ...{
        'missing presentations': {'artifact': 'frontend.evc'},
        for (final value in <Object?>[null, 1, false, 'invalid', {}])
          'non-array presentations $value': _frontend(presentations: value),
        for (final value in <Object?>[null, 1, false, 'invalid', {}])
          'non-array extensions $value': {
            ..._frontend(presentations: [_session]),
            'extensions': value,
          },
      },
    };
    for (final entry in invalidComponents.entries) {
      test('${component.name} ${entry.key} retains healthy sibling', () async {
        final directory = await install(
          'plugin',
          _manifest(
            components: {
              'backend': {'artifact': 'backend.aot'},
              'frontend': _frontend(presentations: [_session]),
              component.name: entry.value,
            },
          ),
        );
        final catalog = await PreparedPluginCatalog.discover(root.path);
        final installation = catalog.installations.single;
        final issue = catalog.issues.single;
        expect(issue.component, component);
        expect(issue.pluginId, installation.metadata.id);
        expect(issue.installationDirectory.uri, directory.uri);
        expect(issue.message, isNotEmpty);
        if (component == PreparedPluginComponent.backend) {
          expect(installation.backendArtifactUri, isNull);
          expect(
            installation.frontend!.artifactUri,
            directory.uri.resolve('frontend.evc'),
          );
          expect(
            installation.frontend!.presentations.single,
            isA<PreparedMainContentPresentation>(),
          );
        } else {
          expect(installation.frontend, isNull);
          expect(
            installation.backendArtifactUri,
            directory.uri.resolve('backend.aot'),
          );
        }
      });
    }
  }

  test(
    'both invalid components retain identity with deterministic issues',
    () async {
      await install(
        'plugin',
        _manifest(components: {'frontend': null, 'backend': null}),
      );
      final first = await PreparedPluginCatalog.discover(root.path);
      final second = await PreparedPluginCatalog.discover(root.path);
      expect(
        first.installations.single.metadata.id,
        PluginId('org.example.plugin'),
      );
      expect(first.installations.single.backendArtifactUri, isNull);
      expect(first.installations.single.frontend, isNull);
      expect(first.issues.map((issue) => issue.component), [
        PreparedPluginComponent.backend,
        PreparedPluginComponent.frontend,
      ]);
      expect(
        second.issues.map((issue) => (issue.component, issue.message)),
        first.issues.map((issue) => (issue.component, issue.message)),
      );
    },
  );

  for (final descriptor in [
    _session,
    _toolActivity,
    _modelNativeActivity,
    _projectSelector,
    _command,
    _sessionCommand,
    _consoleActionCommand,
    _mainContentActionCommand,
  ]) {
    final list = descriptor.containsKey('kind')
        ? 'extensions'
        : 'presentations';
    for (final field in descriptor.keys.where((key) => key != 'order')) {
      test(
        '${descriptor['role'] ?? descriptor['kind']} requires nonblank string $field',
        () async {
          final invalidValues = <Object?>[
            null,
            1,
            false,
            [],
            {},
            '',
            '  ',
            '\t\n',
          ];
          for (var index = 0; index <= invalidValues.length; index++) {
            final invalid = <String, Object?>{...descriptor};
            if (index == invalidValues.length) {
              invalid.remove(field);
            } else {
              invalid[field] = invalidValues[index];
            }
            await install(
              'case-$index',
              _manifest(
                id: 'org.example.case-$index',
                components: {
                  'backend': {'artifact': 'backend.aot'},
                  'frontend': {
                    ..._frontend(presentations: [_session]),
                    'extensions': [_projectSelector],
                    list: [descriptor, invalid, descriptor],
                  },
                },
              ),
            );
          }
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.installations, hasLength(invalidValues.length + 1));
          expect(
            catalog.installations.map((item) => item.frontend),
            everyElement(isNull),
          );
          expect(
            catalog.installations.map((item) => item.backendArtifactUri),
            everyElement(isNotNull),
          );
          expect(catalog.issues, hasLength(invalidValues.length + 1));
          expect(
            catalog.issues.map((issue) => issue.component),
            everyElement(PreparedPluginComponent.frontend),
          );
          expect(
            catalog.issues.map((issue) => issue.message),
            everyElement(contains('frontend.$list[1].$field')),
          );
        },
      );
    }
  }

  final invalidDescriptors = <String, Object?>{
    'null descriptor': null,
    'array descriptor': [],
    'string descriptor': 'session',
    'behavioral extension in presentations': _projectSelector,
    'command extension in presentations': _command,
    'session command extension in presentations': _sessionCommand,
    'session command presentation role': {
      ..._sessionCommand,
      'role': 'sessionCommand',
    }..remove('kind'),
    'console action command extension in presentations': _consoleActionCommand,
    'console action command presentation role': {
      ..._consoleActionCommand,
      'role': 'consoleActionCommand',
    }..remove('kind'),
    'main content action command extension in presentations':
        _mainContentActionCommand,
    'main content action command presentation role': {
      ..._mainContentActionCommand,
      'role': 'mainContentActionCommand',
    }..remove('kind'),
    'command presentation role': {..._command, 'role': 'command'}
      ..remove('kind'),
    'project selector presentation role': {
      ..._projectSelector,
      'role': 'projectSelector',
    }..remove('kind'),
    'unknown role': {..._session, 'role': 'future'},
    'removed session role': {..._session, 'role': 'session'},
    'case-sensitive role': {..._session, 'role': 'Session'},
    'foreign session field': {..._session, 'toolId': 'org.example.tool'},
    'removed hostAdapter': {..._session, 'hostAdapter': 'example.session.v1'},
    for (final value in <Object?>[null, 'true', 1, [], {}])
      'invalid sessionExecution $value': {
        ..._session,
        'sessionExecution': value,
      },
    for (final value in <Object?>[
      null,
      true,
      1,
      [],
      {},
      '',
      'owning-backend',
      'OwningBackend',
    ])
      'invalid strategyAffinity $value': {
        ..._session,
        'strategyAffinity': value,
      },
    for (final value in <Object?>[
      null,
      true,
      1,
      '',
      {},
      ['a', 'a'],
      [1],
      [null],
      [''],
      [' spaced'],
      ['path/service'],
      ['a..b'],
    ])
      for (final field in ['backendServices', 'optionalBackendServices'])
        'invalid $field $value': {..._session, field: value},
    'overlapping required and optional backend services': {
      ..._session,
      'backendServices': ['same.service'],
      'optionalBackendServices': ['same.service'],
    },
    for (final descriptor in [
      _console,
      browser,
      _toolActivity,
      _modelNativeActivity,
    ])
      '${descriptor['role']} optional backend services': {
        ...descriptor,
        'optionalBackendServices': <String>[],
      },
    'foreign tool field': {..._toolActivity, 'presentationKind': 'kind'},
    'foreign native field': {..._modelNativeActivity, 'hostAdapter': 'adapter'},
    for (final descriptor in [_session, _toolActivity, _modelNativeActivity])
      '${descriptor['role']} unknown key': {...descriptor, 'unknown': true},
    for (final descriptor in [_session, _toolActivity, _modelNativeActivity])
      for (final field in descriptor.keys.where(
        (key) => key.endsWith('ExtensionId') || key == 'extensionId',
      ))
        '${descriptor['role']} invalid $field': {
          ...descriptor,
          field: 'not namespaced',
        },
  };
  for (final entry in invalidDescriptors.entries) {
    test('${entry.key} invalidates entire frontend only', () async {
      await install(
        'plugin',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(
              presentations: [_session, entry.value, _toolActivity],
            ),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.backendArtifactUri, isNotNull);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
    });
  }

  final invalidExtensions = <String, Object?>{
    'null': null,
    'array': [],
    'string': 'projectSelector',
    'number': 1,
    'boolean': false,
    'unknown kind': {..._projectSelector, 'kind': 'future'},
    'case-sensitive kind': {..._projectSelector, 'kind': 'ProjectSelector'},
    'presentation in extensions': _session,
    for (final field in ['unknown', 'role', 'hostAdapter', 'configuration'])
      'unsupported $field': {..._projectSelector, field: 'unsupported'},
    for (final id in [
      'selector',
      'not namespaced',
      'org.Example.selector',
      'org.example..selector',
      'org.example.selector-',
      ' org.example.selector',
      'org.example.selector ',
    ])
      'invalid ExtensionId $id': {..._projectSelector, 'extensionId': id},
    for (final id in [
      'provider',
      'not namespaced',
      'org.Example.provider',
      'org.example.provider-',
      ' org.example.provider',
      'org.example.provider ',
    ])
      'invalid ProviderId $id': {..._projectSelector, 'projectProviderId': id},
    for (final library in [
      'lib/selector.dart',
      'file:///selector.dart',
      'package://example/selector.dart',
      'package:bad-package/selector.dart',
      'package:BadPackage/selector.dart',
      'package:1example/selector.dart',
      'package:example/',
      'package:example/selector',
      'package:example/selector.txt',
      'package:example/selector.dart/',
      'package:example//selector.dart',
      'package:example/./selector.dart',
      'package:example/nested/../selector.dart',
      'package:example/../../selector.dart',
      r'package:example/src\selector.dart',
      'package:example/%73elector.dart',
      'package:example/%2e%2e/selector.dart',
      'package:example/selector.dart?query',
      'package:example/selector.dart#fragment',
      'package:example/my selector.dart',
      ' package:example/selector.dart',
      'package:example/selector.dart\n',
    ])
      'invalid library ${jsonEncode(library)}': {
        ..._projectSelector,
        'library': library,
      },
    for (final entrypoint in [
      'Selector.selectProject',
      'selectProject()',
      'select-project',
      '1selectProject',
      'select Project',
      ' selectProject',
      'selectProject ',
      'selectProject\n',
      r'select\u0050roject',
    ])
      'invalid entrypoint ${jsonEncode(entrypoint)}': {
        ..._projectSelector,
        'entrypoint': entrypoint,
      },
  };
  for (final entry in invalidExtensions.entries) {
    test('extension ${entry.key} invalidates entire frontend only', () async {
      final directory = await install(
        'plugin',
        _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': {
              ..._frontend(presentations: [_session]),
              'extensions': [_projectSelector, entry.value],
            },
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      final installation = catalog.installations.single;
      expect(
        installation.backendArtifactUri,
        directory.uri.resolve('backend.aot'),
      );
      expect(installation.frontend, isNull);
      final issue = catalog.issues.single;
      expect(issue.component, PreparedPluginComponent.frontend);
      expect(issue.pluginId, installation.metadata.id);
      expect(issue.installationDirectory.uri, directory.uri);
      expect(
        issue.message,
        contains(
          entry.key.startsWith('invalid ExtensionId')
              ? 'extension ID'
              : 'frontend.extensions[1]',
        ),
      );
    });
  }

  test(
    'missing and malformed manifests are isolated and deterministic',
    () async {
      await Directory.fromUri(root.uri.resolve('a-missing/')).create();
      final broken = await install('b-invalid-json', _manifest());
      await File.fromUri(
        broken.uri.resolve('adele_plugin.installation.json'),
      ).writeAsString('{');
      await install('c-valid', _manifest());
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, hasLength(1));
      expect(catalog.issues.map((issue) => issue.installationDirectory.uri), [
        root.uri.resolve('a-missing/'),
        root.uri.resolve('b-invalid-json/'),
      ]);
      expect(
        catalog.issues.map((issue) => issue.message),
        everyElement(isNotEmpty),
      );
    },
  );

  final invalidDocuments = <String, Object?>{
    'null document': null,
    'array document': [],
    'missing version': {..._manifest()}..remove('manifestVersion'),
    'unknown version': {..._manifest(), 'manifestVersion': 2},
    'double version': {..._manifest(), 'manifestVersion': 1.0},
    'string version': {..._manifest(), 'manifestVersion': '1'},
    'boolean version': {..._manifest(), 'manifestVersion': true},
    'missing metadata': {..._manifest()}..remove('metadata'),
    'array metadata': {..._manifest(), 'metadata': <Object?>[]},
    'missing components': {..._manifest()}..remove('components'),
    'null components': {..._manifest(), 'components': null},
    'array components': {..._manifest(), 'components': <Object?>[]},
    'unknown component': {
      ..._manifest(),
      'components': {
        'backend': {'artifact': 'backend.aot'},
        'frontend': _frontend(),
        'unknown': <String, Object?>{},
      },
    },
    for (final field in [
      'exposures',
      'configuration',
      'state',
      'source',
      'backend',
    ])
      'unsupported $field': {..._manifest(), field: <String, Object?>{}},
  };
  for (final entry in invalidDocuments.entries) {
    test('rejects ${entry.key}', () async {
      await install('bad', entry.value);
      await install('good', _manifest(id: 'org.example.unrelated'));
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(
        catalog.installations.single.metadata.id.value,
        'org.example.unrelated',
      );
      expect(catalog.issues, hasLength(1));
      expect(catalog.issues.single.component, isNull);
    });
  }

  for (final field in ['id', 'version', 'displayName', 'description']) {
    for (final value in <Object?>[null, 1, false, [], {}]) {
      test('rejects non-string metadata $field: $value', () async {
        final manifest = _manifest(
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(),
          },
        );
        (manifest['metadata']! as Map<String, Object?>)[field] = value;
        await install('bad', manifest);
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, isEmpty);
        expect(catalog.issues, hasLength(1));
        expect(catalog.issues.single.component, isNull);
      });
    }
    if (field == 'description') continue;
    for (final value in ['', '  ', null]) {
      test('rejects missing or blank metadata $field: $value', () async {
        final manifest = _manifest();
        final metadata = manifest['metadata']! as Map<String, Object?>;
        if (value == null) {
          metadata.remove(field);
        } else {
          metadata[field] = value;
        }
        await install('bad', manifest);
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, isEmpty);
        expect(catalog.issues, hasLength(1));
      });
    }
  }

  test('rejects invalid PluginId and unknown metadata fields', () async {
    await install('invalid-id', _manifest(id: 'not namespaced'));
    final manifest = _manifest();
    (manifest['metadata']! as Map<String, Object?>)['source'] = 'plugin.dart';
    await install('unknown-field', manifest);
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.installations, isEmpty);
    expect(catalog.issues, hasLength(2));
  });

  for (final artifact in <Object?>[
    null,
    1,
    false,
    [],
    {},
    '',
    ' ',
    '/',
    '/tmp/backend.aot',
    '../backend.aot',
    'lib/../../backend.aot',
    'lib/../backend.aot',
    './backend.aot',
    'lib/./backend.aot',
    'lib//backend.aot',
    'lib/',
    r'C:\backend.aot',
    'C:/backend.aot',
    r'lib\backend.aot',
    r'\\server\backend.aot',
    '//server/backend.aot',
    'file:backend.aot',
    'file:///tmp/backend.aot',
    'https://example.com/aot',
    'backend.aot?query',
    'backend.aot#fragment',
    'bad|name.aot',
    'bad*.aot',
    'bad<name.aot',
    'bad>name.aot',
    'bad"name.aot',
    '%2e%2e/backend.aot',
    'backend.aot\u0000',
  ]) {
    test('rejects invalid artifact path: ${jsonEncode(artifact)}', () async {
      final directory = await install(
        'bad',
        _manifest(
          components: {
            'backend': {'artifact': artifact},
            'frontend': _frontend(artifact: artifact),
          },
        ),
      );
      final catalog = await PreparedPluginCatalog.discover(root.path);
      final installation = catalog.installations.single;
      expect(installation.installationDirectory.uri, directory.uri);
      expect(installation.backendArtifactUri, isNull);
      expect(installation.frontend, isNull);
      expect(catalog.issues.map((issue) => issue.component), [
        PreparedPluginComponent.backend,
        PreparedPluginComponent.frontend,
      ]);
    });
  }

  test(
    'requires existing regular artifacts but allows nested relative files',
    () async {
      await install(
        'missing',
        _manifest(id: 'org.example.missing', artifact: 'absent.aot'),
      );
      final folder = await install(
        'directory',
        _manifest(id: 'org.example.directory'),
      );
      await File.fromUri(folder.uri.resolve('backend.aot')).delete();
      await Directory.fromUri(folder.uri.resolve('backend.aot/')).create();
      final nested = await install(
        'nested',
        _manifest(artifact: 'lib/backend file.aot'),
      );
      await Directory.fromUri(nested.uri.resolve('lib/')).create();
      await File.fromUri(
        nested.uri.resolve('lib/backend%20file.aot'),
      ).writeAsString('aot');
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(
        catalog.installations.last.backendArtifactUri,
        nested.uri.resolve('lib/backend%20file.aot'),
      );
      expect(catalog.installations, hasLength(3));
      expect(
        catalog.installations.take(2).map((item) => item.backendArtifactUri),
        everyElement(isNull),
      );
      expect(catalog.issues, hasLength(2));
      expect(
        catalog.issues.map((issue) => issue.component),
        everyElement(PreparedPluginComponent.backend),
      );
    },
  );

  test(
    'frontend requires regular files and allows nested relative paths',
    () async {
      final folder = await install(
        'directory',
        _manifest(
          id: 'org.example.directory',
          components: {
            'backend': {'artifact': 'backend.aot'},
            'frontend': _frontend(),
          },
        ),
      );
      await File.fromUri(folder.uri.resolve('frontend.evc')).delete();
      await Directory.fromUri(folder.uri.resolve('frontend.evc/')).create();
      final nested = await install(
        'nested',
        _manifest(
          components: {
            'frontend': _frontend(artifact: 'lib/frontend file.evc'),
          },
        ),
      );
      await Directory.fromUri(nested.uri.resolve('lib/')).create();
      await File.fromUri(
        nested.uri.resolve('lib/frontend%20file.evc'),
      ).writeAsBytes([]);
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, hasLength(2));
      expect(catalog.installations.first.frontend, isNull);
      expect(
        catalog.installations.first.backendArtifactUri,
        folder.uri.resolve('backend.aot'),
      );
      expect(catalog.issues.single.component, PreparedPluginComponent.frontend);
      expect(catalog.issues.single.message, contains('regular file'));
      expect(
        catalog.installations.last.frontend!.artifactUri,
        nested.uri.resolve('lib/frontend%20file.evc'),
      );
    },
  );

  test(
    'rejects non-regular artifacts without trying to read them',
    () async {
      final directory = await install(
        'pipe',
        _manifest(
          components: {
            'backend': {'artifact': 'pipe'},
            'frontend': _frontend(artifact: 'pipe'),
          },
        ),
      );
      final result = await Process.run('mkfifo', ['${directory.path}/pipe']);
      expect(result.exitCode, 0);
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations.single.backendArtifactUri, isNull);
      expect(catalog.installations.single.frontend, isNull);
      expect(catalog.issues.map((issue) => issue.component), [
        PreparedPluginComponent.backend,
        PreparedPluginComponent.frontend,
      ]);
      expect(
        catalog.issues.map((issue) => issue.message),
        everyElement(contains('regular file')),
      );
    },
    skip: !Platform.isLinux,
  );

  for (final malformedFirst in [false, true]) {
    test(
      'all duplicate identities excluded, malformed first=$malformedFirst',
      () async {
        await install(
          malformedFirst ? 'a' : 'c',
          _manifest(artifact: 'absent.aot'),
        );
        await install('b', _manifest());
        await install(malformedFirst ? 'c' : 'a', {
          ..._manifest(),
          'components': <String, Object?>{},
        });
        await install('unrelated', _manifest(id: 'org.example.unrelated'));
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(
          catalog.installations.single.metadata.id.value,
          'org.example.unrelated',
        );
        final conflicts = catalog.issues.where(
          (issue) => issue.message.contains('Duplicate PluginId'),
        );
        expect(conflicts, hasLength(3));
        expect(
          conflicts.map((issue) => issue.pluginId),
          everyElement(PluginId('org.example.plugin')),
        );
        expect(conflicts.map((issue) => issue.component), everyElement(isNull));
        expect(catalog.issues, hasLength(4));
      },
    );
  }

  test(
    'valid identity in otherwise invalid metadata still conflicts',
    () async {
      final invalid = _manifest();
      (invalid['metadata']! as Map<String, Object?>).remove('version');
      await install('invalid', invalid);
      await install('valid', _manifest());
      final catalog = await PreparedPluginCatalog.discover(root.path);
      expect(catalog.installations, isEmpty);
      expect(
        catalog.issues.where(
          (issue) => issue.message.contains('Duplicate PluginId'),
        ),
        hasLength(2),
      );
    },
  );

  for (final malformedFirst in [false, true]) {
    for (final entry in <String, Map<String, Object?>>{
      'version': {..._manifest(), 'manifestVersion': 2},
      'envelope': {..._manifest(), 'unknown': true},
      'components': _manifest(components: {'unknown': true}),
      'frontend': _manifest(
        components: {
          'frontend': _frontend(
            presentations: [
              {'role': 'unknown'},
            ],
          ),
        },
      ),
    }.entries) {
      test(
        'readable identity conflicts with invalid ${entry.key}, first=$malformedFirst',
        () async {
          await install(malformedFirst ? 'a' : 'z', entry.value);
          await install(
            malformedFirst ? 'z' : 'a',
            _manifest(
              components: {
                'frontend': _frontend(presentations: [_session]),
              },
            ),
          );
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.installations, isEmpty);
          expect(catalog.issues, hasLength(3));
          expect(
            catalog.issues.first.component,
            entry.key == 'frontend' ? PreparedPluginComponent.frontend : isNull,
          );
          final conflicts = catalog.issues.skip(1);
          expect(
            conflicts.map((issue) => issue.component),
            everyElement(isNull),
          );
          expect(
            conflicts.map((issue) => issue.message),
            everyElement(contains('Duplicate PluginId')),
          );
          expect(conflicts.map((issue) => issue.installationDirectory.uri), [
            root.uri.resolve('a/'),
            root.uri.resolve('z/'),
          ]);
        },
      );
    }
  }

  group(
    'symlink confinement',
    () {
      test(
        'rejects artifact and ancestor escapes, even to prefix sibling',
        () async {
          final direct = await install(
            'direct',
            _manifest(
              id: 'org.example.direct',
              components: {
                'backend': {'artifact': 'backend.aot'},
                'frontend': _frontend(artifact: 'backend.aot'),
              },
            ),
          );
          final sibling = await Directory.fromUri(
            root.uri.resolve('direct-outside/'),
          ).create();
          final outside = await File.fromUri(
            sibling.uri.resolve('backend.aot'),
          ).writeAsString('outside');
          await File.fromUri(direct.uri.resolve('backend.aot')).delete();
          await Link.fromUri(
            direct.uri.resolve('backend.aot'),
          ).create(outside.path);
          final ancestor = await install(
            'ancestor',
            _manifest(
              id: 'org.example.ancestor',
              components: {
                'backend': {'artifact': 'linked/backend.aot'},
                'frontend': _frontend(artifact: 'linked/backend.aot'),
              },
            ),
          );
          await Link.fromUri(
            ancestor.uri.resolve('linked'),
          ).create(sibling.path);
          // The sibling is outside the installation, but deliberately shares its prefix.
          final catalog = await PreparedPluginCatalog.discover(root.path);
          expect(catalog.installations, hasLength(2));
          expect(
            catalog.installations.map((item) => item.backendArtifactUri),
            everyElement(isNull),
          );
          expect(
            catalog.installations.map((item) => item.frontend),
            everyElement(isNull),
          );
          expect(catalog.issues.take(4).map((issue) => issue.component), [
            PreparedPluginComponent.backend,
            PreparedPluginComponent.frontend,
            PreparedPluginComponent.backend,
            PreparedPluginComponent.frontend,
          ]);
          expect(
            catalog.issues.where(
              (issue) => issue.message.contains('outside the installation'),
            ),
            hasLength(4),
          );
        },
      );

      test('accepts an artifact link confined to its installation', () async {
        final directory = await install(
          'inside',
          _manifest(
            components: {
              'backend': {'artifact': 'linked.aot'},
              'frontend': _frontend(artifact: 'linked.aot'),
            },
          ),
        );
        await Link.fromUri(
          directory.uri.resolve('linked.aot'),
        ).create('backend.aot');
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.issues, isEmpty);
        expect(
          catalog.installations.single.backendArtifactUri,
          directory.uri.resolve('backend.aot'),
        );
        expect(
          catalog.installations.single.frontend!.artifactUri,
          directory.uri.resolve('backend.aot'),
        );
      });

      test(
        'allows a symlinked root and resolves canonical artifact URIs',
        () async {
          final directory = await install(
            'plugin',
            _manifest(
              components: {
                'backend': {'artifact': 'backend.aot'},
                'frontend': _frontend(),
              },
            ),
          );
          final linkedRoot = await Link.fromUri(
            temporary.uri.resolve('root-link'),
          ).create(root.path);
          final catalog = await PreparedPluginCatalog.discover(linkedRoot.path);
          expect(catalog.issues, isEmpty);
          expect(
            catalog.installations.single.installationDirectory.uri,
            Directory('${linkedRoot.path}/plugin').uri,
          );
          expect(
            catalog.installations.single.backendArtifactUri,
            directory.uri.resolve('backend.aot'),
          );
          expect(
            catalog.installations.single.frontend!.artifactUri,
            directory.uri.resolve('frontend.evc'),
          );
        },
      );

      test('rejects manifest escape and symlinked installation', () async {
        final outside = await File.fromUri(
          temporary.uri.resolve('manifest.json'),
        ).writeAsString(jsonEncode(_manifest()));
        final directory = await install('manifest-link', _manifest());
        final manifestUri = directory.uri.resolve(
          'adele_plugin.installation.json',
        );
        await File.fromUri(manifestUri).delete();
        await Link.fromUri(manifestUri).create(outside.path);
        await Link.fromUri(
          root.uri.resolve('directory-link'),
        ).create(temporary.path);
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations, isEmpty);
        expect(catalog.issues, hasLength(2));
      });

      test('rejects dangling artifact link', () async {
        final directory = await install(
          'dangling',
          _manifest(
            components: {
              'backend': {'artifact': 'linked.aot'},
              'frontend': _frontend(artifact: 'linked.aot'),
            },
          ),
        );
        await Link.fromUri(
          directory.uri.resolve('linked.aot'),
        ).create('missing.aot');
        final catalog = await PreparedPluginCatalog.discover(root.path);
        expect(catalog.installations.single.backendArtifactUri, isNull);
        expect(catalog.installations.single.frontend, isNull);
        expect(catalog.issues.map((issue) => issue.component), [
          PreparedPluginComponent.backend,
          PreparedPluginComponent.frontend,
        ]);
      });
    },
    skip: Platform.isWindows ? 'Symlink creation requires privileges.' : false,
  );
}

Map<String, Object?> _manifest({
  String id = 'org.example.plugin',
  Object? artifact = 'backend.aot',
  Map<String, Object?>? components,
}) => {
  'manifestVersion': 1,
  'metadata': <String, Object?>{
    'id': id,
    'version': '0.1.0',
    'displayName': 'Example',
  },
  'components':
      components ??
      {
        'backend': {'artifact': artifact},
      },
};

Map<String, Object?> _frontend({
  Object? artifact = 'frontend.evc',
  Object? presentations = const [],
}) => {'artifact': artifact, 'presentations': presentations};

const _session = {
  'role': 'mainContent',
  'library': 'package:example_frontend/session.dart',
  'extensionId': 'org.example.session',
  'order': 100,
  'initialize': 'initializeSession',
  'entrypoint': 'buildSession',
};

const _consoleAction = {
  'id': 'new-console',
  'label': 'New Console',
  'entrypoint': 'newConsole',
};

const _mainContent = <String, Object?>{
  'role': 'mainContent',
  'extensionId': 'org.example.main-content',
  'order': 200,
  'library': 'package:example_frontend/main_content.dart',
  'initialize': 'initializePanes',
  'entrypoint': 'buildPane',
};

const _mainContentAction = {
  'id': 'open',
  'label': 'Open',
  'entrypoint': 'openInput',
};

const _console = {
  'role': 'console',
  'extensionId': 'org.example.console',
  'library': 'package:example_frontend/console.dart',
  'entrypoint': 'buildConsole',
  'actions': [_consoleAction],
};

const _projectSelector = {
  'kind': 'projectSelector',
  'extensionId': 'org.example.project-selector',
  'projectProviderId': 'org.example.project-provider',
  'displayName': 'Open Project...',
  'library': 'package:example_frontend/project_selector.dart',
  'entrypoint': 'selectProject',
};

const _command = {
  'kind': 'command',
  'extensionId': 'org.example.command-extension',
  'commandId': 'org.example.command',
  'label': 'Run Command',
  'library': 'package:example_frontend/command.dart',
  'entrypoint': 'runCommand',
};

const _sessionCommand = {
  'kind': 'sessionCommand',
  'extensionId': 'org.example.session-command-extension',
  'commandId': 'org.example.session-command',
  'label': 'Run Session Command',
  'library': 'package:example_frontend/command.dart',
  'entrypoint': 'runSessionCommand',
};

const _consoleActionCommand = {
  'kind': 'consoleActionCommand',
  'extensionId': 'org.example.console-command-extension',
  'commandId': 'org.example.new-console',
  'consoleExtensionId': 'org.example.console',
  'actionId': 'new-console',
};

const _mainContentActionCommand = {
  'kind': 'mainContentActionCommand',
  'extensionId': 'org.example.main-content-command-extension',
  'commandId': 'org.example.open',
  'mainContentExtensionId': 'org.example.main-content',
  'actionId': 'open',
};

const _sessionAccessory = <String, Object?>{
  'role': 'sessionAccessory',
  'extensionId': 'org.example.accessory',
  'location': 'execution-configuration',
  'order': -1,
  'library': 'package:example_frontend/accessory.dart',
  'entrypoint': 'buildAccessory',
};

const _sessionContentInspection = {
  'role': 'sessionContentInspection',
  'extensionId': 'org.example.session-content-inspection',
  'contentKind': 'org.example.review-comments',
  'library': 'package:example_frontend/inspection.dart',
  'entrypoint': 'buildInspection',
};

const _toolActivity = {
  'role': 'toolActivity',
  'library': 'package:example_frontend/tool.dart',
  'toolId': 'org.example.tool',
  'inspectionExtensionId': 'org.example.tool.inspection',
  'compactExtensionId': 'org.example.tool.compact',
  'inspectionEntrypoint': 'buildToolInspection',
  'compactEntrypoint': 'buildToolCompact',
};

const _modelNativeActivity = {
  'role': 'modelNativeActivity',
  'library': 'package:openai_frontend/openai_frontend.dart',
  'presentationKind': 'openai.responses.reasoning-summary.v1',
  'inspectionExtensionId': 'dev.adele.openai.reasoning-summary.inspection',
  'compactExtensionId': 'dev.adele.openai.reasoning-summary.compact',
  'inspectionEntrypoint': 'buildOpenAiReasoningInspection',
  'compactEntrypoint': 'buildOpenAiReasoningCompact',
};
