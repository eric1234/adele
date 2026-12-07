import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show IsolateNameServer;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_records.dart'
    show CapturedManagedObservation;
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_settings_host/adele_settings_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

const _owner = 'dev.example.startup';
const _type = '$_owner.account';
const _secret = 'startup-authority-secret-marker';
final _collection = RecordCollectionId('accounts');
final _slot = RecordCredentialSlotId('token');
final _managedSlot = RecordCredentialSlotId('session');

void main() {
  late Directory temporary;
  late PlatformStorageRoots roots;
  late PreparedPluginCatalog catalog;
  late PreparedPluginInstallation installation;
  late GlobalSettingsService settings;
  late CredentialService credentials;
  late RecordCredentialService service;
  late _Storage storage;

  GlobalSettingsService owner({
    PlatformStorageRoots? storageRoots,
    RecordCatalog? records,
  }) {
    final result = GlobalSettingsService(
      catalog: SettingsCatalog([]),
      records: records ?? catalog.records,
      roots: storageRoots ?? roots,
    );
    addTearDown(result.close);
    return result;
  }

  Future<PreparedPluginCatalog> prepare({bool legacy = false}) async {
    final installed = Directory(
      '${temporary.path}/${legacy ? 'legacy' : 'installed'}/probe',
    )..createSync(recursive: true);
    File('${installed.path}/backend.aot').writeAsStringSync('not executed');
    File('${installed.path}/records.json').writeAsStringSync(
      jsonEncode({
        'schemaVersion': 1,
        'recordTypes': [
          for (final type in [_type, '$_owner.other'])
            {
              'id': type,
              'collection': 'accounts',
              'collectionLabel': 'Accounts',
              'label': 'Account',
              if (type == '$_owner.other') 'filenameField': 'name',
              'credentialSlots': [
                for (final slot in ['token', 'other'])
                  {'id': slot, 'label': slot, 'kind': 'secret-text'},
                if (type == _type)
                  {
                    'id': _managedSlot.value,
                    'label': 'Session',
                    'kind': legacy ? 'secret-text' : 'managed',
                  },
              ],
              'fields': [
                {
                  'id': 'name',
                  'label': 'Name',
                  'type': 'string',
                  'required': true,
                },
              ],
            },
        ],
      }),
    );
    File('${installed.path}/adele_plugin.installation.json').writeAsStringSync(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {'id': _owner, 'version': '1', 'displayName': 'Probe'},
        'recordsSchema': 'records.json',
        'components': {
          'backend': {
            'artifact': 'backend.aot',
            'consumesRecordTypes': [_type, '$_owner.other'],
            'consumesCredentialSlots': [
              {
                'recordType': _type,
                'slots': ['token', if (legacy) _managedSlot.value],
              },
            ],
            if (!legacy)
              'managesCredentialSlots': [
                {
                  'recordType': _type,
                  'slots': [_managedSlot.value],
                },
              ],
          },
        },
      }),
    );
    final prepared = await PreparedPluginCatalog.discover(
      installed.parent.path,
    );
    expect(prepared.issues, isEmpty);
    return prepared;
  }

  setUp(() async {
    temporary = Directory.systemTemp.createTempSync('adele-startup-authority-');
    addTearDown(() => temporary.deleteSync(recursive: true));
    catalog = await prepare();
    installation = catalog.installations.single;
    roots = PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${temporary.path}/config',
      localStateRoot: '${temporary.path}/state',
      localDataRoot: '${temporary.path}/data',
      cacheRoot: '${temporary.path}/cache',
    );
    settings = owner();
    storage = _Storage();
    credentials = CredentialService(storage);
    addTearDown(credentials.close);
    service = RecordCredentialService(
      settings: settings,
      credentials: credentials,
    );
    addTearDown(service.close);
  });

  Future<RecordView> create(String id, {bool attach = true}) async {
    final record = await settings.createRecord(
      RecordTypeId(_type),
      ConfigurationRecordId(id),
      {'name': id},
    );
    if (!attach) return record;
    return (await service.attach(
      record,
      _slot,
      CredentialSecret(_secret),
    )).record;
  }

  Future<StartupRecordsView> capture() =>
      settings.loadStartupRecords(catalog, installation);

  Future<String> read(
    StartupRecordsView view, {
    String collection = 'accounts',
    String type = _type,
    String id = 'first',
    String slot = 'token',
    void Function()? validate,
    RecordCredentialService? reader,
  }) => (reader ?? service).readStartupCredential(
    view,
    collection: collection,
    recordType: type,
    recordId: id,
    slot: slot,
    validateGeneration: validate ?? () {},
  );

  File file(String id) => File('${roots.configurationRoot}/accounts/$id.toml');

  PlatformStorageRoots atConfiguration(String path) => PlatformStorageRoots(
    operatingSystem: Platform.operatingSystem,
    configurationRoot: path,
    localStateRoot: roots.localStateRoot,
    localDataRoot: roots.localDataRoot,
    cacheRoot: roots.cacheRoot,
  );

  RecordCredentialService coordinate(GlobalSettingsService owner) {
    final result = RecordCredentialService(
      settings: owner,
      credentials: credentials,
    );
    addTearDown(result.close);
    return result;
  }

  Future<CapturedManagedObservation> managed(
    StartupRecordsView view, {
    void Function()? validate,
    String? slot,
    RecordCredentialService? reader,
    String id = 'first',
    bool reconcile = false,
  }) => (reader ?? service).observeManagedCredential(
    view,
    collection: 'accounts',
    recordType: _type,
    recordId: id,
    slot: slot ?? _managedSlot.value,
    reconcile: reconcile,
    validateGeneration: validate ?? () {},
  );

  Matcher managedFailure(AdeleManagedCredentialFailureKind kind) => throwsA(
    isA<AdeleManagedCredentialFailure>().having((e) => e.kind, 'kind', kind),
  );

  test('startup managed capture requires the exact prepared grant', () async {
    final rediscovered = await prepare();
    for (final target in [installation, rediscovered.installations.single]) {
      // First pair crosses catalog identity; the second has matching names but
      // not the declaration objects owned by this Settings worker.
      await expectLater(
        service.captureStartupManagedConfiguration(rediscovered, target),
        throwsArgumentError,
      );
    }
    final manual = await prepare(legacy: true);
    final manualOwner = coordinate(owner(records: manual.records));
    await expectLater(
      manualOwner.captureStartupManagedConfiguration(
        manual,
        manual.installations.single,
      ),
      throwsA(
        isA<AdeleCredentialFailure>().having(
          (failure) => failure.kind,
          'kind',
          AdeleCredentialFailureKind.notAuthorized,
        ),
      ),
    );
    expect(storage.calls, 0);
    expect(Directory(roots.configurationRoot).existsSync(), isFalse);
  });

  test(
    'managed bridge rejects ordinary startup, display or foreign authority',
    () async {
      final edit = await create('first');
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final calls = storage.calls;
      for (final view in [
        await capture(),
        await settings.loadCurrentRecords(catalog, installation),
        StartupRecordsView.fromProjection(
          catalog,
          installation,
          records: live.records,
        ),
      ]) {
        await expectLater(
          managed(view),
          managedFailure(AdeleManagedCredentialFailureKind.notAuthorized),
        );
      }
      await expectLater(
        managed(live, slot: 'token'),
        managedFailure(AdeleManagedCredentialFailureKind.notAuthorized),
      );
      await expectLater(
        managed(live, id: 'absent'),
        managedFailure(AdeleManagedCredentialFailureKind.notAuthorized),
      );
      await expectLater(
        managed(live, reader: coordinate(owner())),
        managedFailure(AdeleManagedCredentialFailureKind.notAuthorized),
      );
      await expectLater(
        managed(live, reader: coordinate(settings)),
        managedFailure(AdeleManagedCredentialFailureKind.notAuthorized),
      );
      final initial = await managed(live);
      expect(initial.state, 'notConfigured');
      expect(initial.payload, isNull);
      expect(storage.calls, calls);
      await service.releaseStartupRecords(live);
      await expectLater(
        initial.attach('initial'),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      // Capturing, observing absence and releasing cannot revoke UI authority.
      await settings.updateRecord(edit, {'name': 'Edited'});
      expect(storage.calls, calls);
    },
    skip: !Platform.isLinux,
  );

  test(
    'captured managed transitions do not publish an edit baseline or follow a changed reference',
    () async {
      final edit = await create('first');
      final sibling = await create('sibling');
      final before = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final empty = await managed(before);
      await empty.attach('initial');
      await expectLater(
        managed(before),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      await expectLater(
        settings.updateRecord(edit, edit.values),
        throwsA(isA<ConfigurationConflictException>()),
      );
      await settings.updateRecord(sibling, {'name': 'Still editable'});
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final ready = await managed(live);
      // Ordinary enumeration neither mints nor retires this capture's baseline.
      final ui = (await settings.loadRecords(
        _collection,
      )).records.firstWhere((r) => r.id == edit.id);
      final bytes = file('first').readAsBytesSync();
      final reservation = await ready.beginMutation();
      await reservation.commit('next');
      final current = await managed(live);
      expect(current.payload == 'next', isTrue);
      expect(await read(live), _secret);
      expect(file('first').readAsBytesSync(), bytes);
      await expectLater(
        ready.beginMutation(),
        managedFailure(AdeleManagedCredentialFailureKind.staleObservation),
      );
      await settings.updateRecord(
        ui,
        ui.values,
      ); // Even a host-managed no-op fences this file epoch.
      expect(
        () => current.validatePublication(),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      final fresh = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      await (await managed(fresh)).forget();
      await expectLater(
        managed(fresh),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      expect(
        (await managed(
          await service.captureCurrentConfiguration(catalog, installation),
        )).state,
        'notConfigured',
      );
    },
    skip: !Platform.isLinux,
  );

  test(
    'retirement after conditional Attach leaves its reference but cannot start keyring creation',
    () async {
      await create('first', attach: false);
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final selected = await managed(
        live,
        validate: () {
          if (file('first').readAsStringSync().contains('cred_')) {
            throw const AdeleCredentialFailure(
              AdeleCredentialFailureKind.generationUnavailable,
            );
          }
        },
      );
      final calls = storage.calls;
      await expectLater(
        selected.attach('initial'),
        managedFailure(AdeleManagedCredentialFailureKind.generationUnavailable),
      );
      expect(storage.calls, calls);
      await expectLater(
        managed(live),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      final next = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final missing = await managed(next);
      expect(missing.state, 'missingLocally');
      await missing.establish('chosen');
      expect((await managed(next)).payload == 'chosen', isTrue);
    },
    skip: !Platform.isLinux,
  );

  test(
    'byte-identical file replacement during a captured transition prevents native write',
    () async {
      await service.attachManaged(
        await create('first'),
        _managedSlot,
        CredentialSecret('initial'),
      );
      await create('sibling');
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      final ready = await managed(live);
      final writes = storage.writes;
      storage.blockRead();
      final beginning = ready.beginMutation();
      final rejected = expectLater(
        beginning,
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      await storage.entered!.future;
      final target = file('first');
      final replacement = File('${target.path}.replacement')
        ..writeAsBytesSync(target.readAsBytesSync());
      replacement.renameSync(target.path);
      storage.unblockRead();
      await rejected;
      expect(storage.writes, writes);
      final calls = storage.calls;
      await expectLater(
        managed(live),
        managedFailure(AdeleManagedCredentialFailureKind.staleConfiguration),
      );
      expect(storage.calls, calls);
      expect(await read(live, id: 'sibling'), _secret);
    },
    skip: !Platform.isLinux,
  );

  test(
    'live capture uses fresh genuine worker authority, not observation',
    () async {
      var first = await create('first');
      await create('sibling');
      final original = await capture();
      first = await settings.updateRecord(first, {'name': 'Edited'});
      first = (await service.replace(
        first,
        _slot,
        CredentialSecret('replacement'),
      )).record;
      await create('new');
      final before = storage.calls;
      final observation = await settings.loadCurrentRecords(
        catalog,
        installation,
      );
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      expect(storage.calls, before);
      expect(live.records, observation.records);
      expect(live.records.first['values'], {'name': 'Edited'});
      await expectLater(
        read(observation),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      await expectLater(
        read(original),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      await expectLater(
        read(original, id: 'new'),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      expect(await read(live), 'replacement');
      expect(await read(live, id: 'new'), _secret);
      expect(await read(original, id: 'sibling'), _secret);
      final copied = StartupRecordsView.fromProjection(
        catalog,
        installation,
        records: live.records,
      );
      await expectLater(
        read(copied),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      await service.releaseStartupRecords(live);
      await expectLater(
        read(live),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(await read(original, id: 'sibling'), _secret);
    },
    skip: !Platform.isLinux,
  );

  for (final retiring in ['coordinator', 'settings', 'both']) {
    test(
      '$retiring fences and drains a pending live worker capture',
      () async {
        final first = await create('first');
        storage.blockRead();
        final replacing = service.replace(
          first,
          _slot,
          CredentialSecret('replacement'),
        );
        await storage.entered!.future;
        final capturing = service.captureCurrentConfiguration(
          catalog,
          installation,
        );
        final rejected = expectLater(
          capturing,
          _failure(AdeleCredentialFailureKind.generationUnavailable),
        );
        var drained = false;
        final closing = (switch (retiring) {
          'coordinator' => service.close(),
          'settings' => settings.close(),
          _ => Future.wait([service.close(), settings.close()]),
        }).then((_) => drained = true);
        await expectLater(
          service.captureCurrentConfiguration(catalog, installation),
          _failure(AdeleCredentialFailureKind.generationUnavailable),
        );
        expect(drained, isFalse);
        storage.unblockRead();
        await replacing;
        await rejected;
        await closing;
        expect(drained, isTrue);
      },
      skip: !Platform.isLinux,
    );
  }

  test(
    'exact capture is nonsecret and reads only its opted-in member and slot',
    () async {
      await create('first');
      await create('second');
      final before = storage.calls;
      final view = await capture();
      expect(storage.calls, before);
      expect(jsonEncode(view.records), isNot(contains(_secret)));
      expect(jsonEncode(view.records), isNot(contains('cred_')));
      expect(await read(view), _secret);
      expect(await read(view, id: 'second'), _secret);
      for (final request in [
        () => read(view, collection: 'other'),
        () => read(view, type: '$_owner.other'),
        () => read(view, id: 'absent'),
        () => read(view, slot: 'other'),
        () => read(view, id: '../first'),
      ]) {
        await expectLater(
          request(),
          _failure(AdeleCredentialFailureKind.notAuthorized),
        );
      }
      final forged = StartupRecordsView.fromProjection(
        catalog,
        installation,
        records: view.records,
      );
      await expectLater(
        read(forged),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      final other = RecordCredentialService(
        settings: owner(),
        credentials: credentials,
      );
      addTearDown(other.close);
      await expectLater(
        read(view, reader: other),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      final after = await capture();
      await service.releaseStartupRecords(view);
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(await read(after), _secret);
    },
    skip: !Platform.isLinux,
  );

  test(
    'a legacy grant cannot authorize a worker-managed slot, even with a valid manual envelope',
    () async {
      await create('first');
      final legacy = await prepare(legacy: true);
      final legacyInstallation = legacy.installations.single;
      final legacySettings = owner(records: legacy.records);
      final legacyService = coordinate(legacySettings);
      final record = (await legacySettings.loadRecords(
        _collection,
      )).records.single;
      await legacyService.attach(
        record,
        _managedSlot,
        CredentialSecret('legacy-$_secret'),
      );
      final valid = await legacySettings.loadStartupRecords(
        legacy,
        legacyInstallation,
      );
      expect(
        await read(valid, slot: _managedSlot.value, reader: legacyService),
        'legacy-$_secret',
      );

      final probe = _LegacyGrantProbe(roots: roots, records: catalog.records);
      addTearDown(probe.close);
      final reader = coordinate(probe);
      await probe.loadRecords(_collection); // Pin the worker's real slot kinds.
      probe.legacyDeclarations = legacy.records;
      final calls = storage.calls;
      for (final captureLegacy in [
        () => probe.loadStartupRecords(legacy, legacyInstallation),
        () => reader.captureCurrentConfiguration(legacy, legacyInstallation),
      ]) {
        await expectLater(
          captureLegacy().then(
            (view) => read(view, slot: _managedSlot.value, reader: reader),
          ),
          _failure(AdeleCredentialFailureKind.notAuthorized),
        );
      }
      expect(storage.calls, calls);
    },
    skip: !Platform.isLinux,
  );

  test(
    'matching manual selectors cannot deliver a managed envelope after a slot kind change',
    () async {
      final managed = await service.attachManaged(
        await create('first'),
        _managedSlot,
        CredentialSecret('managed-$_secret'),
      );
      expect(managed.status, RecordCredentialStatus.stored);
      final current = await capture();
      final copy = StartupRecordsView.fromProjection(
        catalog,
        installation,
        records: current.records,
      );
      final calls = storage.calls;
      for (final view in [current, copy]) {
        await expectLater(
          read(view, slot: _managedSlot.value),
          _failure(AdeleCredentialFailureKind.notAuthorized),
        );
      }
      expect(storage.calls, calls);

      // Same keyring and TOML, and the same owner/type/record/slot/reference.
      // Only the expected kind has changed; the payload fits the manual bound.
      final legacy = await prepare(legacy: true);
      final legacySettings = owner(records: legacy.records);
      final reader = coordinate(legacySettings);
      final view = await legacySettings.loadStartupRecords(
        legacy,
        legacy.installations.single,
      );
      expect(await read(view, reader: reader), _secret);
      final mutations = (storage.writes, storage.deletes);
      final beforeRead = storage.calls;
      await expectLater(
        read(view, slot: _managedSlot.value, reader: reader),
        _failure(AdeleCredentialFailureKind.invalidCredentialBinding),
      );
      expect(storage.calls, greaterThan(beforeRead));
      expect((storage.writes, storage.deletes), mutations);
    },
    skip: !Platform.isLinux,
  );

  for (final transition in [
    'establish',
    'replace',
    'commit',
    'no-effect',
    'recover',
  ]) {
    test(
      'managed $transition keeps manual captures, TOML and edit revision',
      () async {
        final manual = await create('first');
        final manualRef = storage.values.keys.single;
        final initial = await service.attachManaged(
          manual,
          _managedSlot,
          CredentialSecret('initial'),
        );
        final originalEdit = initial.record;
        final managedRef = storage.values.keys.singleWhere(
          (ref) => ref != manualRef,
        );
        final bytes = file('first').readAsBytesSync();
        final modified = file('first').lastModifiedSync();
        final startup = await capture();
        final live = await service.captureCurrentConfiguration(
          catalog,
          installation,
        );
        if (transition == 'establish') storage.values.remove(managedRef);
        final prior = await service.readManaged(originalEdit, _managedSlot);
        expect(
          prior.status,
          transition == 'establish'
              ? RecordCredentialStatus.missingLocal
              : RecordCredentialStatus.stored,
        );
        final replacement = CredentialSecret('rotated');
        final ManagedCredentialObservation next;
        switch (transition) {
          case 'establish':
            next = await service.establishManagedLocal(
              originalEdit,
              _managedSlot,
              replacement,
            );
          case 'replace':
            next = await service.replaceManaged(
              originalEdit,
              _managedSlot,
              prior,
              replacement,
            );
          default:
            final reservation = await service.beginManagedMutation(
              originalEdit,
              _managedSlot,
              prior,
            );
            expect(await read(startup) == _secret, isTrue);
            expect(await read(live) == _secret, isTrue);
            if (transition == 'commit') {
              next = await service.commitManagedMutation(
                reservation,
                replacement,
              );
            } else if (transition == 'no-effect') {
              next = await service.confirmManagedNoEffect(reservation);
            } else {
              await service.abandonManagedMutation(reservation);
              final interrupted = await service.observeInterruptedManaged(
                originalEdit,
                _managedSlot,
              );
              next = await service.recoverManaged(
                originalEdit,
                _managedSlot,
                interrupted,
                replacement,
              );
            }
        }
        expect(next.status, RecordCredentialStatus.stored);
        expect(next.revision, isNot(initial.revision));
        expect(storage.values.keys, unorderedEquals([manualRef, managedRef]));
        final persisted = await service.readManaged(originalEdit, _managedSlot);
        expect(
          persisted.secret?.reveal() ==
              (transition == 'no-effect' ? 'initial' : 'rotated'),
          isTrue,
        );
        expect(persisted.revision, next.revision);
        expect(file('first').readAsBytesSync(), bytes);
        expect(file('first').lastModifiedSync(), modified);
        expect(await read(startup), _secret);
        expect(await read(live), _secret);
        final edited = await settings.updateRecord(originalEdit, {
          'name': 'After rotation',
        });
        expect(edited.values['name'], 'After rotation');
      },
      skip: !Platform.isLinux,
    );
  }

  test(
    'managed attach and forget retire the manual capture and edit revision only for the changed record',
    () async {
      final original = await create('first');
      await create('second');
      Future<void> expectRetired(
        StartupRecordsView view,
        RecordView edit,
      ) async {
        final calls = storage.calls;
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.staleConfiguration),
        );
        expect(storage.calls, calls);
        await expectLater(
          settings.updateRecord(edit, edit.values),
          throwsA(isA<ConfigurationConflictException>()),
        );
        expect(await read(view, id: 'second'), _secret);
      }

      final beforeAttach = await capture();
      expect(await read(beforeAttach), _secret);
      final attached = await service.attachManaged(
        original,
        _managedSlot,
        CredentialSecret('managed'),
      );
      await expectRetired(beforeAttach, original);
      final beforeForget = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      expect(await read(beforeForget), _secret);
      final forgotten = await service.forgetManaged(
        attached.record,
        _managedSlot,
        attached,
      );
      expect(forgotten.status, RecordCredentialStatus.noReference);
      await expectRetired(beforeForget, attached.record);
      // Returning to the initial set of references does not revive its grant.
      await expectLater(
        read(beforeAttach),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(await read(await capture()), _secret);
    },
    skip: !Platform.isLinux,
  );

  test(
    'current reads neither refresh nor acquire startup credential authority',
    () async {
      final first = await create('first');
      await create('unchanged');
      final startup = await capture();
      final before = storage.calls;
      final initial = await settings.loadCurrentRecords(catalog, installation);
      expect(initial.records, startup.records);
      expect(storage.calls, before);
      await expectLater(
        read(initial),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      await settings.releaseStartupRecords(initial);
      expect(await read(startup), _secret);

      await settings.updateRecord(first, {'name': 'Edited'});
      await create('new');
      final calls = storage.calls;
      final current = await settings.loadCurrentRecords(catalog, installation);
      expect(current.records.map((record) => record['id']), [
        'first',
        'new',
        'unchanged',
      ]);
      expect(current.records.first['values'], {'name': 'Edited'});
      expect(startup.records.first['values'], {'name': 'first'});
      expect(initial.records, startup.records);
      await settings.releaseStartupRecords(current);
      await expectLater(
        read(startup),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      await expectLater(
        read(startup, id: 'new'),
        _failure(AdeleCredentialFailureKind.notAuthorized),
      );
      for (final id in ['first', 'new', 'unchanged']) {
        await expectLater(
          read(current, id: id),
          _failure(AdeleCredentialFailureKind.notAuthorized),
        );
      }
      expect(storage.calls, calls);
      expect(await read(startup, id: 'unchanged'), _secret);
      final fresh = await capture();
      expect(await read(fresh), _secret);
      expect(await read(fresh, id: 'new'), _secret);
      await service.releaseStartupRecords(startup);
      await settings.loadCurrentRecords(catalog, installation);
      await expectLater(
        read(startup, id: 'unchanged'),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(await read(fresh, id: 'unchanged'), _secret);
    },
    skip: !Platform.isLinux,
  );

  test(
    'missing reference and local absence are distinct and never repaired',
    () async {
      final record = await create('first', attach: false);
      var view = await capture();
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.notConfigured),
      );
      expect(storage.calls, 0);
      await service.attach(record, _slot, CredentialSecret(_secret));
      view = await capture();
      storage.values.clear();
      final bytes = file('first').readAsBytesSync();
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.missingLocally),
      );
      expect(file('first').readAsBytesSync(), bytes);
      expect(storage.writes, 1);
      expect(storage.deletes, 0);
    },
    skip: !Platform.isLinux,
  );

  test(
    'storage and envelope failures are distinct, bounded and redacted',
    () async {
      await create('first');
      final view = await capture();
      storage.readFailure = const CredentialFailure(
        CredentialFailureKind.unavailable,
      );
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.storageUnavailable),
      );
      storage.readFailure = StateError(_secret);
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.credentialAccessFailed),
      );
      storage.readFailure = null;
      final reference = storage.values.keys.single;
      final original = storage.values[reference]!;
      final binding = jsonDecode(original) as Map<String, dynamic>;
      for (final key in [
        'owner',
        'type',
        'collection',
        'record',
        'slot',
        'reference',
        'kind',
        'secret',
      ]) {
        storage.values[reference] = jsonEncode({
          ...binding,
          key: key == 'secret' ? '' : 'wrong',
        });
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.invalidCredentialBinding),
        );
      }
      for (final invalid in [
        'not-json-$_secret',
        jsonEncode({...binding, 'extra': true}),
        jsonEncode({...binding, 'revision': 'rev_${'0' * 32}'}),
        '{"kind":"managed",${original.substring(1)}',
        '\ufeff$original',
        // Good bindings under the host capacity but above manual record policy.
        original.padRight(2561),
        jsonEncode({...binding, 'secret': '"' * 1300}),
      ]) {
        storage.values[reference] = invalid;
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.invalidCredentialBinding),
        );
        expect(storage.values[reference] == invalid, isTrue);
      }
      expect(storage.writes, 1);
      expect(storage.deletes, 0);
      storage.values[reference] = original.padRight(2560);
      expect(await read(view), _secret);
      // JSON-looking text and a payload BOM are data, not envelope syntax.
      const opaque = '\ufeff{"secret":null,"secret":1} $_secret';
      storage.values[reference] = jsonEncode({...binding, 'secret': opaque});
      expect(await read(view) == opaque, isTrue);
    },
    skip: !Platform.isLinux,
  );

  test(
    'read never clears uncertain mutation and does not access OS for it',
    () async {
      final record = await create('first');
      storage.failWrite = true;
      await expectLater(
        service.replace(record, _slot, CredentialSecret('replacement')),
        throwsA(isA<RecordCredentialFailure>()),
      );
      final reference = storage.values.keys.single;
      expect(credentials.requiresReconciliation(reference), isTrue);
      final view = await capture();
      final calls = storage.calls;
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.reconciliationRequired),
      );
      expect(storage.calls, calls);
      expect(credentials.requiresReconciliation(reference), isTrue);
    },
    skip: !Platform.isLinux,
  );

  test(
    'same-reference replacement through another owner invalidates capture',
    () async {
      await create('first');
      final view = await capture();
      final before = file('first').readAsBytesSync();
      final modified = file('first').lastModifiedSync();
      final otherSettings = owner();
      final other = RecordCredentialService(
        settings: otherSettings,
        credentials: credentials,
      );
      addTearDown(other.close);
      final record = (await otherSettings.loadRecords(
        _collection,
      )).records.single;
      await other.replace(record, _slot, CredentialSecret('replacement'));
      expect(file('first').readAsBytesSync(), before);
      expect(file('first').lastModifiedSync(), modified);
      final calls = storage.calls;
      await expectLater(
        read(view),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(storage.calls, calls);
      expect(await read(await capture()), 'replacement');
    },
    skip: !Platform.isLinux,
  );

  test(
    'rename during an OS read retires the old capture, not the association',
    () async {
      await create('first');
      await create('second');
      final old = await capture();
      final bindings = Map.of(storage.values);
      storage.blockRead();
      final rejected = expectLater(
        read(old),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      await storage.entered!.future;
      try {
        file('first').renameSync(file('work-account').path);
      } finally {
        storage.unblockRead();
      }
      await rejected;
      final calls = storage.calls;
      final live = await service.captureCurrentConfiguration(
        catalog,
        installation,
      );
      expect(live.records, old.records);
      await expectLater(
        read(old),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(storage.calls, calls);
      expect(await read(live), _secret);
      expect(await read(old, id: 'second'), _secret);
      expect(storage.values, bindings);
      expect(file('first').existsSync(), isFalse);
    },
    skip: !Platform.isLinux,
  );

  test(
    'preflight rejection preserves the existing credential capture',
    () async {
      final record = await create('first');
      final snapshot = await capture();
      final calls = storage.calls;
      await expectLater(
        service.attach(record, _slot, CredentialSecret('not-stored')),
        throwsA(
          isA<RecordCredentialFailure>().having(
            (e) => e.preservesApplyState,
            'prewrite rejection',
            isTrue,
          ),
        ),
      );
      await expectLater(
        service.replace(record, _slot, CredentialSecret('"' * 1300)),
        throwsA(
          isA<RecordCredentialFailure>()
              .having(
                (e) => e.kind,
                'kind',
                RecordCredentialFailureKind.invalidSecret,
              )
              .having(
                (e) => e.preservesApplyState,
                'prewrite rejection',
                isTrue,
              ),
        ),
      );
      expect(storage.calls, calls);
      expect(await read(snapshot), _secret);
      expect(storage.writes, 1);
    },
    skip: !Platform.isLinux,
  );

  test(
    'symlink-root owners share same-reference mutation epochs after rename',
    () async {
      await create('first');
      await create('second');
      final renamed = file('first').renameSync(file('work-account').path);
      final snapshot = await capture();
      final before = renamed.readAsBytesSync();
      final alias = Link('${temporary.path}/alias')
        ..createSync(roots.configurationRoot);
      final aliasSettings = owner(storageRoots: atConfiguration(alias.path));
      final aliasService = coordinate(aliasSettings);
      final record = (await aliasSettings.loadRecords(
        _collection,
      )).records.singleWhere((record) => record.id.value == 'first');
      await aliasService.replace(
        record,
        _slot,
        CredentialSecret('alias-replacement'),
      );
      expect(renamed.readAsBytesSync(), before);
      expect(file('first').existsSync(), isFalse);
      final calls = storage.calls;
      await expectLater(
        read(snapshot),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(storage.calls, calls);
      expect(await read(snapshot, id: 'second'), _secret);
      expect(await read(await capture()), 'alias-replacement');
    },
    skip: !Platform.isLinux,
  );

  test(
    'retargeted root aliases never reuse a cached canonical mutation key',
    () async {
      await create('first');
      final original = await capture();
      final alias = Link('${temporary.path}/alias')
        ..createSync(roots.configurationRoot);
      final aliasSettings = owner(storageRoots: atConfiguration(alias.path));
      final aliasService = coordinate(aliasSettings);
      final oldAlias = await aliasSettings.loadStartupRecords(
        catalog,
        installation,
      );
      final otherSettings = owner(
        storageRoots: atConfiguration('${temporary.path}/other-config'),
      );
      final otherService = coordinate(otherSettings);
      final otherRecord = await otherSettings.createRecord(
        RecordTypeId(_type),
        ConfigurationRecordId('first'),
        {'name': 'other'},
      );
      await otherService.attach(
        otherRecord,
        _slot,
        CredentialSecret('other-secret'),
      );
      final otherCapture = await otherSettings.loadStartupRecords(
        catalog,
        installation,
      );
      alias.updateSync('${temporary.path}/other-config');
      final record = (await aliasSettings.loadRecords(
        _collection,
      )).records.single;
      await aliasService.replace(
        record,
        _slot,
        CredentialSecret('retargeted-replacement'),
      );
      await expectLater(
        read(oldAlias, reader: aliasService),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      await expectLater(
        read(otherCapture, reader: otherService),
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      expect(await read(original), _secret);
      expect(
        await read(
          await aliasSettings.loadStartupRecords(catalog, installation),
          reader: aliasService,
        ),
        'retargeted-replacement',
      );
    },
    skip: !Platform.isLinux,
  );

  test(
    'external equal-byte recreation and edit-restore retire startup only',
    () async {
      var record = await create('first');
      for (final recreate in [true, false]) {
        final view = await capture();
        final bytes = file('first').readAsBytesSync();
        final modified = file('first').lastModifiedSync();
        if (recreate) {
          file('first').deleteSync();
        } else {
          file('first').writeAsStringSync('temporary edit');
        }
        file('first').writeAsBytesSync(bytes);
        file('first').setLastModifiedSync(modified);
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.staleConfiguration),
        );
        record = await settings.updateRecord(record, record.values);
        expect(await read(await capture()), _secret);
      }
    },
    skip: !Platform.isLinux,
  );

  test(
    'UI reload/read do not retire startup and startup does not retire UI',
    () async {
      var first = await create('first');
      final second = await create('second');
      final view = await capture();
      expect(await read(view), _secret);
      await settings.updateRecord(second, {'name': 'Updated sibling'});
      expect(await read(view), _secret);
      await service.releaseStartupRecords(await capture());
      first = await settings.updateRecord(first, first.values);
      final fresh = await capture();
      await settings.loadRecords(_collection);
      expect(await read(fresh), _secret);
      expect(first.values, {'name': 'first'});
    },
    skip: !Platform.isLinux,
  );

  test(
    'gated read allows UI work and rejects concurrent edit before publication',
    () async {
      final record = await create('first');
      await create('second');
      final view = await capture();
      storage.blockRead();
      final reading = read(view);
      final rejected = expectLater(
        reading,
        _failure(AdeleCredentialFailureKind.staleConfiguration),
      );
      await storage.entered!.future;
      await settings.load().timeout(const Duration(seconds: 5));
      await settings
          .updateRecord(record, {'name': 'changed'})
          .timeout(const Duration(seconds: 5));
      final unrelated = await capture().timeout(const Duration(seconds: 5));
      expect(unrelated.records, hasLength(2));
      storage.unblockRead();
      await rejected;
      expect(await read(unrelated, id: 'second'), _secret);
    },
    skip: !Platform.isLinux,
  );

  test(
    'invalid create leaves the observed edit and credential authority intact',
    () async {
      final first = await create('first');
      final captured = await capture();
      final type = RecordTypeId('$_owner.other');
      // Both the old ID-based path and the valid candidate below coincide
      // with a captured location. Neither validation failure may fence it.
      await expectLater(
        settings.createRecord(type, first.id, {'name': '!!!'}),
        throwsA(isA<InvalidRecordValue>()),
      );
      await expectLater(
        settings.createRecord(type, first.id, {'name': 'First', 'extra': 0}),
        throwsA(isA<ConfigurationRecordFormatException>()),
      );
      expect(await read(captured), _secret);
      expect((await settings.updateRecord(first, first.values)).id, first.id);
    },
    skip: !Platform.isLinux,
  );

  for (final mutation in [
    'ordinary edit',
    'same-reference replacement',
    'reused filename',
    'reused derived filename',
  ]) {
    test(
      '$mutation after worker postcheck fences root publication',
      () async {
        await create('first');
        await create('second');
        final renamed = file('first').renameSync(file('work-account').path);
        final record = (await settings.loadRecords(_collection)).records.first;
        final view = await capture();
        final parentZone = Zone.current;
        final postchecked = Completer<void>();
        final continuations = <void Function()>[];
        var pause = false;
        var parked = false;
        var checks = 0;
        final reading = runZoned(
          () => read(
            view,
            validate: () {
              // The ninth generation check follows the completed serial postcheck.
              // Pause only the read's continuation, not the worker event listener.
              if (++checks == 9) {
                pause = true;
              }
            },
          ),
          zoneSpecification: ZoneSpecification(
            registerUnaryCallback: <R, T>(self, parent, zone, callback) =>
                parent.registerUnaryCallback(zone, (T value) {
                  if (pause && !parked) {
                    parked = true;
                    continuations.add(() => zone.runUnary(callback, value));
                    parentZone.run(() => postchecked.complete());
                    return null as R;
                  }
                  return callback(value);
                }),
          ),
        );
        final rejected = expectLater(
          reading,
          _failure(AdeleCredentialFailureKind.staleConfiguration),
        );
        try {
          await postchecked.future.timeout(const Duration(seconds: 5));
          if (mutation == 'ordinary edit') {
            await settings
                .updateRecord(record, {'name': 'edited'})
                .timeout(const Duration(seconds: 5));
          } else if (mutation == 'same-reference replacement') {
            await service
                .replace(record, _slot, CredentialSecret('replacement'))
                .timeout(const Duration(seconds: 5));
          } else {
            // The external rename alone races an already completed postcheck.
            // But the host's creation at that exact physical path must fence
            // publication, even though its new semantic ID is different.
            renamed.renameSync(file('moved-again').path);
            if (mutation == 'reused filename') {
              await create('work-account', attach: false);
            } else {
              await settings.createRecord(
                RecordTypeId('$_owner.other'),
                ConfigurationRecordId('replacement'),
                {'name': 'Work / Account'},
              );
              expect(file('work-account').existsSync(), isTrue);
              expect(file('replacement').existsSync(), isFalse);
            }
          }
        } finally {
          pause = false;
          for (final continuation in continuations) {
            continuation();
          }
        }
        await rejected;
        expect(await read(view, id: 'second'), _secret);
      },
      skip: !Platform.isLinux,
    );
  }

  test(
    'generation validation fences admission and late OS completion',
    () async {
      await create('first');
      final view = await capture();
      var live = false;
      void validate() {
        if (!live) throw StateError(_secret);
      }

      final calls = storage.calls;
      await expectLater(
        read(view, validate: validate),
        _failure(AdeleCredentialFailureKind.generationUnavailable),
      );
      expect(storage.calls, calls);
      live = true;
      storage.blockRead();
      final reading = read(view, validate: validate);
      final rejected = expectLater(
        reading,
        _failure(AdeleCredentialFailureKind.generationUnavailable),
      );
      await storage.entered!.future;
      live = false;
      storage.unblockRead();
      await rejected;
    },
    skip: !Platform.isLinux,
  );

  for (final conflictingName in ['FIRST', 'duplicate']) {
    test(
      '$conflictingName ambiguity permanently retires only the captured member',
      () async {
        await create('first');
        await create('second');
        final view = await capture();
        final alias = file('first').copySync(file(conflictingName).path);
        final callsBeforeConflict = storage.calls;
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.staleConfiguration),
        );
        final partial = await capture();
        expect(partial.records.single['id'], 'second');
        expect(
          partial.diagnostics.map((item) => item.fileName),
          unorderedEquals(['first.toml', '$conflictingName.toml']),
        );
        await expectLater(
          read(partial),
          _failure(AdeleCredentialFailureKind.notAuthorized),
        );
        expect(storage.calls, callsBeforeConflict);
        alias.deleteSync();
        final calls = storage.calls;
        await expectLater(
          read(view),
          _failure(AdeleCredentialFailureKind.staleConfiguration),
        );
        expect(storage.calls, calls);
        expect(await read(view, id: 'second'), _secret);
        expect(await read(await capture()), _secret);
      },
      skip: !Platform.isLinux,
    );
  }

  test(
    'retirement while queued prevents a second native read',
    () async {
      await create('first');
      final view = await capture();
      final reference = storage.values.keys.single;
      storage.blockRead();
      final blocking = credentials.read(reference, reconcile: false);
      await storage.entered!.future;
      final calls = storage.calls;
      final queued = Completer<void>();
      var checks = 0;
      var live = true;
      final reading = read(
        view,
        validate: () {
          if (!live) throw StateError('retired');
          // Entry, pre/post worker guard, caller postcheck, then P1 admission.
          if (++checks == 5) queued.complete();
        },
      );
      final rejected = expectLater(
        reading,
        _failure(AdeleCredentialFailureKind.generationUnavailable),
      );
      await queued.future;
      live = false;
      storage.unblockRead();
      await blocking;
      await rejected;
      expect(storage.calls, calls);
    },
    skip: !Platform.isLinux,
  );

  for (final retiring in ['release', 'coordinator', 'settings', 'both']) {
    test(
      '$retiring fences late reads and drains without blocking unrelated owners',
      () async {
        await create('first');
        final view = await capture();
        storage.blockRead();
        final reading = read(view);
        final kind = retiring == 'release'
            ? AdeleCredentialFailureKind.staleConfiguration
            : AdeleCredentialFailureKind.generationUnavailable;
        final rejected = expectLater(reading, _failure(kind));
        await storage.entered!.future;
        var drained = false;
        final closing = (switch (retiring) {
          'release' => service.releaseStartupRecords(view),
          'coordinator' => service.close(),
          'settings' => settings.close(),
          _ => Future.wait([service.close(), settings.close()]),
        }).then((_) => drained = true);
        await expectLater(read(view), _failure(kind));
        expect(drained, isFalse);
        expect(
          IsolateNameServer.lookupPortByName('dev.adele.global-settings-owner'),
          isNotNull,
        );
        final other = owner();
        await other.load().timeout(const Duration(seconds: 5));
        expect(drained, isFalse);
        storage.unblockRead();
        await rejected;
        await closing;
        expect(drained, isTrue);
      },
      skip: !Platform.isLinux,
    );
  }
}

Matcher _failure(AdeleCredentialFailureKind kind) => throwsA(
  isA<AdeleCredentialFailure>()
      .having((failure) => failure.kind, 'kind', kind)
      .having(
        (failure) => failure.toString().contains(_secret),
        'redacted',
        false,
      ),
);

/// Presents a synthetic legacy grant at the root without changing the schema
/// retained by its existing worker owner. Both prepared catalogs are valid.
final class _LegacyGrantProbe extends GlobalSettingsService {
  _LegacyGrantProbe({required super.roots, required super.records})
    : super(catalog: SettingsCatalog([]));

  RecordCatalog? legacyDeclarations;

  @override
  RecordCatalog get records => legacyDeclarations ?? super.records;
}

final class _Storage implements CredentialStorageAdapter {
  final values = <CredentialReference, String>{};
  int calls = 0;
  int writes = 0;
  int deletes = 0;
  Object? readFailure;
  bool failWrite = false;
  Completer<void>? entered;
  Completer<void>? gate;

  void blockRead() {
    entered = Completer<void>();
    gate = Completer<void>();
  }

  void unblockRead() {
    gate!.complete();
    gate = null;
  }

  @override
  Future<bool> contains(CredentialReference reference) async {
    calls++;
    return values.containsKey(reference);
  }

  @override
  Future<String?> read(CredentialReference reference) async {
    calls++;
    final value = values[reference];
    if (gate case final waiting?) {
      if (!entered!.isCompleted) entered!.complete();
      await waiting.future;
    }
    if (readFailure case final failure?) throw failure;
    return value;
  }

  @override
  Future<void> write(
    CredentialReference reference,
    CredentialSecret secret,
  ) async {
    calls++;
    writes++;
    values[reference] = secret.reveal();
    if (failWrite) throw StateError('unconfirmed');
  }

  @override
  Future<void> delete(CredentialReference reference) async {
    calls++;
    deletes++;
    values.remove(reference);
  }
}
