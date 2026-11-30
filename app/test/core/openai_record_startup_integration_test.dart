@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/record_apply_coordinator.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_desktop/ui/settings/record_credential_controls.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import '../support/openai_provider_fixture.dart';

void main() {
  final repository = Directory.current.parent;
  final prepared = PreparedOpenaiProvider(repository);
  late File observerArtifact;
  setUpAll(() async {
    await prepared.prepare();
    observerArtifact = await prepared.compileBackend(
      'app/test/fixtures/backend_credential_consumer.dart',
      'observer.aot',
    );
  });

  prepared.applicationScenario(
    'Global Settings retries a failed AOT capture without re-saving the record or its draft',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final connection = fixture.connection;
      final old = fixture.capture('work');
      final personal = fixture.capture('personal');
      final file = fixture.workFile;
      final endpoint = '${fixture.origin}/retry/responses';
      await ui.expand(id);
      await ui.update(id, 'Saved work', endpoint);
      final gate = gates.single;
      await gate.entered.future.timeout(const Duration(seconds: 10));
      final saved = file.readAsBytesSync();
      expect(utf8.decode(saved), contains(endpoint));
      // The write was acknowledged. Only now make the next real enumeration
      // ambiguous; neither the record nor its protected association changes.
      final alias = File('${fixture.roots.configurationRoot}/providers.')
        ..createSync(exclusive: true);
      try {
        gate.release();
        await ui.status(id, 'Not applied');
      } finally {
        alias.deleteSync();
      }
      expect(find.text('Saved configuration'), findsOneWidget);
      old.expectSame(fixture.capture('work'));
      personal.expectSame(fixture.capture('personal'));
      expect(file.readAsBytesSync(), saved);
      await ui.press('record-edit-providers-$id');
      final field = 'record-input-providers-$id-display-name';
      final editor = ui.tester.widget<TextField>(ui.key(field)).controller!;
      expect(editor.text, 'Saved work');
      await ui.enter(field, 'Unsaved work');
      final slot = find.descendant(
        of: ui.key('record-providers-$id'),
        matching: find.byType(RecordCredentialControls),
      );
      final savedHandle = ui.tester
          .widget<RecordCredentialControls>(slot)
          .record;
      await ui.press('record-apply-retry-providers-$openaiRecordType-$id');
      await ui.status(id, 'Applied');
      expect(file.readAsBytesSync(), saved);
      expect(
        ui.tester.widget<TextField>(ui.key(field)).controller,
        same(editor),
      );
      expect(editor.text, 'Unsaved work');
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
      expect(fixture.connection, same(connection));
      final fresh = fixture.capture('work');
      old.expectReplacement(fresh);
      await old.expectRetired(fixture);
      expect(fresh.inference.provider.displayName, 'Saved work');
      expect(fresh.catalog.provider.displayName, 'Saved work');
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      personal.expectSame(fixture.capture('personal'));
      // Even a repeated no-op update would retire the UI's worker revision.
      // Checking this slot uses that same acknowledged revision, without Reload.
      expect(
        ui.tester.widget<RecordCredentialControls>(slot).record,
        same(savedHandle),
      );
      await ui.credential('check', id);
      expect(find.text('Credential stored locally'), findsOneWidget);
      await fixture.expectRoutes(
        fresh,
        'retry',
        'test-work-key',
        fixture.reference('work'),
      );
    },
    heldCaptures: 1,
    holdBeforeScan: true,
  );

  prepared.applicationScenario(
    'Global Settings orders overlapping saves and applies the '
    'latest endpoint even after the Settings route is gone',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final original = fixture.capture('work');
      final personal = fixture.capture('personal');
      await ui.expand(id);
      await ui.update(id, 'First edit', '${fixture.origin}/first/responses');
      await gates[0].entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      await ui.update(id, 'Latest edit', '${fixture.origin}/latest/responses');
      expect(
        fixture.workFile.readAsStringSync(),
        contains('/latest/responses'),
      );
      original.expectSame(fixture.capture('work'));
      gates[0].release();
      // The backend serialized the calls: the first response has now returned,
      // but it must not mark the second acknowledged edit Applied.
      await gates[1].entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      final first = fixture.capture('work');
      original.expectReplacement(first);
      expect(first.inference.provider.displayName, 'First edit');
      await ui.dismiss();
      final published = fixture.registry.changes.firstWhere(
        (_) => fixture.registry
            .providersFor(modelProviderCapability)
            .any((p) => p.displayName == 'Latest edit'),
      );
      gates[1].release();
      await published.timeout(const Duration(seconds: 10));
      expect(find.byType(GlobalSettingsDialog), findsNothing);
      final latest = fixture.capture('work');
      first.expectReplacement(latest);
      await first.expectRetired(fixture);
      personal.expectSame(fixture.capture('personal'));
      await fixture.expectRoutes(
        latest,
        'latest',
        'test-work-key',
        fixture.reference('work'),
      );
      await ui.open();
      await ui.status(id, 'Applied');
    },
    heldCaptures: 2,
  );

  prepared.applicationScenario(
    'accepted application exit fences a Global Settings apply with a real '
    'worker capture still pending on its AOT connection',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final application = ui.tester
          .widget<GlobalSettingsDialog>(find.byType(GlobalSettingsDialog))
          .recordApplication!()!;
      final key = (
        collection: RecordCollectionId('providers'),
        type: RecordTypeId(openaiRecordType),
        id: ConfigurationRecordId(id),
      );
      await ui.expand(id);
      await ui.update(
        id,
        'Saved before exit',
        '${fixture.origin}/exit/responses',
      );
      final gate = gates.single;
      await gate.entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      final exiting = ui.tester.binding.handleRequestAppExit();
      await ui.until(
        () => application.outcome(key)?.status == RecordApplyStatus.unavailable,
        'exit fencing pending application',
      );
      gate.release();
      expect(await exiting, AppExitResponse.exit);
      expect(fixture.bootstrap.state, ApplicationPluginState.closed);
      expect(gate.returned.isCompleted, isTrue);
      expect(application.outcome(key)?.status, RecordApplyStatus.unavailable);
      expect(fixture.workFile.readAsStringSync(), contains('/exit/responses'));
      expect(fixture.requests, isEmpty);
    },
    heldCaptures: 1,
  );

  for (final chatGptConfigured in [false, true]) {
    test('stock OpenAI AOT advertises records without reading API keys '
        '(ChatGPT configured: $chatGptConfigured)', () async {
      final temporary = await Directory.systemTemp.createTemp(
        'adele-openai-record-startup-',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final roots = PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${temporary.path}/config',
        localStateRoot: '${temporary.path}/state',
        localDataRoot: '${temporary.path}/data',
        cacheRoot: '${temporary.path}/cache',
      );
      final installationRoot = Directory('${temporary.path}/installations');
      final installationDirectory = await Directory(
        '${installationRoot.path}/openai',
      ).create(recursive: true);
      await prepared.openai.copy('${installationDirectory.path}/backend.aot');
      await publishStockPluginInstallation(
        repositoryRoot: repository,
        installationDirectory: installationDirectory,
        pluginId: openaiId,
        displayName: 'OpenAI',
        backend: true,
      );
      final catalog = await PreparedPluginCatalog.discover(
        installationRoot.path,
      );
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendConsumedRecordTypes, [
        RecordTypeId(openaiRecordType),
      ]);
      expect(installation.backendConsumedCredentialSlotsToJson(), [
        {
          'recordType': openaiRecordType,
          'slots': ['api-key'],
        },
      ]);
      final definition = catalog.records.definition(
        RecordTypeId(openaiRecordType),
      );
      expect(definition.owner, PluginId(openaiId));
      expect(definition.fields.map((field) => field.id.value), [
        'display-name',
        'endpoint',
      ]);
      final slot = definition.credentialSlots.single.id;
      expect(slot, RecordCredentialSlotId('api-key'));

      final settings = GlobalSettingsService(
        catalog: catalog.settings,
        records: catalog.records,
        roots: roots,
      );
      addTearDown(settings.close);
      final storage = ProviderStorage();
      final credentials = CredentialService(storage);
      addTearDown(credentials.close);
      final associations = RecordCredentialService(
        settings: settings,
        credentials: credentials,
      );
      addTearDown(associations.close);
      expect(storage.calls, isEmpty);
      final records = <String, RecordView>{};
      for (final id in ['work', 'personal']) {
        final record = await settings
            .createRecord(definition.id, ConfigurationRecordId('$id-openai'), {
              'display-name': id == 'work' ? 'Work' : 'Personal',
              if (id == 'work') 'endpoint': 'https://work.example.invalid/v1',
            });
        final attached = await associations.attach(
          record,
          slot,
          CredentialSecret('test-only-$id-api-key'),
        );
        expect(attached.status, RecordCredentialStatus.stored);
        records[id] = attached.record;
      }
      expect(storage.values, hasLength(2));
      File accountFile(String stem) =>
          File('${settings.collectionPath(definition.collection)}/$stem.toml');
      final personalFile = accountFile('personal');
      final personalBytes = await personalFile.readAsBytes();
      records['work'] = await settings.updateRecord(records['work']!, {
        ...records['work']!.values,
        'display-name': 'Work Renamed',
      });
      expect(records['work']!.id, ConfigurationRecordId('work-openai'));
      expect(await personalFile.readAsBytes(), personalBytes);
      final persisted = <String, String>{};
      for (final id in ['work', 'personal']) {
        persisted[id] = await accountFile(id).readAsString();
        expect(persisted[id], contains('recordId = "$id-openai"'));
        expect(persisted[id], contains('[credentials]'));
        expect(persisted[id], isNot(contains('test-only-')));
      }
      for (final reference in storage.values.keys) {
        expect(
          persisted.values.where((text) => text.contains(reference.value)),
          hasLength(1),
        );
      }

      // Explicit association writes above may verify the keyring. Projection and
      // backend startup must not read it; only controlled requests below may do so.
      storage.calls.clear();
      final projected = await settings.loadStartupRecords(
        catalog,
        installation,
      );
      final expectedRecords = <Map<String, Object?>>[
        {
          'collection': 'providers',
          'type': openaiRecordType,
          'id': 'personal-openai',
          'values': {'display-name': 'Personal'},
        },
        {
          'collection': 'providers',
          'type': openaiRecordType,
          'id': 'work-openai',
          'values': {
            'display-name': 'Work Renamed',
            'endpoint': 'https://work.example.invalid/v1',
          },
        },
      ];
      expect(projected.diagnostics, isEmpty);
      expect(projected.records, unorderedEquals(expectedRecords));
      final serialized = jsonEncode(projected.records);
      for (final forbidden in [
        'credentials',
        'cred1_',
        'test-only-',
        roots.configurationRoot,
        'revision',
      ]) {
        expect(serialized, isNot(contains(forbidden)));
      }
      expect(storage.calls, isEmpty);

      final registry = CapabilityRegistry();
      final extensions = ExtensionRegistry();
      var loads = 0;
      late StartupRecordsView startupRecords;
      GlobalSettingsService? reader;
      RecordCredentialService? backendAssociations;
      final bootstrap = ApplicationPluginBootstrap(
        registry,
        extensions,
        loadSettings: (prepared) async =>
            PreparedSettingsSnapshot.resolve(prepared),
        loadRecords: (prepared, owner) async {
          loads++;
          reader = GlobalSettingsService(
            catalog: prepared.settings,
            records: prepared.records,
            roots: roots,
          );
          backendAssociations = RecordCredentialService(
            settings: reader!,
            credentials: credentials,
          );
          return startupRecords = await reader!.loadStartupRecords(
            prepared,
            owner,
          );
        },
        credentialAssociations: () => backendAssociations!,
      );
      addTearDown(() async {
        await bootstrap.close();
        await backendAssociations?.close();
        await reader?.close();
      });
      final chatGptFile = File(
        '${temporary.path}/absent-chatgpt-credentials.json',
      );
      await bootstrap.start(
        installationRoot: installationRoot.path,
        dartaotruntimeExecutable: prepared.runtime,
        hostArtifactPath: prepared.host.path,
        startupArguments: {
          if (chatGptConfigured)
            openaiId: [
              '--chatgpt-only',
              jsonEncode({
                'credentialFile': chatGptFile.path,
                'clientId': 'test-only-public-client',
                'instanceId': 'record-startup-test',
                'issuer': 'https://oauth.example.invalid',
                'endpoint': 'https://chatgpt.example.invalid/responses',
              }),
            ],
        },
      );
      expect(loads, 1);
      expect(bootstrap.state, ApplicationPluginState.ready);
      final backend = bootstrap.backends.single;
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
      expect(startupRecords.records, projected.records);
      final connection = backend.connection!;
      final contexts = configuredContexts(connection);
      expect(connection.extensionExposures, isEmpty);
      expect(
        connection.capabilityExposures.map((entry) => entry.toMap()),
        unorderedEquals([
          for (final id in ['personal', 'work'])
            {
              'providerId': '$openaiRecordType.$id-openai',
              'capabilityId': modelProviderCapability.id.value,
              'capabilityMajorVersion': modelProviderCapability.majorVersion,
              'serviceId': modelProviderServiceId,
              'displayName': id == 'work' ? 'Work Renamed' : 'Personal',
              'configurationContext': contexts[id],
              'rank': 0,
            },
          for (final id in ['personal', 'work'])
            {
              'providerId': '$openaiCatalogId.$id-openai',
              'capabilityId': modelCatalogCapability.id.value,
              'capabilityMajorVersion': modelCatalogCapability.majorVersion,
              'serviceId': modelCatalogServiceId,
              'displayName': id == 'work' ? 'Work Renamed' : 'Personal',
              'configurationContext': contexts[id],
              'rank': 0,
              'association': {
                'capabilityId': modelProviderCapability.id.value,
                'capabilityMajorVersion': modelProviderCapability.majorVersion,
                'providerId': '$openaiRecordType.$id-openai',
              },
            },
          if (chatGptConfigured)
            {
              'providerId': openaiChatGptId,
              'capabilityId': modelProviderCapability.id.value,
              'capabilityMajorVersion': modelProviderCapability.majorVersion,
              'serviceId': modelProviderServiceId,
              'displayName': 'Experimental ChatGPT',
              'configurationContext': 'chatgpt-experimental',
              'rank': 0,
            },
        ]),
      );
      expect(
        registry
            .providersFor(modelProviderCapability)
            .map((entry) => entry.id.value),
        unorderedEquals([
          '$openaiRecordType.personal-openai',
          '$openaiRecordType.work-openai',
          if (chatGptConfigured) openaiChatGptId,
        ]),
      );
      expect(
        registry
            .providersFor(modelCatalogCapability)
            .map((entry) => entry.id.value),
        ['$openaiCatalogId.personal-openai', '$openaiCatalogId.work-openai'],
      );
      expectCatalogAssociations(bootstrap, registry);
      expect(await chatGptFile.exists(), isFalse);
      expect(storage.calls, isEmpty);

      // Exact decoded contents are observed in an independent generic fixture,
      // not through an observation API or instrumentation in stock OpenAI.
      final observer = await bootstrap.host!.startPlugin(
        pluginId: 'dev.adele.test.record-observer',
        artifactUri: observerArtifact.uri,
        records: startupRecords.records,
      );
      addTearDown(observer.close);
      expect(observer.capabilityExposures, isEmpty);
      expect(observer.extensionExposures, isEmpty);
      expect(await observer.request('records', {}), {
        'records': projected.records,
      });
      final denied = await observer.request('read', {
        'collection': 'providers',
        'recordType': openaiRecordType,
        'recordId': 'work-openai',
        'slot': 'api-key',
      });
      _expectCredentialRedacted(denied);
      expect(denied, {
        'failure': 'notAuthorized',
        'display': 'Credential access failed (notAuthorized).',
      });
      expect(storage.calls, isEmpty);
      for (final id in ['work', 'personal']) {
        expect(await accountFile(id).readAsString(), persisted[id]);
      }

      // Read-only projection did not retire this owner's existing edit handle,
      // and later CRUD cannot mutate the already-running generation's copy.
      await settings.updateRecord(records['work']!, {
        ...records['work']!.values,
        'display-name': 'Work After Startup',
      });
      expect(await observer.request('records', {}), {
        'records': projected.records,
      });
      expect(storage.calls, isEmpty);

      // Keep the exact stock declaration/schema, replacing only executable test
      // code to retain P3b's direct selector/authorization regression coverage.
      await bootstrap.close();
      await observerArtifact.copy('${installationDirectory.path}/backend.aot');
      GlobalSettingsService? controlledReader;
      RecordCredentialService? controlledAssociations;
      final controlled = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
        loadSettings: (prepared) async =>
            PreparedSettingsSnapshot.resolve(prepared),
        loadRecords: (prepared, owner) async {
          controlledReader = GlobalSettingsService(
            catalog: prepared.settings,
            records: prepared.records,
            roots: roots,
          );
          controlledAssociations = RecordCredentialService(
            settings: controlledReader!,
            credentials: credentials,
          );
          return controlledReader!.loadStartupRecords(prepared, owner);
        },
        credentialAssociations: () => controlledAssociations!,
      );
      addTearDown(() async {
        await controlled.close();
        await controlledAssociations?.close();
        await controlledReader?.close();
      });
      await controlled.start(
        installationRoot: installationRoot.path,
        dartaotruntimeExecutable: prepared.runtime,
        hostArtifactPath: prepared.host.path,
      );
      final controlledBackend = controlled.backends.single;
      expect(
        controlledBackend.state,
        InstalledBackendState.active,
        reason: '${controlledBackend.failure}',
      );
      expect(
        controlledBackend.installation.backendConsumedCredentialSlotsToJson(),
        installation.backendConsumedCredentialSlotsToJson(),
      );
      expect(storage.calls, isEmpty);
      final credentialConsumer = controlledBackend.connection!;
      expect(credentialConsumer.capabilityExposures, isEmpty);
      expect(credentialConsumer.extensionExposures, isEmpty);
      final snapshot = await credentialConsumer.request('snapshot', {}) as Map;
      _expectCredentialRedacted(snapshot);
      expect(
        snapshot['records'],
        unorderedEquals([
          expectedRecords.first,
          {
            ...expectedRecords.last,
            'values': {
              ...expectedRecords.last['values']! as Map,
              'display-name': 'Work After Startup',
            },
          },
        ]),
      );
      for (final id in ['work', 'personal']) {
        final result =
            await credentialConsumer.request('read', {
                  'collection': 'providers',
                  'recordType': openaiRecordType,
                  'recordId': '$id-openai',
                  'slot': 'api-key',
                })
                as Map;
        expect(
          result.length == 1 && result['secret'] == 'test-only-$id-api-key',
          isTrue,
          reason: 'The stock declaration must authorize its exact association.',
        );
      }
      expect(storage.calls, ['read', 'read']);
      final foreign = await controlled.host!.startPlugin(
        pluginId: 'dev.adele.test.credential-consumer',
        artifactUri: observerArtifact.uri,
      );
      addTearDown(foreign.close);
      final foreignResult = await foreign.request('read', {
        'collection': 'providers',
        'recordType': openaiRecordType,
        'recordId': 'personal-openai',
        'slot': 'api-key',
      });
      _expectCredentialRedacted(foreignResult);
      expect(foreignResult, {
        'failure': 'notAuthorized',
        'display': 'Credential access failed (notAuthorized).',
      });
      expect(storage.calls, ['read', 'read']);
    });
  }
}

void _expectCredentialRedacted(Object? result) {
  final text = '$result';
  for (final forbidden in ['test-only-', 'cred1_', '"secret"', '"reference"']) {
    expect(
      text.contains(forbidden),
      isFalse,
      reason: 'Credential content escaped its explicit authorized response.',
    );
  }
}
