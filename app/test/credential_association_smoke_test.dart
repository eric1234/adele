import 'dart:convert';
import 'dart:io';

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/native_credential_storage_adapter.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../tools/backend_artifacts.dart';
import '../tool/credential_storage_probe.dart' show isCredentialSmokeFixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final phase = Platform.environment['ADELE_CREDENTIAL_ASSOCIATION_PHASE'];
  test(
    'real record association $phase across process and daemon reconstruction',
    () async {
      final fixture = Platform.environment['ADELE_CREDENTIAL_STORAGE_FIXTURE']!;
      final installations = Directory('$fixture/association-plugins');
      await publishStockPluginInstallation(
        repositoryRoot: Directory.current.parent,
        installationDirectory: Directory('${installations.path}/openai'),
        pluginId: 'dev.adele.openai',
        displayName: 'OpenAI',
      );
      final prepared = await PreparedPluginCatalog.discover(installations.path);
      expect(prepared.issues, isEmpty);
      final managedSlot = RecordCredentialSlotId('bundle');
      final managedType = RecordTypeDefinition(
        owner: PluginId('dev.example.fixture'),
        id: RecordTypeId('dev.example.fixture.account'),
        label: 'Disposable account',
        collection: RecordCollectionId('accounts'),
        collectionLabel: 'Accounts',
        fields: const [],
        credentialSlots: [
          RecordCredentialSlotDefinition(
            id: managedSlot,
            label: 'Account credential',
            kind: RecordCredentialKind.managed,
          ),
        ],
      );
      final roots = PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '$fixture/association-config',
        localStateRoot: '$fixture/association-state',
        localDataRoot: '$fixture/association-data',
        cacheRoot: '$fixture/association-cache',
      );
      GlobalSettingsService openSettings() => GlobalSettingsService(
        catalog: prepared.settings,
        records: RecordCatalog([...prepared.records.definitions, managedType]),
        roots: roots,
      );
      final settings = openSettings();
      final credentials = createNativeCredentialService();
      final associations = RecordCredentialService(
        settings: settings,
        credentials: credentials,
      );
      final collection = RecordCollectionId('providers');
      final slot = RecordCredentialSlotId('api-key');
      final manualFile = ConfigurationStore(roots).recordFile(
        collectionId: collection.value,
        fileName: 'disposable-linux-association.toml',
      );
      const value = 'disposable-association-fixture-not-an-api-key';
      final managedId = ConfigurationRecordId('managed-smoke');
      final managedFile = ConfigurationStore(roots).recordFile(
        collectionId: managedType.collection.value,
        fileName: '${managedId.value}.toml',
      );
      CredentialReference reference(
        ConfigurationSnapshot snapshot,
        RecordCredentialSlotId slot,
      ) => CredentialReference.parse(
        snapshot.document.readScalar(['credentials', slot.value]) as String,
      );

      void expectReferenceOnly(
        ConfigurationSnapshot before,
        ConfigurationStore file,
        RecordCredentialSlotId slot,
      ) {
        final saved = file.load();
        final ref = reference(saved, slot);
        final expected = before.document.ensureTable(['credentials']).setScalar(
          ['credentials', slot.value],
          ref.value,
        );
        expect(saved.document.source == expected.source, isTrue);
      }

      Future<void> expectProtected(
        CredentialReference ref,
        String kind,
        String secret,
      ) async {
        final protected = await credentials.read(ref, reconcile: false);
        final Object? body;
        try {
          body = jsonDecode(protected!.reveal());
        } on FormatException {
          fail('Invalid protected credential JSON.');
        }
        if (body is! Map<String, dynamic>) fail('Expected a protected object.');
        expect(body['kind'] == kind && body['reference'] == ref.value, isTrue);
        expect(body['secret'] == secret, isTrue);
        if (kind == 'managed') {
          final revision = body['revision'];
          expect(
            revision is String &&
                RegExp(r'^rev_[0-9a-f]{32}$').hasMatch(revision),
            isTrue,
          );
        } else {
          expect(body.containsKey('revision'), isFalse);
        }
      }

      // Deterministic synthetic text across both processes, never sent via argv,
      // output, or a plaintext handoff file. Both values exceed the manual limit.
      final bundle = 'fixture-bundle-"\\' * 256;
      final rotated = 'fixture-rotated-"\\' * 320;
      void expectStored(
        ManagedCredentialObservation observation,
        String value,
      ) {
        expect(observation.status, RecordCredentialStatus.stored);
        expect(observation.secret?.reveal() == value, isTrue);
        expect(observation.revision, isNotNull);
      }

      ManagedCredentialRevision? attachedRevision;
      try {
        if (phase == 'attach') {
          final record = await settings.createRecord(
            RecordTypeId('dev.adele.openai.api-key'),
            ConfigurationRecordId('smoke'),
            {'display-name': 'Disposable Linux association'},
          );
          final beforeManual = manualFile.load();
          final result = await associations.attach(
            record,
            slot,
            CredentialSecret(value),
          );
          expect(result.status, RecordCredentialStatus.stored);
          expect(
            (await associations.inspect(result.record, slot)).status,
            RecordCredentialStatus.stored,
          );
          expectReferenceOnly(beforeManual, manualFile, slot);

          final account = await settings.createRecord(
            managedType.id,
            managedId,
            {},
          );
          final before = managedFile.load();
          final attached = await associations.attachManaged(
            account,
            managedSlot,
            CredentialSecret(bundle),
          );
          expectStored(attached, bundle);
          attachedRevision = attached.revision!;
          final checked = await associations.readManaged(
            attached.record,
            managedSlot,
          );
          expectStored(checked, bundle);
          expect(checked.revision, attached.revision);
          expectReferenceOnly(before, managedFile, managedSlot);
        } else {
          final record = (await settings.loadRecords(
            collection,
          )).records.single;
          expect(record.id, ConfigurationRecordId('smoke'));
          expect(
            (await associations.inspect(record, slot)).status,
            RecordCredentialStatus.stored,
          );
          final original = manualFile.load();
          final manualRef = reference(original, slot);
          await expectProtected(manualRef, 'secret-text', value);
          final replaced = await associations.replace(
            record,
            slot,
            CredentialSecret('$value-replaced'),
          );
          expect(replaced.status, RecordCredentialStatus.stored);
          expect(
            manualFile.load().document.source == original.document.source,
            isTrue,
          );
          await expectProtected(manualRef, 'secret-text', '$value-replaced');
          final forgotten = await associations.forget(replaced.record, slot);
          expect(forgotten.status, RecordCredentialStatus.noReference);
          expect(await credentials.contains(manualRef), isFalse);
          await settings.deleteRecord(forgotten.record);
          expect(File(manualFile.filePath).existsSync(), isFalse);

          final account = (await settings.loadRecords(
            managedType.collection,
          )).records.single;
          expect(account.id, managedId);
          final before = managedFile.load();
          final ref = reference(before, managedSlot);
          await expectProtected(ref, 'managed', bundle);
          final old = await associations.readManaged(account, managedSlot);
          expectStored(old, bundle);
          final current = await associations.replaceManaged(
            old.record,
            managedSlot,
            old,
            CredentialSecret(rotated),
          );
          expectStored(current, rotated);
          expect(current.revision, isNot(old.revision));
          // Use a current record handle but the old observation from *this*
          // owner. A stale record or a foreign coordinator is a different test.
          final stale = throwsA(
            isA<RecordCredentialFailure>().having(
              (error) => error.kind,
              'kind',
              RecordCredentialFailureKind.staleRevision,
            ),
          );
          await expectLater(
            associations.replaceManaged(
              current.record,
              managedSlot,
              old,
              CredentialSecret(bundle),
            ),
            stale,
          );
          await expectLater(
            associations.forgetManaged(current.record, managedSlot, old),
            stale,
          );
          final after = await associations.readManaged(
            current.record,
            managedSlot,
          );
          expectStored(after, rotated);
          expect(after.revision, current.revision);
          expect(
            managedFile.load().document.source == before.document.source,
            isTrue,
          );
          final detached = await associations.forgetManaged(
            after.record,
            managedSlot,
            after,
          );
          expect(detached.status, RecordCredentialStatus.noReference);
          expect(await credentials.contains(ref), isFalse);
          await settings.deleteRecord(detached.record);
          expect(File(managedFile.filePath).existsSync(), isFalse);
        }
      } finally {
        await associations.close();
        await settings.close();
        await credentials.close();
      }
      // Compare typed revisions across entirely fresh owners, without exposing
      // a raw identifier or placing an expected revision in a handoff file.
      if (attachedRevision != null) {
        final freshSettings = openSettings();
        final freshCredentials = createNativeCredentialService();
        final fresh = RecordCredentialService(
          settings: freshSettings,
          credentials: freshCredentials,
        );
        try {
          final record = (await freshSettings.loadRecords(
            managedType.collection,
          )).records.single;
          final recovered = await fresh.readManaged(record, managedSlot);
          expectStored(recovered, bundle);
          expect(recovered.revision == attachedRevision, isTrue);
        } finally {
          await fresh.close();
          await freshSettings.close();
          await freshCredentials.close();
        }
      }
      File('$fixture/association-$phase.completed').writeAsStringSync('passed');
    },
    skip: !isCredentialSmokeFixture || !['attach', 'reopen'].contains(phase),
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
