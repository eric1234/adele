import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final slot = RecordCredentialSlotId('managed-token');
  final type = RecordTypeDefinition(
    id: RecordTypeId('dev.example.lock.account'),
    owner: PluginId('dev.example.lock'),
    collection: RecordCollectionId('accounts'),
    collectionLabel: 'Accounts',
    label: 'Account',
    fields: [],
    credentialSlots: [
      RecordCredentialSlotDefinition(
        id: slot,
        label: 'Token',
        kind: RecordCredentialKind.managed,
      ),
    ],
  );
  late Directory temporary;
  late Directory state;
  late Directory lockDirectory;
  late _Storage storage;
  late GlobalSettingsService settings;
  late RecordCredentialService host;
  late RecordView record;

  (GlobalSettingsService, RecordCredentialService) owner(Directory stateRoot) {
    final owner = GlobalSettingsService(
      catalog: SettingsCatalog([]),
      records: RecordCatalog([type]),
      roots: PlatformStorageRoots(
        operatingSystem: 'linux',
        configurationRoot: '${temporary.path}/config',
        localStateRoot: stateRoot.path,
        localDataRoot: '${temporary.path}/data',
        cacheRoot: '${temporary.path}/cache',
      ),
    );
    final credentials = CredentialService(storage);
    final host = RecordCredentialService(
      settings: owner,
      credentials: credentials,
    );
    addTearDown(() async {
      await host.close();
      await owner.close();
      await credentials.close();
    });
    return (owner, host);
  }

  Matcher failure(RecordCredentialFailureKind kind) => throwsA(
    isA<RecordCredentialFailure>().having(
      (failure) => failure.kind,
      'kind',
      kind,
    ),
  );
  Future<int> probe(File file) async => (await Process.run('flock', [
    '--nonblock',
    '--conflict-exit-code',
    '73',
    file.path,
    'true',
  ])).exitCode;

  group(
    'managed association lock',
    () {
      setUp(() async {
        temporary = await Directory.systemTemp.createTemp('adele-lock-');
        addTearDown(() => temporary.delete(recursive: true));
        state = Directory('${temporary.path}/state #1');
        lockDirectory = Directory('${state.path}/managed-association-locks');
        storage = _Storage();
        (settings, host) = owner(state);
        record = await settings.createRecord(
          type.id,
          ConfigurationRecordId('work'),
          {},
        );
      });

      test(
        'aliases and rejected duplicates leave the holder and inode intact',
        () async {
          final alias = Link('${temporary.path}/aliased-state');
          await alias.create(state.path);
          final (otherSettings, other) = owner(Directory(alias.path));
          final ready = await host.attachManaged(
            record,
            slot,
            CredentialSecret('test-only-token'),
          );
          final same = (await otherSettings.loadRecords(
            type.collection,
          )).records.single;
          final reservation = await host.beginManagedMutation(
            ready.record,
            slot,
            ready,
          );
          final file = (await lockDirectory.list().single) as File;
          expect(file.uri.pathSegments.last, matches(r'^[a-f0-9]{64}\.lock$'));
          Future<String> identity() async =>
              (await Process.run('stat', [
                    '-c',
                    '%d:%i:%a:%s',
                    '--',
                    file.path,
                  ])).stdout
                  as String;
          final before = await identity();
          expect(before.trim(), endsWith(':600:0'));
          // Deliberately hide the inode so the kernel alone cannot produce
          // busy. A duplicate open through the alias would create a new file.
          final hidden = await file.rename('${temporary.path}/hidden');
          try {
            await expectLater(
              other.readManaged(same, slot),
              failure(RecordCredentialFailureKind.busy),
            );
            expect(await file.exists(), isFalse);
          } finally {
            await hidden.rename(file.path);
          }
          expect(await probe(file), 73);
          await host.confirmManagedNoEffect(reservation);
          expect(await probe(file), 0);
          await other.readManaged(same, slot);
          expect(await identity(), before);

          // A separate process holds this same inode until killed. No timer, second
          // Dart isolate, or inferred lock acquisition from existence of the file.
          final external = await Process.start('flock', [
            '--no-fork',
            file.path,
            'sh',
            '-c',
            r'printf "ready\n"; read -r line',
          ]);
          try {
            expect(
              await external.stdout
                  .transform(utf8.decoder)
                  .transform(const LineSplitter())
                  .first,
              'ready',
            );
            await expectLater(
              host.readManaged(ready.record, slot),
              failure(RecordCredentialFailureKind.busy),
            );
          } finally {
            external.kill(ProcessSignal.sigkill);
            await external.exitCode;
          }
          await host.readManaged(ready.record, slot);
          expect(await identity(), before);
        },
      );

      test('invalid authority creates no managed lock artifacts', () async {
        final (_, other) = owner(state);
        await expectLater(
          other.readManaged(record, slot),
          failure(RecordCredentialFailureKind.staleRecord),
        );
        await expectLater(
          host.readManaged(record, RecordCredentialSlotId('other')),
          failure(RecordCredentialFailureKind.invalidSlot),
        );
        expect(await lockDirectory.exists(), isFalse);
        expect(storage.calls, 0);
      });

      test(
        'rejects links, special files, and unexpected content without repair',
        () async {
          await host.readManaged(record, slot);
          final file = (await lockDirectory.list().single) as File;
          final target = await file.rename('${temporary.path}/target');
          final unavailable = failure(RecordCredentialFailureKind.unavailable);
          await Link(file.path).create(target.path);
          await expectLater(host.readManaged(record, slot), unavailable);
          await Link(file.path).delete();
          expect(
            (await Process.run('ln', [target.path, file.path])).exitCode,
            0,
          );
          await expectLater(host.readManaged(record, slot), unavailable);
          await file.delete();
          expect((await Process.run('mkfifo', [file.path])).exitCode, 0);
          await expectLater(host.readManaged(record, slot), unavailable);
          await file.delete();
          await target.rename(file.path);
          await file.writeAsString('not a lock');
          await expectLater(host.readManaged(record, slot), unavailable);
          expect(await file.readAsString(), 'not a lock');

          await file.delete();
          final elsewhere = await lockDirectory.rename(
            '${temporary.path}/elsewhere',
          );
          await Link(lockDirectory.path).create(elsewhere.path);
          await expectLater(host.readManaged(record, slot), unavailable);
          expect(await elsewhere.list().isEmpty, isTrue);
          expect(storage.calls, 0);
        },
      );
    },
    skip: !(Platform.isLinux && Abi.current() == Abi.linuxX64),
  );
}

final class _Storage implements CredentialStorageAdapter {
  String? _value;
  int calls = 0;
  @override
  Future<bool> contains(CredentialReference reference) async {
    calls++;
    return _value != null;
  }

  @override
  Future<String?> read(CredentialReference reference) async {
    calls++;
    return _value;
  }

  @override
  Future<void> write(
    CredentialReference reference,
    CredentialSecret secret,
  ) async {
    calls++;
    _value = secret.reveal();
  }

  @override
  Future<void> delete(CredentialReference reference) async {
    calls++;
    _value = null;
  }
}
