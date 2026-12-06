@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/native_credential_storage_adapter.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../../tool/credential_storage_probe.dart' show isCredentialSmokeFixture;
import '../support/openai_provider_fixture.dart';

const _owner = 'dev.adele.openai', _type = '$_owner.siwc';
const _slot = 'session';

void main() {
  final prepared = PreparedOpenaiProvider(Directory.current.parent);
  late Directory installations;
  setUpAll(() async {
    await prepared.prepare(
      entrypoint:
          'plugins/openai/packages/backend/test/fixtures/managed_siwc_backend.dart',
    );
    installations = await Directory.systemTemp.createTemp(
      'synthetic-siwc-installation-',
    );
    addTearDown(() => installations.delete(recursive: true));
    final plugin = await Directory('${installations.path}/fixture').create();
    await prepared.openai.copy('${plugin.path}/backend.aot');
    Future<void> write(String name, Map<String, Object?> data) =>
        File('${plugin.path}/$name').writeAsString(jsonEncode(data));
    await write('records.json', {
      'schemaVersion': 1,
      'recordTypes': [
        {
          'id': _type,
          'collection': 'providers',
          'collectionLabel': 'Providers',
          'label': 'Fixture',
          'fields': <Object?>[],
          'credentialSlots': [
            {'id': _slot, 'label': 'Fixture credential', 'kind': 'managed'},
          ],
        },
      ],
    });
    await write('adele_plugin.installation.json', {
      'manifestVersion': 1,
      'metadata': {'id': _owner, 'version': '1', 'displayName': 'SIWC fixture'},
      'recordsSchema': 'records.json',
      'components': {
        'backend': {
          'artifact': 'backend.aot',
          'consumesRecordTypes': [_type],
          'managesCredentialSlots': [
            {
              'recordType': _type,
              'slots': [_slot],
            },
          ],
        },
      },
    });
  });

  Future<_Host> start(
    Directory root, {
    required CredentialService credentials,
    bool create = false,
  }) async {
    final roots = PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${root.path}/config',
      localStateRoot: '${root.path}/state',
      localDataRoot: '${root.path}/data',
      cacheRoot: '${root.path}/cache',
    );
    late GlobalSettingsService settings;
    late RecordCredentialService coordinator;
    final app = ApplicationPluginBootstrap(
      CapabilityRegistry(),
      ExtensionRegistry(),
      loadSettings: (catalog) async {
        expect(catalog.issues, isEmpty);
        settings = GlobalSettingsService(
          catalog: catalog.settings,
          records: catalog.records,
          roots: roots,
        );
        coordinator = RecordCredentialService(
          settings: settings,
          credentials: credentials,
        );
        if (create) {
          await settings.createRecord(
            RecordTypeId(_type),
            ConfigurationRecordId('work'),
            {},
          );
        }
        return PreparedSettingsSnapshot.resolve(catalog);
      },
      loadRecords: (catalog, installation) =>
          settings.loadStartupRecords(catalog, installation),
      credentialAssociations: () => coordinator,
    );
    await app.start(
      installationRoot: installations.path,
      dartaotruntimeExecutable: prepared.runtime,
      hostArtifactPath: prepared.host.path,
    );
    final host = _Host(
      app,
      settings,
      coordinator,
      credentials,
      ConfigurationStore(
        roots,
      ).recordFile(collectionId: 'providers', fileName: 'work.toml'),
    );
    addTearDown(host.close);
    expect(app.backends.single.state, InstalledBackendState.active);
    expect(host.connection.capabilityExposures, isEmpty);
    expect(host.connection.extensionExposures, isEmpty);
    return host;
  }

  Future<void> establish(
    _Host host,
    ManagedSiwcPeer peer, {
    ProviderStorage? storage,
  }) async {
    final before = host.file.load();
    await host.done('attach');
    final attached = host.file.load().document;
    final ref = attached.readScalar(['credentials', _slot]) as String;
    expect(CredentialReference.parse(ref).value == ref, isTrue);
    expect(
      attached.source ==
          before.document.ensureTable(['credentials']).setScalar([
            'credentials',
            _slot,
          ], ref).source,
      isTrue,
    );
    await host.open(peer);
    if (storage != null) {
      final admission = storage.verifyNextWrite = ProviderReadGate();
      addTearDown(admission.release);
      final authorizing = host.request('authorize');
      await _atGate(admission.entered.future, authorizing);
      expect(
        (jsonDecode(storage.values.values.single) as Map)['state'] == 'P',
        true,
      );
      expect(
        peer.browserCalls,
        0,
        reason: 'Registration requires a verified reservation',
      );
      admission.release();
      expect(await authorizing, 'done');
    } else {
      await host.done('authorize');
    }
    expect(peer.browserCalls, 1);
    expect(host.file.load().document.source == attached.source, isTrue);
  }

  test(
    'prepared SIWC rotates once, reconstructs, recovers and signs out',
    () async {
      final root = await Directory.systemTemp.createTemp('siwc-fixture-');
      addTearDown(() => root.delete(recursive: true));
      final peer = await ManagedSiwcPeer.start();
      addTearDown(peer.close);
      final storage = ProviderStorage();
      String storedState() =>
          (jsonDecode(storage.values.values.single) as Map)['state'] as String;
      Future<_Host> fresh({bool create = false}) =>
          start(root, credentials: CredentialService(storage), create: create);
      var host = await fresh(create: true);
      await establish(host, peer, storage: storage);
      final config = host.file.load().document.source;
      await host.done('retire');
      await host.close();
      expect(peer.revocations, isEmpty);
      host = await fresh();
      await host.open(peer);
      await host.consumers();
      expect(peer.browserCalls, 1);
      expect(peer.models, [1]);
      expect(peer.responses, [1]);

      // Independent application credential + backend owners, same protected
      // association. Neither of their local queues/coalescers covers the other.
      final other = await fresh();
      await other.open(peer);
      await host.clock(peer, 60);
      await other.clock(peer, 60);
      peer.holdRefresh();
      final admission = storage.verifyNextWrite = ProviderReadGate();
      addTearDown(admission.release);
      final first = host.request('infer');
      await _atGate(admission.entered.future, first);
      expect(storedState(), 'P');
      expect(peer.refreshCalls, 0);
      admission.release();
      await _atGate(peer.refreshEntered!.future, first);
      expect(await other.request('acquire'), 'busy');
      expect(peer.refreshed, [1]);
      final publication = storage.verifyNextWrite = ProviderReadGate();
      addTearDown(publication.release);
      peer.releaseRefresh();
      await _atGate(publication.entered.future, first);
      expect(storedState(), 'R');
      expect(peer.responses, [
        1,
      ], reason: 'No bearer before publication is verified');
      publication.release();
      expect(await first, true);
      await other.consumers();
      expect(peer.refreshed, [1]);
      expect(peer.models, [1, 2]);
      expect(peer.responses, [1, 2, 2]);
      await host.close();
      host = await fresh();
      await host.clock(peer, 61);
      await host.open(peer);
      await host.consumers();
      expect(peer.responses.last, 2);
      expect(peer.refreshed, [1]);

      // The remote peer has already consumed set 2 when this generation dies.
      // The next generation cannot replay it or adopt the undelivered set 3.
      await host.clock(peer, 120);
      peer.holdRefresh();
      final lost = host
          .request('infer')
          .then<Object?>((v) => v, onError: (Object _) => 'closed');
      await _atGate(peer.refreshEntered!.future, lost);
      expect(storedState(), 'P');
      await host.close();
      peer.releaseRefresh();
      await lost;
      expect(storedState(), 'P');
      host = await fresh();
      await host.clock(peer, 120);
      await host.open(peer);
      expect(await host.request('acquire'), 'recoveryRequired');
      expect(await host.request('infer'), false);
      expect(await host.request('discover'), 'unavailable');
      expect(peer.refreshed, [1, 2]);
      expect(peer.browserCalls, 1);
      await host.done('recover');
      expect(peer.browserCalls, 2);
      await host.consumers();
      expect(peer.responses.last, 4);
      expect(
        await other.request('infer'),
        false,
        reason: 'Old binding cannot adopt a reauthorization',
      );
      expect(
        await host.request('signOut'),
        'unconfirmed',
        reason:
            'The earlier interrupted rotation had an unknown remote outcome',
      );
      expect(peer.revocations, unorderedEquals([2, 4]));
      await host.close();
      host = await fresh();
      await host.open(peer);
      expect(await host.request('cleared'), true);
      expect(await host.request('infer'), false);
      expect(peer.browserCalls, 2);
      expect(peer.refreshCalls, 2);
      expect(peer.badRequests, 0);
      expect(host.file.load().document.source == config, isTrue);
    },
  );

  final phase = Platform.environment['ADELE_SIWC_STORAGE_PHASE'];
  test(
    'prepared SIWC protected storage across process and daemon restart',
    () async {
      // Only the maintained runner may select the native path. It verifies the
      // private bus and control directory, and restarts the isolated daemon.
      final root = Directory(
        '${Platform.environment['ADELE_CREDENTIAL_STORAGE_FIXTURE']!}/siwc',
      );
      final attach = phase == 'attach';
      final peer = await ManagedSiwcPeer.start(issued: attach ? 0 : 2);
      addTearDown(peer.close);
      final host = await start(
        root,
        credentials: createNativeCredentialService(),
        create: attach,
      );
      if (attach) {
        await establish(host, peer);
        await host.clock(peer, 60);
        await host.consumers();
        expect(peer.refreshed, [1]);
        expect(peer.responses, [2]);
      } else {
        await host.clock(peer, 61);
        await host.open(peer);
        await host.consumers();
        expect(peer.responses, [2]);
        expect(peer.models, [2]);
        expect(peer.refreshCalls, 0);
        expect(peer.browserCalls, 0);
        expect(await host.request('signOut'), 'confirmed');
        expect(peer.revocations, [2]);
        expect(await host.request('cleared'), true);
        final reference = CredentialReference.parse(
          host.file.load().document.readScalar(['credentials', _slot])
              as String,
        );
        await host.done('forget');
        expect(await host.credentials.contains(reference), false);
      }
      await host.done('retire');
      expect(peer.revocations.length, attach ? 0 : 1);
      expect(peer.badRequests, 0);
      await host.close();
      await File('${root.path}/$phase.completed').writeAsString('passed');
    },
    skip: !isCredentialSmokeFixture || !['attach', 'reopen'].contains(phase),
  );
}

Future<void> _atGate(Future<void> gate, Future<Object?> operation) =>
    Future.any([
      gate,
      operation.then<void>((_) => fail('Operation settled before its gate.')),
    ]);

final class _Host {
  _Host(
    this.app,
    this.settings,
    this.associations,
    this.credentials,
    this.file,
  );
  final ApplicationPluginBootstrap app;
  final GlobalSettingsService settings;
  final RecordCredentialService associations;
  final CredentialService credentials;
  final ConfigurationStore file;
  bool _closed = false;
  PluginBackendConnection get connection => app.backends.single.connection!;
  Future<Object?> request(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => (await connection.request(method, args) as Map)['result'];
  Future<void> done(
    String method, [
    Map<String, Object?> args = const {},
  ]) async => expect(await request(method, args), 'done', reason: method);
  Future<void> open(ManagedSiwcPeer peer) => done('open', {'port': peer.port});
  Future<void> consumers() async {
    expect(await request('discover'), true);
    expect(await request('infer'), true);
  }

  Future<void> clock(ManagedSiwcPeer peer, int minute) async {
    peer.minute = minute;
    await done('clock', {'minute': minute});
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await app.close();
    await associations.close();
    await settings.close();
    await credentials.close();
  }
}
