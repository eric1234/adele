import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_orchestration.dart';
import 'package:adele_orchestration/remote_run_model_preference.dart';
import 'package:adele_orchestration/remote_tool_authorization.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../tools/backend_artifacts.dart';

void main() {
  group('expected backend participation', () {
    const ownerId = 'dev.adele.test.policy-owner';
    const independentId = 'dev.adele.test.independent';
    const policyId = 'dev.adele.test.authorization';
    const settingId = '$ownerId.enabled';
    const declarations = {
      'authorizationPolicies': [
        {'extensionId': policyId},
      ],
    };
    final advertisement = <String, Object?>{
      'extensionExposures': [
        {
          'extensionPointId': toolAuthorizationPolicies.value,
          'extensionId': policyId,
          'serviceId': remoteToolAuthorizationPolicyServiceId,
          'configurationContext': 'policy-configuration',
          'metadata': {'routeId': 'policy-route'},
        },
      ],
    };
    late Directory directory;
    late Directory root;
    late File script;
    late CapabilityRegistry capabilities;
    late ExtensionRegistry extensions;
    late ApplicationPluginBootstrap bootstrap;
    late List<String> installedIds;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp(
        'adele-expected-authorization-',
      );
      addTearDown(() => directory.delete(recursive: true));
      root = await Directory('${directory.path}/installations').create();
      script = await File(
        '${directory.path}/host.dart',
      ).writeAsString(_exactHostScript);
      capabilities = CapabilityRegistry();
      extensions = ExtensionRegistry();
      bootstrap = ApplicationPluginBootstrap(
        capabilities,
        extensions,
        loadSettings: (catalog) async =>
            PreparedSettingsSnapshot.resolve(catalog),
      );
      addTearDown(bootstrap.close);
      installedIds = [];
    });

    Future<void> install(
      String id, {
      Map<String, Object?> declarations = const {},
      bool artifactExists = true,
    }) async {
      final installed = await Directory('${root.path}/$id').create();
      if (artifactExists) {
        await File('${installed.path}/backend.aot').writeAsString('fixture');
      }
      await File(
        '${installed.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {'id': id, 'version': '1', 'displayName': id},
          ...declarations,
          'components': {
            'backend': {'artifact': 'backend.aot'},
          },
        }),
      );
      installedIds.add(id);
    }

    Future<void> installConditional({bool artifactExists = true}) async {
      await install(
        ownerId,
        artifactExists: artifactExists,
        declarations: {
          'settingsSchema': 'settings.schema.json',
          'authorizationPolicies': [
            {'extensionId': policyId, 'enabledSettingId': settingId},
          ],
        },
      );
      await File('${root.path}/$ownerId/settings.schema.json').writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'definitions': [
            {
              'id': settingId,
              'type': 'boolean',
              'default': true,
              'label': 'Participate',
              'category': 'Tests',
              'section': 'Policies',
            },
          ],
        }),
      );
    }

    Future<void> start({
      Map<String, Map<String, Object?>> advertisements = const {},
      bool failHost = false,
    }) => bootstrap.start(
      installationRoot: root.path,
      dartaotruntimeExecutable: failHost
          ? '${directory.path}/missing-runtime'
          : '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
      hostArtifactPath: script.path,
      startupArguments: {
        for (final id in installedIds)
          id: [jsonEncode(advertisements[id] ?? const <String, Object?>{})],
      },
    );

    const preferenceId = 'dev.adele.test.model-preference';
    const preferenceDeclaration = {
      'runModelPreferenceSource': {'extensionId': preferenceId},
    };
    final preferenceExposure = <String, Object?>{
      'extensionPointId': runModelPreferencesExtensionPoint.value,
      'extensionId': preferenceId,
      'serviceId': remoteRunModelPreferenceServiceId,
      'configurationContext': 'preference-configuration',
      'metadata': <String, Object?>{},
    };
    final unavailablePreference = throwsA(
      isA<RunModelPreferenceFailure>().having(
        (error) => error.kind,
        'failure kind',
        RunModelPreferenceFailureKind.unavailable,
      ),
    );

    for (final invalid in [
      {'serviceId': 'otherService'},
      {
        'metadata': {'routeId': 'not-permitted'},
      },
    ]) {
      test(
        'a rejected preference ${invalid.keys.single} remains expected',
        () async {
          await install(ownerId);
          await start(
            advertisements: {
              ownerId: {
                'extensionExposures': [
                  {...preferenceExposure, ...invalid},
                ],
              },
            },
          );
          final owner = bootstrap.backends.single;
          expect(owner.failure, isA<ExtensionContractException>());
          expect(owner.state, InstalledBackendState.failed);
          final bindings = extensions.discover(
            runModelPreferencesExtensionPoint,
          );
          expect(bindings, isEmpty);
          expect(
            () => bootstrap.captureExpectedRunModelPreferences(bindings),
            unavailablePreference,
          );
        },
      );
    }

    test(
      'declared preference requires its exact origin; retirement is not absence',
      () async {
        await install(ownerId, declarations: preferenceDeclaration);
        await start(
          advertisements: {
            ownerId: {
              'extensionExposures': [preferenceExposure],
            },
          },
        );
        final owner = bootstrap.backends.single;
        final bindings = extensions.discover(runModelPreferencesExtensionPoint);
        final binding = bindings.single;
        final validate = bootstrap.captureExpectedRunModelPreferences(bindings);
        expect(validate, returnsNormally);
        expect(
          () => bootstrap.captureExpectedRunModelPreferences([]),
          unavailablePreference,
        );

        // Same stable ID (even same value) is not the owner's registration.
        final otherRegistry = ExtensionRegistry();
        final other = otherRegistry.register(
          point: runModelPreferencesExtensionPoint,
          id: binding.id,
          value: binding.value,
        );
        addTearDown(other.close);
        final foreign = otherRegistry.discover(
          runModelPreferencesExtensionPoint,
        );
        expect(
          () => bootstrap.captureExpectedRunModelPreferences(foreign),
          unavailablePreference,
        );

        // This host fixture returns a structurally invalid response for every
        // service method. Malformed data cannot become a null preference.
        await expectLater(
          binding.value.captureRun(
            Session(
              id: SessionId('session'),
              taskId: TaskId('task'),
              strategyId: OrchestrationStrategyId('dev.adele.test.strategy'),
            ),
            RunId('run'),
          ),
          throwsA(
            isA<RunModelPreferenceFailure>().having(
              (error) => error.kind,
              'failure kind',
              RunModelPreferenceFailureKind.malformed,
            ),
          ),
        );
        final retired = Completer<void>();
        owner.onRetire(retired.complete);
        await owner.connection!.close();
        await retired.future;
        expect(extensions.discover(runModelPreferencesExtensionPoint), isEmpty);
        expect(validate, throwsStateError);
        expect(
          () => bootstrap.captureExpectedRunModelPreferences([]),
          unavailablePreference,
        );
        expect(
          () => bootstrap.captureExpectedRunModelPreferences(foreign),
          unavailablePreference,
        );
      },
    );

    test(
      'unrelated backend failure creates no preference expectation',
      () async {
        await install(ownerId);
        await start(
          advertisements: {
            ownerId: {'startupFailure': true},
          },
        );
        expect(bootstrap.backends.single.state, InstalledBackendState.failed);
        expect(
          bootstrap.captureExpectedRunModelPreferences([]),
          returnsNormally,
        );
      },
    );

    for (final fault in [
      'failed startup',
      'missing artifact',
      'missing advertisement',
      'wrong ID',
      'foreign owner',
      'malformed declaration',
      'duplicate declaration',
    ]) {
      test('declared preference fails closed on $fault', () async {
        await install(
          ownerId,
          declarations: fault == 'malformed declaration'
              ? const {'runModelPreferenceSource': null}
              : preferenceDeclaration,
          artifactExists: fault != 'missing artifact',
        );
        await install(
          independentId,
          declarations: fault == 'duplicate declaration'
              ? preferenceDeclaration
              : const {},
        );
        await start(
          advertisements: {
            if (fault == 'failed startup') ownerId: {'startupFailure': true},
            if (fault == 'wrong ID')
              ownerId: {
                'extensionExposures': [
                  {...preferenceExposure, 'extensionId': '$preferenceId.other'},
                ],
              },
            if (fault == 'foreign owner' || fault == 'duplicate declaration')
              independentId: {
                'extensionExposures': [preferenceExposure],
              },
          },
        );
        final bindings = extensions.discover(runModelPreferencesExtensionPoint);
        if (fault == 'foreign owner') {
          expect(bindings.single.id.value, preferenceId);
        }
        expect(
          () => bootstrap.captureExpectedRunModelPreferences(bindings),
          unavailablePreference,
        );
        expect(bootstrap.state, ApplicationPluginState.ready);
      });
    }

    for (final failure in ['shared host', 'backend startup']) {
      test('are captured immutably before $failure failure', () async {
        await install(ownerId, declarations: declarations);
        await install(independentId);
        Map<PreparedPluginInstallation, List<ExtensionId>>? beforeFailure;
        final subscription = bootstrap.changes.listen((state) {
          if (state == ApplicationPluginState.starting &&
              bootstrap.catalog != null &&
              bootstrap.failure == null &&
              bootstrap.backends.every(
                (backend) => backend.connection == null,
              )) {
            beforeFailure ??= bootstrap.expectedToolAuthorizationPolicies;
          }
        });
        addTearDown(subscription.cancel);
        if (failure == 'shared host') {
          await expectLater(
            start(failHost: true),
            throwsA(isA<ProcessException>()),
          );
          expect(bootstrap.state, ApplicationPluginState.failed);
        } else {
          await start(
            advertisements: {
              ownerId: {'startupFailure': true},
            },
          );
          expect(bootstrap.state, ApplicationPluginState.ready);
          final independent = bootstrap.backends.singleWhere(
            (backend) =>
                backend.installation.metadata.id.value == independentId,
          );
          expect(independent.state, InstalledBackendState.active);
          expect(
            await independent.connection!.request('settings', {}),
            isEmpty,
          );
        }
        final installation = bootstrap.catalog!.installations.singleWhere(
          (installation) => installation.metadata.id.value == ownerId,
        );
        final expected = bootstrap.expectedToolAuthorizationPolicies;
        expect(beforeFailure, same(expected));
        expect(expected, {
          installation: [ExtensionId(policyId)],
        });
        expect(() => expected.clear(), throwsUnsupportedError);
        expect(() => expected[installation]!.clear(), throwsUnsupportedError);
        expect(
          bootstrap.backends
              .singleWhere(
                (backend) => identical(backend.installation, installation),
              )
              .state,
          InstalledBackendState.failed,
        );
        expect(extensions.discover(toolAuthorizationPolicies), isEmpty);
        expect(
          () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
          throwsStateError,
        );
      });
    }

    test(
      'capture retains the exact installation and backend generation',
      () async {
        await install(ownerId, declarations: declarations);
        await start(advertisements: {ownerId: advertisement});
        final installation = bootstrap.catalog!.installations.single;
        final backend = bootstrap.backendForInstallation(installation)!;
        final bindings = extensions.discover(toolAuthorizationPolicies);
        final origin = backend.extensionOrigin(bindings.single)!;
        expect(origin.connection, same(backend.connection));
        expect(origin.exposure.configurationContext, 'policy-configuration');
        expect(
          backend.extensionOrigin(
            extensions.discover(toolAuthorizationPolicies).single,
          ),
          same(origin),
        );
        final copy = PreparedPluginInstallation(
          metadata: installation.metadata,
          installationDirectory: installation.installationDirectory,
          backendArtifactUri: installation.backendArtifactUri,
          authorizationPolicies: installation.authorizationPolicies,
        );
        expect(bootstrap.backendForInstallation(copy), isNull);
        expect(bootstrap.expectedToolAuthorizationPolicies[copy], isNull);
        expect(
          () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
          throwsStateError,
          reason:
              'Only bindings captured by this request may satisfy expectations.',
        );
        final captured = [...bindings];
        final validate = bootstrap.captureExpectedToolAuthorizationPolicies(
          captured,
        );
        captured.clear();
        expect(validate, returnsNormally);

        final retired = Completer<void>();
        backend.onRetire(retired.complete);
        await backend.connection!.close();
        await retired.future;
        expect(validate, throwsStateError);
        final replacement = await bootstrap.host!.startPlugin(
          pluginId: ownerId,
          artifactUri: installation.backendArtifactUri!,
          arguments: [jsonEncode(advertisement)],
        );
        final activation = await PluginBackendActivation.registerAdvertised(
          connection: replacement,
          capabilities: capabilities,
          extensions: extensions,
          adapters: createRemoteExtensionAdapters(),
        );
        addTearDown(activation.close);
        final replacementBinding = extensions
            .discover(toolAuthorizationPolicies)
            .single;
        expect(replacementBinding.id, bindings.single.id);
        expect(
          activation.extensionOrigin(replacementBinding)!.connection,
          same(replacement),
        );
        expect(validate, throwsStateError);
        expect(
          () => bootstrap.captureExpectedToolAuthorizationPolicies([
            replacementBinding,
          ]),
          throwsStateError,
        );
      },
    );

    for (final source in ['missing', 'foreign backend', 'native']) {
      test('$source advertisement cannot satisfy the expected owner', () async {
        await install(ownerId, declarations: declarations);
        await install(independentId);
        await start(
          advertisements: {
            if (source == 'foreign backend') independentId: advertisement,
          },
        );
        if (source == 'native') {
          final registration = extensions.register(
            point: toolAuthorizationPolicies,
            id: ExtensionId(policyId),
            value: ToolAuthorizationPolicyContribution(
              evaluate: (_) => ToolAuthorizationDecision.allow,
            ),
          );
          addTearDown(registration.close);
        }
        final owner = bootstrap.backends.singleWhere(
          (backend) => backend.installation.metadata.id.value == ownerId,
        );
        final independent = bootstrap.backends.singleWhere(
          (backend) => backend.installation.metadata.id.value == independentId,
        );
        expect(owner.state, InstalledBackendState.active);
        expect(independent.state, InstalledBackendState.active);
        final bindings = extensions.discover(toolAuthorizationPolicies);
        if (source == 'missing') {
          expect(bindings, isEmpty);
        } else {
          expect(bindings.single.id, ExtensionId(policyId));
          expect(owner.extensionOrigin(bindings.single), isNull);
          if (source == 'foreign backend') {
            expect(
              independent.extensionOrigin(bindings.single)!.connection,
              same(independent.connection),
            );
          }
        }
        expect(
          () => bootstrap.captureExpectedToolAuthorizationPolicies(bindings),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains(
                source == 'missing' ? 'missing' : 'another installation',
              ),
            ),
          ),
        );
        expect(await independent.connection!.request('settings', {}), isEmpty);
      });
    }

    test('an unstarted host is not a resolved empty catalog', () {
      expect(
        () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
        throwsStateError,
      );
    });

    for (final kind in ['omitted', 'empty']) {
      test('$kind expectations return a no-op validator', () async {
        await install(
          independentId,
          declarations: {
            if (kind == 'empty') 'authorizationPolicies': <Object?>[],
          },
        );
        await start();
        final registration = extensions.register(
          point: toolAuthorizationPolicies,
          id: ExtensionId(policyId),
          value: ToolAuthorizationPolicyContribution(
            evaluate: (_) => ToolAuthorizationDecision.allow,
          ),
        );
        addTearDown(registration.close);
        expect(bootstrap.expectedToolAuthorizationPolicies, isEmpty);
        final validateEmpty = bootstrap
            .captureExpectedToolAuthorizationPolicies([]);
        final validateNative = bootstrap
            .captureExpectedToolAuthorizationPolicies(
              extensions.discover(toolAuthorizationPolicies),
            );
        expect(validateEmpty, returnsNormally);
        expect(validateNative, returnsNormally);
        await registration.close();
        await bootstrap.close();
        expect(validateEmpty, returnsNormally);
        expect(validateNative, returnsNormally);
      });
    }

    for (final mode in ['invalid override', 'unreadable', 'invalid schema']) {
      test(
        '$mode fails authorization with an installation diagnostic',
        () async {
          await installConditional();
          await install(independentId);
          if (mode == 'invalid schema') {
            await File(
              '${root.path}/$ownerId/settings.schema.json',
            ).writeAsString('{');
          }
          bootstrap.configureSettingsLoader((catalog) async {
            if (mode == 'unreadable') throw const FileSystemException();
            return PreparedSettingsSnapshot.resolve(
              catalog,
              globalOverrides: {SettingId(settingId): 'false'},
            );
          });
          await start();
          expect(
            bootstrap.catalog!.installations
                .singleWhere((i) => i.metadata.id.value == ownerId)
                .authorizationPolicies,
            [ExtensionId(policyId)],
          );
          expect(
            bootstrap.backends
                .singleWhere(
                  (b) => b.installation.metadata.id.value == independentId,
                )
                .state,
            InstalledBackendState.active,
          );
          expect(
            () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'owner',
                contains(ownerId),
              ),
            ),
          );
        },
      );
    }

    for (final mode in [
      'ready',
      'failed backend',
      'missing artifact',
      'disagreement',
      'failed host',
    ]) {
      test('disabled policy is not required: $mode', () async {
        await installConditional(artifactExists: mode != 'missing artifact');
        final entered = Completer<void>();
        final release = Completer<void>();
        bootstrap.configureSettingsLoader((catalog) async {
          entered.complete();
          await release.future;
          return PreparedSettingsSnapshot.resolve(
            catalog,
            globalOverrides: {SettingId(settingId): false},
          );
        });
        final starting = start(
          failHost: mode == 'failed host',
          advertisements: {
            if (mode == 'failed backend') ownerId: {'startupFailure': true},
            if (mode == 'disagreement') ownerId: advertisement,
          },
        );
        await entered.future;
        try {
          expect(
            () => bootstrap.expectedToolAuthorizationPolicies,
            throwsStateError,
          );
          expect(
            () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
            throwsStateError,
          );
        } finally {
          release.complete();
        }
        if (mode == 'failed host') {
          await expectLater(starting, throwsA(isA<ProcessException>()));
        } else {
          await starting;
        }
        expect(bootstrap.catalog!.installations.single.authorizationPolicies, [
          ExtensionId(policyId),
        ]);
        expect(bootstrap.expectedToolAuthorizationPolicies, isEmpty);
        if (mode == 'disagreement') {
          expect(bootstrap.backends.single.state, InstalledBackendState.failed);
          expect(
            bootstrap.backends.single.failure.toString(),
            contains('advertised disabled'),
          );
        }
        if (mode == 'ready') {
          expect(
            await bootstrap.backends.single.connection!.request('settings', {}),
            {settingId: false},
          );
        }
        expect(extensions.discover(toolAuthorizationPolicies), isEmpty);
        expect(
          bootstrap.captureExpectedToolAuthorizationPolicies([]),
          returnsNormally,
        );
      });
    }

    for (final malformed in ['null', 'invalid ID']) {
      test(
        '$malformed declaration fails capture without disabling independent backend',
        () async {
          await install(
            ownerId,
            declarations: {
              'authorizationPolicies': malformed == 'null'
                  ? null
                  : [
                      {'extensionId': 'not a valid extension ID'},
                    ],
            },
          );
          await install(independentId);
          await start();
          expect(bootstrap.state, ApplicationPluginState.ready);
          expect(
            bootstrap.catalog!.issues.any(
              (issue) => issue.isAuthorizationPolicyIssue,
            ),
            isTrue,
          );
          expect(extensions.discover(toolAuthorizationPolicies), isEmpty);
          expect(
            () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
            throwsStateError,
          );
          final independent = bootstrap.backends.singleWhere(
            (backend) =>
                backend.installation.metadata.id.value == independentId,
          );
          expect(independent.state, InstalledBackendState.active);
          expect(
            await independent.connection!.request('settings', {}),
            isEmpty,
          );
        },
      );
    }

    test(
      'missing artifact retains expectations instead of becoming an empty allowance',
      () async {
        await install(
          ownerId,
          declarations: declarations,
          artifactExists: false,
        );
        await install(independentId);
        await start();
        final installation = bootstrap.catalog!.installations.singleWhere(
          (installation) => installation.metadata.id.value == ownerId,
        );
        expect(installation.backendArtifactUri, isNull);
        expect(bootstrap.backendForInstallation(installation), isNull);
        expect(bootstrap.expectedToolAuthorizationPolicies, {
          installation: [ExtensionId(policyId)],
        });
        expect(
          () => bootstrap.captureExpectedToolAuthorizationPolicies([]),
          throwsStateError,
        );
        expect(
          bootstrap.backends.single.installation.metadata.id.value,
          independentId,
        );
        expect(bootstrap.backends.single.state, InstalledBackendState.active);
        expect(
          await bootstrap.backends.single.connection!.request('settings', {}),
          isEmpty,
        );
      },
    );
  });

  test(
    'declaration-only installations start no backend host or record consumer',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'declaration-only-',
      );
      addTearDown(() => directory.delete(recursive: true));
      // Publish only the schemas, omitting both plugins' optional components.
      await publishStockPluginInstallation(
        repositoryRoot: Directory.current.parent,
        installationDirectory: Directory(
          '${directory.path}/agent-configuration',
        ),
        pluginId: 'dev.adele.plugin.agent-configuration',
        displayName: 'Agent Configuration',
      );
      await publishStockPluginInstallation(
        repositoryRoot: Directory.current.parent,
        installationDirectory: Directory(
          '${directory.path}/model-configuration',
        ),
        pluginId: 'dev.adele.plugin.model-configuration',
        displayName: 'Model Configuration',
      );
      final bootstrap = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
        loadSettings: (catalog) async =>
            PreparedSettingsSnapshot.resolve(catalog),
        loadRecords: (_, _) async =>
            throw StateError('Unexpected startup record read'),
      );
      addTearDown(bootstrap.close);
      await bootstrap.start(
        installationRoot: directory.path,
        dartaotruntimeExecutable: '${directory.path}/no-runtime',
        hostArtifactPath: '${directory.path}/no-host.aot',
        startupArguments: {},
      );
      expect(bootstrap.state, ApplicationPluginState.ready);
      expect(bootstrap.failure, isNull);
      expect(bootstrap.backends, isEmpty);
      expect(bootstrap.maxModelInvocations, 80);
      final catalog = bootstrap.catalog!;
      expect(catalog.issues.single.isRunModelPreferenceSourceIssue, isTrue);
      expect(
        () => bootstrap.captureExpectedRunModelPreferences([]),
        throwsA(isA<RunModelPreferenceFailure>()),
      );
      for (final installation in catalog.installations) {
        expect(installation.backendArtifactUri, isNull);
        expect(installation.frontend, isNull);
        expect(bootstrap.backendForInstallation(installation), isNull);
      }
      expect(bootstrap.expectedToolAuthorizationPolicies, isEmpty);
      expect(catalog.records.collections.map((id) => id.value), [
        'agents',
        'model-presets',
      ]);
    },
  );

  for (final mode in [
    'valid',
    'invalid',
    'invalid-core',
    'load-failure',
    'closing',
  ]) {
    test('backend settings are exact-owner startup values: $mode', () async {
      final directory = await Directory.systemTemp.createTemp(
        'backend-settings-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final root = await Directory('${directory.path}/installations').create();
      const owner = 'dev.example.owner';
      const nested = '$owner.child';
      const empty = 'dev.example.empty';
      for (final id in [owner, nested, empty]) {
        final installed = await Directory('${root.path}/$id').create();
        await File('${installed.path}/backend.aot').writeAsString('fixture');
        if (id != empty) {
          await File('${installed.path}/settings.schema.json').writeAsString(
            jsonEncode({
              'schemaVersion': 1,
              'definitions': [
                {
                  'id': '$id.count',
                  'type': 'integer',
                  'default': 40,
                  'minimum': 1,
                  'label': 'Count',
                  'category': 'Tests',
                  'section': 'Execution',
                },
              ],
            }),
          );
        }
        await File(
          '${installed.path}/adele_plugin.installation.json',
        ).writeAsString(
          jsonEncode({
            'manifestVersion': 1,
            'metadata': {'id': id, 'version': '1', 'displayName': id},
            if (id != empty) 'settingsSchema': 'settings.schema.json',
            'components': {
              'backend': {'artifact': 'backend.aot'},
            },
          }),
        );
      }
      final script = await File(
        '${directory.path}/host.dart',
      ).writeAsString(_exactHostScript);
      var loads = 0;
      final entered = Completer<void>();
      final release = Completer<void>();
      final overrides = <SettingId, Object?>{
        coreMaxModelInvocationsSetting.id: mode == 'invalid-core' ? -1 : 5,
        SettingId('$owner.count'): mode == 'invalid' ? 0 : 80,
        SettingId('$nested.count'): 3,
      };
      final failure = StateError('Configuration file is unreadable.');
      final bootstrap = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
        loadSettings: (catalog) async {
          loads++;
          entered.complete();
          if (mode == 'closing') await release.future;
          if (mode == 'load-failure') throw failure;
          return PreparedSettingsSnapshot.resolve(
            catalog,
            globalOverrides: overrides,
          );
        },
      );
      addTearDown(bootstrap.close);
      final started = bootstrap.start(
        installationRoot: root.path,
        dartaotruntimeExecutable:
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart',
        hostArtifactPath: script.path,
        startupArguments: {
          for (final id in [owner, nested, empty]) id: ['{}'],
        },
      );
      await entered.future;
      if (mode == 'closing') {
        final closing = bootstrap.close();
        release.complete();
        await started;
        await closing;
        expect(
          bootstrap.backends.every((entry) => entry.connection == null),
          isTrue,
        );
        expect(loads, 1);
        return;
      }
      await started;
      expect(bootstrap.state, ApplicationPluginState.ready);
      expect(loads, 1);
      expect(
        bootstrap.maxModelInvocations,
        mode == 'load-failure' || mode == 'invalid-core' ? isNull : 5,
      );
      final catalog = bootstrap.catalog!;
      final captured = await bootstrap.settingsForCatalog(catalog);
      overrides[SettingId('$owner.count')] = 1;
      expect(await bootstrap.settingsForCatalog(catalog), same(captured));
      expect(loads, 1);
      expect(
        () => bootstrap.configureSettingsLoader((_) async => captured),
        throwsStateError,
      );
      final otherCatalog = await PreparedPluginCatalog.discover(root.path);
      expect(
        () => bootstrap.settingsForCatalog(otherCatalog),
        throwsStateError,
      );
      for (final backend in bootstrap.backends) {
        final id = backend.installation.metadata.id.value;
        final failed =
            id != empty &&
            (mode == 'load-failure' || (mode == 'invalid' && id == owner));
        if (failed) {
          expect(backend.state, InstalledBackendState.failed);
          expect(backend.connection, isNull);
          if (mode == 'invalid') {
            expect(
              backend.failure,
              isA<InvalidSettingOverride>().having(
                (error) => error.id,
                'setting ID',
                SettingId('$owner.count'),
              ),
            );
          } else {
            expect(backend.failure, same(failure));
          }
        } else {
          expect(backend.state, InstalledBackendState.active);
          expect(
            await backend.connection!.request('settings', {}),
            id == empty
                ? <String, Object>{}
                : {'$id.count': id == owner ? 80 : 3},
          );
        }
      }
    });
  }

  test(
    'exact installation, strategy origins and channels never retarget',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adele-exact-bootstrap-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final root = await Directory('${directory.path}/installations').create();
      final installationDirectory = await Directory(
        '${root.path}/plugin',
      ).create();
      final artifact = await File(
        '${installationDirectory.path}/backend.aot',
      ).writeAsString('fixture');
      const pluginId = 'dev.adele.test.exact-backend';
      final authored = PreparedSettingsCredentialPresentation(
        extensionId: ExtensionId('$pluginId.slot'),
        library: 'package:fixture/view.dart',
        entrypoint: 'buildSlot',
        service: 'fixture.account',
        unary: ['read'],
        stream: [],
      );
      await File(
        '${installationDirectory.path}/frontend.evc',
      ).writeAsString('fixture');
      await File('${installationDirectory.path}/records.json').writeAsString(
        jsonEncode({
          'schemaVersion': 1,
          'recordTypes': [
            {
              'id': '$pluginId.account',
              'collection': 'accounts',
              'collectionLabel': 'Accounts',
              'label': 'Account',
              'fields': [
                {
                  'id': 'name',
                  'label': 'Name',
                  'type': 'string',
                  'required': true,
                },
              ],
              'credentialSlots': [
                {
                  'id': 'session',
                  'label': 'Session',
                  'kind': 'managed',
                  'presentation': authored.extensionId.value,
                },
              ],
            },
          ],
        }),
      );
      await File(
        '${installationDirectory.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': pluginId,
            'version': 'test',
            'displayName': 'Exact Backend',
          },
          'recordsSchema': 'records.json',
          'components': {
            'backend': {'artifact': 'backend.aot'},
            'frontend': {
              'artifact': 'frontend.evc',
              'presentations': [authored.toJson()],
            },
          },
        }),
      );
      final script = await File(
        '${directory.path}/host.dart',
      ).writeAsString(_exactHostScript);
      final extensions = ExtensionRegistry();
      final capabilities = CapabilityRegistry();
      final bootstrap = ApplicationPluginBootstrap(capabilities, extensions);
      addTearDown(bootstrap.close);
      final exposures = <Map<String, Object?>>[
        for (final name in ['a', 'b'])
          {
            'extensionPointId': orchestrationStrategyContributions.value,
            'extensionId': 'dev.adele.test.strategy.$name',
            'serviceId': remoteOrchestrationServiceId,
            'configurationContext': 'configured-$name',
            'metadata': {
              'strategyId': 'dev.adele.strategy.$name',
              'routeId': name,
            },
          },
      ];
      final startup = [
        jsonEncode({'extensionExposures': exposures}),
      ];
      final before = (await PreparedPluginCatalog.discover(
        root.path,
      )).installations.single;
      expect(bootstrap.backendForInstallation(before), isNull);
      final started = bootstrap.start(
        installationRoot: root.path,
        dartaotruntimeExecutable:
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
        hostArtifactPath: script.path,
        startupArguments: {pluginId: startup},
      );
      expect(bootstrap.backendForInstallation(before), isNull);
      await started;
      final installation = bootstrap.catalog!.installations.single;
      final backend = bootstrap.backendForInstallation(installation)!;
      expect(bootstrap.backendForInstallation(before), isNull);
      expect(
        bootstrap.backendForInstallation(
          PreparedPluginInstallation(
            metadata: installation.metadata,
            installationDirectory: installation.installationDirectory,
            backendArtifactUri: installation.backendArtifactUri,
          ),
        ),
        isNull,
      );
      final bindings = extensions.discover(orchestrationStrategyContributions);
      final strategyA = bindings.first;
      final originA = backend.strategyOrigin(strategyA)!;
      final originB = backend.strategyOrigin(bindings.last)!;
      expect(originA.connection, same(originB.connection));
      expect(
        backend.strategyOrigin(
          extensions.discover(orchestrationStrategyContributions).first,
        ),
        same(originA),
      );
      var live = true;
      final captured =
          installation.frontend!.presentations.single
              as PreparedSettingsCredentialPresentation;
      OwningBackendChannel openSaved(
        PreparedSettingsCredentialPresentation descriptor,
      ) => backend.openCredentialPresentationChannel(
        descriptor: descriptor,
        recordId: 'work',
        validateSavedRecord: () {},
        validatePresentation: () {
          if (!live) throw StateError('View retired.');
        },
      );
      for (final impostor in [
        authored,
        before.frontend!.presentations.single
            as PreparedSettingsCredentialPresentation,
      ]) {
        expect(impostor.toJson(), captured.toJson());
        expect(() => openSaved(impostor), throwsStateError);
      }
      final saved = openSaved(captured);
      Future<Object?> readSaved() =>
          saved.request('fixture.account', 'fixture.account.read', {
            'record': {'recordId': 'work'},
          });
      expect(await readSaved(), {
        'configurationContext': 'default',
        'serviceId': 'fixture.account',
      });
      final inspection = backend.openPresentationChannel(
        backendServices: ['inspection.read'],
        validatePresentation: () {
          if (!live) throw StateError('View retired.');
        },
      );
      expect(await inspection.request('inspection.read', 'echo', {}), {
        'configurationContext': 'default',
        'serviceId': 'inspection.read',
      });
      await expectLater(
        inspection.request('history', 'echo', {}),
        throwsStateError,
      );
      final channel = backend.openChannel(
        backendServices: ['history'],
        strategyAffinity: PreparedStrategyAffinity.owningBackend,
        strategyBinding: strategyA,
        validatePresentation: () {
          if (!live) throw StateError('View retired.');
        },
      );
      expect(await channel.request('history', 'echo', {}), {
        'configurationContext': 'configured-a',
        'serviceId': 'history',
      });
      final channelB = backend.openChannel(
        backendServices: ['history'],
        strategyAffinity: PreparedStrategyAffinity.owningBackend,
        strategyBinding: bindings.last,
        validatePresentation: () {},
      );
      expect(await channelB.request('history', 'echo', {}), {
        'configurationContext': 'configured-b',
        'serviceId': 'history',
      });
      final foreign = ExtensionRegistry();
      foreign.register(
        point: orchestrationStrategyContributions,
        id: strategyA.id,
        value: strategyA.value,
      );
      final foreignBinding = foreign
          .discover(orchestrationStrategyContributions)
          .single;
      expect(backend.strategyOrigin(foreignBinding), isNull);
      expect(
        () => backend.openChannel(
          backendServices: ['history'],
          strategyAffinity: PreparedStrategyAffinity.owningBackend,
          strategyBinding: foreignBinding,
          validatePresentation: () {},
        ),
        throwsStateError,
      );
      expect(
        () => backend.openChannel(
          backendServices: ['history'],
          strategyAffinity: PreparedStrategyAffinity.owningBackend,
          validatePresentation: () {},
        ),
        throwsStateError,
      );
      final independent = backend.openChannel(
        backendServices: ['history'],
        strategyAffinity: PreparedStrategyAffinity.independent,
        strategyBinding: foreignBinding,
        validatePresentation: () {},
      );
      expect(await independent.request('history', 'echo', {}), {
        'configurationContext': 'default',
        'serviceId': 'history',
      });
      live = false;
      await expectLater(readSaved(), throwsStateError);
      await expectLater(
        inspection.request('inspection.read', 'echo', {}),
        throwsStateError,
      );
      await expectLater(
        channel.request('history', 'echo', {}),
        throwsStateError,
      );
      live = true;
      var retirements = 0;
      var detachedRetirements = 0;
      final retired = Completer<void>();
      backend.onRetire(() {
        retirements++;
        retired.complete();
      });
      final detach = backend.onRetire(() => detachedRetirements++);
      detach();
      await backend.connection!.close();
      await retired.future;
      expect(retirements, 1);
      expect(detachedRetirements, 0);
      expect(() => backend.onRetire(() {}), throwsStateError);
      expect(bootstrap.backendForInstallation(installation), isNull);
      final replacement = await bootstrap.host!.startPlugin(
        pluginId: pluginId,
        artifactUri: artifact.uri,
        arguments: startup,
      );
      final activation = await PluginBackendActivation.registerAdvertised(
        connection: replacement,
        capabilities: capabilities,
        extensions: extensions,
        adapters: createRemoteExtensionAdapters(),
      );
      addTearDown(activation.close);
      final replacementBinding = extensions
          .discover(orchestrationStrategyContributions)
          .first;
      expect(
        activation.extensionOrigin(replacementBinding)!.connection,
        same(replacement),
      );
      expect(originA.validate, throwsA(isA<StaleExtensionBinding>()));
      await expectLater(readSaved(), throwsStateError);
      expect(() => openSaved(captured), throwsStateError);
      await expectLater(
        inspection.request('inspection.read', 'echo', {}),
        throwsStateError,
      );
      await expectLater(
        channel.request('history', 'echo', {}),
        throwsStateError,
      );
      await expectLater(
        independent.request('history', 'echo', {}),
        throwsStateError,
      );
      expect(bootstrap.backendForInstallation(installation), isNull);
      await activation.close();
      expect(
        retirements,
        1,
        reason: 'Replacement cannot retire the old owner again.',
      );
      final closing = bootstrap.close();
      expect(bootstrap.backendForInstallation(installation), isNull);
      await closing;
    },
  );

  test(
    'termination notifies despite observer failure and close reports retained failure',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'adele-termination-bootstrap-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final root = await Directory('${directory.path}/installations').create();
      final installation = await Directory('${root.path}/plugin').create();
      await File('${installation.path}/backend.aot').writeAsString('fixture');
      const pluginId = 'dev.adele.test.termination-backend';
      await File(
        '${installation.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': pluginId,
            'version': 'test',
            'displayName': 'Termination Backend',
          },
          'components': {
            'backend': {'artifact': 'backend.aot'},
          },
        }),
      );
      final script = await File(
        '${directory.path}/host.dart',
      ).writeAsString(_exactHostScript);
      final capabilities = CapabilityRegistry();
      final extensions = ExtensionRegistry();
      final bootstrap = ApplicationPluginBootstrap(capabilities, extensions);
      addTearDown(() async {
        if (bootstrap.state != ApplicationPluginState.closed) {
          await bootstrap.close();
        }
      });
      final capability = CapabilityKey(
        id: CapabilityId('dev.adele.test.capability'),
        majorVersion: 1,
      );
      await bootstrap.start(
        installationRoot: root.path,
        dartaotruntimeExecutable:
            '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
        hostArtifactPath: script.path,
        startupArguments: {
          pluginId: [
            jsonEncode({
              'capabilityExposures': [
                {
                  'providerId': 'dev.adele.test.provider',
                  'capabilityId': capability.id.value,
                  'capabilityMajorVersion': capability.majorVersion,
                  'serviceId': 'testService',
                  'displayName': 'Test',
                  'configurationContext': 'default',
                },
              ],
              'extensionExposures': [
                {
                  'extensionPointId': orchestrationStrategyContributions.value,
                  'extensionId': 'dev.adele.test.strategy',
                  'serviceId': remoteOrchestrationServiceId,
                  'configurationContext': 'default',
                  'metadata': {
                    'strategyId': 'dev.adele.strategy.test',
                    'routeId': 'test',
                  },
                },
              ],
            }),
          ],
        },
      );
      final backend = bootstrap.backends.single;
      final connection = backend.connection!;
      final binding = extensions
          .discover(orchestrationStrategyContributions)
          .single;
      final provider = capabilities.resolve(capability);
      final observerFailure = StateError('Retirement observer failed.');
      final observerStack = StackTrace.current;
      var observations = 0;
      provider.onRetire(() {
        observations++;
        Error.throwWithStackTrace(observerFailure, observerStack);
      });
      final notified = bootstrap.changes.firstWhere(
        (_) => backend.state == InstalledBackendState.terminated,
      );
      await expectLater(
        connection.request('terminate', {}),
        throwsA(
          isA<PluginRemoteFailure>().having(
            (error) => error.code,
            'code',
            'fixture_terminated',
          ),
        ),
      );
      final reason = await connection.terminated;
      expect(await notified, ApplicationPluginState.ready);
      expect(backend.state, InstalledBackendState.terminated);
      expect(backend.failure, same(reason));
      expect(bootstrap.failure, isNull);
      expect(observations, 1);
      expect(capabilities.providersFor(capability), isEmpty);
      expect(extensions.discover(orchestrationStrategyContributions), isEmpty);
      expect(binding.validate, throwsA(isA<StaleExtensionBinding>()));
      expect(
        () => provider.requestChannel,
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(bootstrap.host!.isClosed, isFalse);
      final closing = bootstrap.close();
      await closing.then<void>(
        (_) => fail('Close unexpectedly succeeded.'),
        onError: (Object error, StackTrace stack) {
          expect(error, same(observerFailure));
          expect(stack, same(observerStack));
        },
      );
      expect(bootstrap.close(), same(closing));
      expect(bootstrap.state, ApplicationPluginState.closed);
      expect(backend.failure, same(reason));
      expect(observations, 1);
      expect(connection.isClosed, isTrue);
      expect(bootstrap.host!.isClosed, isTrue);
    },
  );

  for (final String rootKind in ['unconfigured', 'missing', 'empty']) {
    test('$rootKind root is ready without starting a host', () async {
      final Directory container = await Directory.systemTemp.createTemp(
        'adele-bootstrap-$rootKind-',
      );
      addTearDown(() => container.delete(recursive: true));
      final AdeleRuntime runtime = AdeleRuntime(
        ids: MonotonicProductIdSource(seed: rootKind),
      );
      addTearDown(runtime.close);
      runtime.plugins.configureSettingsLoader(
        (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
      );
      final List<ApplicationPluginState> states = [];
      final subscription = runtime.plugins.changes.listen(states.add);
      addTearDown(subscription.cancel);

      await runtime.plugins.start(
        installationRoot: switch (rootKind) {
          'unconfigured' => '',
          'missing' => '${container.path}/missing',
          _ => container.path,
        },
        dartaotruntimeExecutable: '${container.path}/nonexistent-runtime',
        hostArtifactPath: '${container.path}/nonexistent-host.aot',
        startupArgumentsFile: '${container.path}/nonexistent-arguments.json',
      );

      expect(runtime.plugins.registry, same(runtime.registry));
      expect(runtime.plugins.extensions, same(runtime.extensions));
      expect(runtime.extensions.discover(inferenceContextSources), isEmpty);
      expect(runtime.extensions.discover(modelToolContributions), isEmpty);
      expect(runtime.plugins.state, ApplicationPluginState.ready);
      expect(runtime.plugins.failure, isNull);
      expect(runtime.plugins.catalog!.installations, isEmpty);
      expect(runtime.maxModelInvocations, 80);
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.backends, isEmpty);
      expect(runtime.plugins.host, isNull);
      expect(
        runtime.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
      final Project project = runtime.lifecycle.createProject(
        Uri.parse('https://example.test/project'),
      );
      expect(runtime.store.project(project.id), same(project));
      expect(
        runtime.extensions.discover(projectSelectorContributions),
        isEmpty,
      );
      await expectLater(
        runtime.lifecycle.createTask(
          projectId: project.id,
          title: 'Unavailable',
        ),
        throwsA(isA<CapabilityUnavailable>()),
      );
      expect(runtime.store.tasksFor(project.id), isEmpty);
      expect(runtime.store.task(TaskId('task-$rootKind-1')), isNull);
      expect(
        runtime.store.environment(EnvironmentId('environment-$rootKind-1')),
        isNull,
      );
      expect(() => runtime.plugins.start(), throwsStateError);

      final Future<void> closing = runtime.close();
      expect(runtime.close(), same(closing));
      await closing;
      expect(runtime.close(), same(closing));
      expect(runtime.plugins.state, ApplicationPluginState.closed);
      expect(states, [
        ApplicationPluginState.starting,
        ApplicationPluginState.starting,
        ApplicationPluginState.ready,
        ApplicationPluginState.closing,
        ApplicationPluginState.closed,
      ]);
      expect(
        runtime.extensions.discover(projectSelectorContributions),
        isEmpty,
      );
      expect(runtime.store.project(project.id), same(project));
    });
  }

  for (final bool invalidRoot in [true, false]) {
    test(
      '${invalidRoot ? 'non-directory root' : 'missing shared runtime'} exposes global failure with usable core',
      () async {
        final Directory container = await Directory.systemTemp.createTemp(
          'adele-bootstrap-failure-',
        );
        addTearDown(() => container.delete(recursive: true));
        final String root = '${container.path}/installations';
        if (invalidRoot) {
          await File(root).writeAsString('Not an installation directory.');
        } else {
          final Directory installation = await Directory(
            '$root/fixture',
          ).create(recursive: true);
          await File('${installation.path}/backend.aot').writeAsBytes([0]);
          await File(
            '${installation.path}/adele_plugin.installation.json',
          ).writeAsString(
            jsonEncode({
              'manifestVersion': 1,
              'metadata': {
                'id': 'dev.adele.test.fixture',
                'version': '1.0.0',
                'displayName': 'Fixture',
              },
              'components': {
                'backend': {'artifact': 'backend.aot'},
              },
            }),
          );
        }
        final AdeleRuntime runtime = AdeleRuntime();
        addTearDown(runtime.close);
        final List<ApplicationPluginState> states = [];
        final subscription = runtime.plugins.changes.listen(states.add);
        addTearDown(subscription.cancel);
        bool snapshotPublishedBeforeBackendFailure = false;
        final discoverySubscription = runtime.plugins.changes.listen((state) {
          if (runtime.plugins.catalog != null &&
              state == ApplicationPluginState.starting &&
              runtime.plugins.failure == null) {
            snapshotPublishedBeforeBackendFailure = true;
          }
        });
        addTearDown(discoverySubscription.cancel);
        final Matcher failure = invalidRoot
            ? isA<FileSystemException>()
            : isA<ProcessException>();

        await expectLater(
          runtime.plugins.start(
            installationRoot: root,
            dartaotruntimeExecutable: '${container.path}/missing-runtime',
            hostArtifactPath: '${container.path}/missing-host.aot',
          ),
          throwsA(failure),
        );

        expect(runtime.plugins.state, ApplicationPluginState.failed);
        expect(runtime.plugins.failure, failure);
        expect(runtime.plugins.host, isNull);
        if (!invalidRoot) {
          expect(snapshotPublishedBeforeBackendFailure, isTrue);
          expect(runtime.plugins.catalog!.installations, hasLength(1));
          expect(
            runtime.plugins.backends.single.state,
            InstalledBackendState.failed,
          );
          expect(runtime.plugins.backends.single.connection, isNull);
        }
        expect(
          runtime.registry.providersFor(environmentProviderCapability),
          isEmpty,
        );
        expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
        expect(runtime.extensions.discover(inferenceContextSources), isEmpty);
        expect(runtime.extensions.discover(modelToolContributions), isEmpty);
        final Project project = runtime.lifecycle.createProject(
          Uri.parse('https://example.test/after-start-failure'),
        );
        expect(runtime.store.project(project.id), same(project));
        expect(
          runtime.extensions.discover(projectSelectorContributions),
          isEmpty,
        );
        await expectLater(
          runtime.lifecycle.createTask(
            projectId: project.id,
            title: 'No fallback',
          ),
          throwsA(isA<CapabilityUnavailable>()),
        );
        expect(runtime.store.tasksFor(project.id), isEmpty);
        expect(() => runtime.plugins.start(), throwsStateError);

        final Object originalFailure = runtime.plugins.failure!;
        final Future<void> closing = runtime.close();
        expect(runtime.close(), same(closing));
        await closing;
        expect(runtime.close(), same(closing));
        expect(runtime.plugins.failure, same(originalFailure));
        expect(states, [
          ApplicationPluginState.starting,
          if (!invalidRoot) ApplicationPluginState.starting,
          ApplicationPluginState.failed,
          ApplicationPluginState.closing,
          ApplicationPluginState.closed,
        ]);
      },
    );
  }

  test(
    'frontend-only discovery needs no backend infrastructure or rescan',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'adele-frontend-only-',
      );
      addTearDown(() => root.delete(recursive: true));
      final installation = await Directory('${root.path}/frontend').create();
      await File('${installation.path}/frontend.evc').writeAsBytes([1, 2, 3]);
      final manifest = File(
        '${installation.path}/adele_plugin.installation.json',
      );
      await manifest.writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': 'dev.adele.test.frontend',
            'version': '1',
            'displayName': 'Frontend',
          },
          'components': {
            'frontend': {
              'artifact': 'frontend.evc',
              'presentations': <Object?>[],
            },
          },
        }),
      );
      final plugins = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
      );
      addTearDown(plugins.close);
      await plugins.start(
        installationRoot: root.path,
        dartaotruntimeExecutable: '${root.path}/missing-runtime',
        hostArtifactPath: '${root.path}/missing-host.aot',
        startupArgumentsFile: '${root.path}/missing-argv.json',
      );
      final catalog = plugins.catalog!;
      expect(catalog.installations.single.frontend, isNotNull);
      expect(catalog.installations.single.backendArtifactUri, isNull);
      expect(plugins.backends, isEmpty);
      expect(plugins.host, isNull);
      expect(plugins.state, ApplicationPluginState.ready);
      await manifest.delete();
      expect(plugins.catalog, same(catalog));
      expect(plugins.catalog!.installations.single.frontend, isNotNull);
    },
  );

  test(
    'closing an unused bootstrap is terminal and shares completion',
    () async {
      final ApplicationPluginBootstrap plugins = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
      );
      final Future<void> closing = plugins.close();
      expect(plugins.close(), same(closing));
      await closing;
      expect(plugins.close(), same(closing));
      expect(plugins.state, ApplicationPluginState.closed);
      expect(plugins.failure, isNull);
      expect(plugins.host, isNull);
      expect(plugins.backends, isEmpty);
      expect(() => plugins.start(), throwsStateError);
    },
  );
}

// Only transport framing/readiness are faked; activation and routing are real.
const _exactHostScript = r'''
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
void send(Map<String, Object?> message) {
  final bytes = utf8.encode(jsonEncode({'protocolVersion': 1, ...message}));
  final length = ByteData(4)..setUint32(0, bytes.length);
  stdout.add([...length.buffer.asUint8List(), ...bytes]);
}
void main() {
  send({'kind': 'hostHello'});
  final settings = <String, Object?>{};
  var buffer = <int>[];
  stdin.listen((bytes) {
    buffer.addAll(bytes);
    while (buffer.length >= 4) {
      final length = ByteData.sublistView(Uint8List.fromList(buffer), 0, 4).getUint32(0);
      if (buffer.length < length + 4) break;
      final message = jsonDecode(utf8.decode(buffer.sublist(4, 4 + length))) as Map<String, dynamic>;
      buffer = buffer.sublist(4 + length);
      final route = {'requestId': message['requestId'], 'pluginId': message['pluginId'], 'generation': message['generation']};
      switch (message['kind']) {
        case 'startPlugin':
          settings[message['pluginId'] as String] = message['settings'];
          final readiness = jsonDecode(message['arguments'][0]) as Map<String, dynamic>;
          if (readiness['startupFailure'] == true) {
            send({'kind': 'pluginFailed', ...route, 'error': {'code': 'fixture_startup_failed', 'message': 'Fixture startup failed'}});
          } else {
            send({'kind': 'pluginReady', ...route, ...readiness});
          }
        case 'stopPlugin':
          send({'kind': 'pluginStopped', ...route});
        case 'request':
          if (message['method'] == 'settings') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': settings[message['pluginId']]});
          } else if (message['method'] == 'terminate') {
            send({'kind': 'pluginFailed', 'pluginId': message['pluginId'], 'error': {'code': 'fixture_terminated', 'message': 'Fixture terminated'}});
          } else {
            send({'kind': 'response', ...route, 'ok': true, 'payload': {'configurationContext': message['configurationContext'], 'serviceId': message['serviceId']}});
          }
        case 'shutdownHost':
          send({'kind': 'hostStopped', 'requestId': message['requestId']});
          exit(0);
      }
    }
  });
}
''';
