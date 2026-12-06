import 'dart:async';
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
import '../../tools/credential_storage_smoke.dart' show AssociationSmokeGates;
import '../tool/credential_storage_probe.dart' show isCredentialSmokeFixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final phase = Platform.environment['ADELE_CREDENTIAL_ASSOCIATION_PHASE'];
  test(
    'real record association $phase across process and daemon reconstruction',
    () async {
      final fixture = Platform.environment['ADELE_CREDENTIAL_STORAGE_FIXTURE']!;
      final gates = AssociationSmokeGates(fixture);
      // Each Flutter invocation installs native libraries into the same build
      // directory. Do not load/map them until both compilers have finished.
      if (phase == 'owner') {
        gates.signal('owner-running');
        await gates.wait('peer-running');
      } else if (phase == 'peer') {
        gates.signal('peer-running');
        await gates.wait('owner-ready');
      }
      final installations = Directory('$fixture/association-plugins');
      if (phase == 'attach') {
        await publishStockPluginInstallation(
          repositoryRoot: Directory.current.parent,
          installationDirectory: Directory('${installations.path}/openai'),
          pluginId: 'dev.adele.openai',
          displayName: 'OpenAI',
        );
      }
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
        if (phase != 'attach') {
          await _exerciseReservation(
            phase!,
            gates: gates,
            settings: settings,
            associations: associations,
            credentials: credentials,
            roots: roots,
            type: managedType,
            slot: managedSlot,
            independentId: managedId,
          );
        }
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
        } else if (phase == 'reopen') {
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
    skip:
        !isCredentialSmokeFixture ||
        !['attach', 'owner', 'peer', 'reopen'].contains(phase),
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<void> _exerciseReservation(
  String phase, {
  required AssociationSmokeGates gates,
  required GlobalSettingsService settings,
  required RecordCredentialService associations,
  required CredentialService credentials,
  required PlatformStorageRoots roots,
  required RecordTypeDefinition type,
  required RecordCredentialSlotId slot,
  required ConfigurationRecordId independentId,
}) async {
  final id = ConfigurationRecordId('reserved-smoke');
  final file = ConfigurationStore(roots).recordFile(
    collectionId: type.collection.value,
    fileName: '${id.value}.toml',
  );
  // Synthetic text known inside each test process; only gate names cross IPC.
  final original = CredentialSecret('fixture-original');
  final replacement = CredentialSecret('fixture-replacement');
  final recovered = CredentialSecret('fixture-reconnected');

  if (phase == 'owner') {
    final record = await settings.createRecord(type.id, id, {});
    final first = await associations.attachManaged(record, slot, original);
    gates.signal('owner-ready');
    await gates.wait('peer-observed');
    final reservation = await associations.beginManagedMutation(
      first.record,
      slot,
      first,
    );
    gates.signal('owner-reserved');
    await gates.wait('peer-verified-busy');
    await associations.commitManagedMutation(reservation, replacement);
    gates.signal('owner-committed');
    await gates.wait('peer-verified-settlement');
    final current = await associations.readManaged(first.record, slot);
    await associations.beginManagedMutation(current.record, slot, current);
    // An external request could have been sent as soon as begin returned. The
    // synthetic caller is at this boundary, with no outcome or settlement.
    gates.signal('external-in-flight');
    await gates.wait('interrupt');
    gates.signal('owner-interrupting');
    if (!Process.killPid(pid, ProcessSignal.sigkill)) {
      gates.signal('signal-failed');
      fail('Could not send SIGKILL to the live reservation holder.');
    }
    // Never abandon/settle or close gracefully in lieu of process death.
    return Completer<void>().future;
  }

  final records = (await settings.loadRecords(type.collection)).records;
  final record = records.singleWhere((item) => item.id == id);
  Future<void> rejects(
    Future<Object?> operation,
    RecordCredentialFailureKind kind,
  ) => expectLater(
    operation,
    throwsA(isA<RecordCredentialFailure>().having((e) => e.kind, 'kind', kind)),
  );
  const busy = RecordCredentialFailureKind.busy;
  const interrupted = RecordCredentialFailureKind.recoveryRequired;
  if (phase == 'peer') {
    final old = await associations.readManaged(record, slot);
    expect(old.secret?.reveal() == original.reveal(), isTrue);
    gates.signal('peer-observed');
    await gates.wait('owner-reserved');
    await rejects(associations.beginManagedMutation(record, slot, old), busy);
    await rejects(
      associations.replaceManaged(record, slot, old, recovered),
      busy,
    );
    await rejects(associations.readManaged(record, slot), busy);
    final other = records.singleWhere((item) => item.id == independentId);
    final independent = await associations.readManaged(other, slot);
    final own = await associations.beginManagedMutation(
      other,
      slot,
      independent,
    );
    await associations.confirmManagedNoEffect(own);
    gates.signal('peer-verified-busy');
    await gates.wait('owner-committed');
    await rejects(
      associations.replaceManaged(record, slot, old, original),
      RecordCredentialFailureKind.staleRevision,
    );
    final next = await associations.readManaged(record, slot);
    expect(
      next.revision != old.revision &&
          next.secret?.reveal() == replacement.reveal(),
      isTrue,
    );
    gates.signal('peer-verified-settlement');
    await gates.wait('external-in-flight');
    await rejects(associations.readManaged(record, slot), busy);
    gates.signal('interrupt');
    await gates.wait('owner-exited');
    // Same-process, exact earlier ready observation, not a fabricated expected
    // revision or a handle from a different coordinator.
    await rejects(
      associations.replaceManaged(record, slot, next, original),
      interrupted,
    );
    await rejects(associations.reconcileManaged(record, slot), interrupted);
    await rejects(associations.readManaged(record, slot), interrupted);
    return;
  }

  expect(phase, 'reopen');
  // Both process and daemon are fresh. No observation or reservation was
  // serialized for this owner. Successful lock acquisition is not readiness.
  await rejects(associations.readManaged(record, slot), interrupted);
  await rejects(associations.reconcileManaged(record, slot), interrupted);
  final pending = await associations.observeInterruptedManaged(record, slot);
  final recovery = await associations.beginManagedRecovery(
    record,
    slot,
    pending,
  );
  expect(recovery.retainedSecret.reveal() == replacement.reveal(), isTrue);
  final before = file.load();
  final ref = CredentialReference.parse(
    before.document.readScalar(['credentials', slot.value]) as String,
  );
  await associations.commitManagedMutation(recovery, recovered);
  await rejects(
    associations.recoverManaged(record, slot, pending, original),
    RecordCredentialFailureKind.staleRevision,
  );
  final ready = await associations.readManaged(record, slot);
  expect(
    ready.secret?.reveal() == recovered.reveal() &&
        ready.revision != pending.revision,
    isTrue,
  );
  final updated = await associations.replaceManaged(
    record,
    slot,
    ready,
    replacement,
  );
  expect(updated.secret?.reveal() == replacement.reveal(), isTrue);
  expect(file.load().document.source == before.document.source, isTrue);
  final forgotten = await associations.forgetManaged(
    updated.record,
    slot,
    updated,
  );
  expect(forgotten.status, RecordCredentialStatus.noReference);
  expect(await credentials.contains(ref), isFalse);
  await settings.deleteRecord(forgotten.record);
  expect(File(file.filePath).existsSync(), isFalse);
}
