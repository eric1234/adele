part of 'backend_credential_integration_test.dart';

// Arrange the durable pending state through the public client in the backend
// launched by AdeleApplication. The caller gates verification of its commit.
Future<Map<String, Object?>> _prepareManagedExit(
  PluginBackendConnection connection,
) async {
  final selection = {
    ..._selectors('unconfigured', slot: 'session'),
    'observation': 'exit',
    'label': 'initial',
  };
  await connection.request('capture', const {});
  expect(
    await connection.request('managed', {
      ...selection,
      'op': 'read',
      'index': 0,
    }),
    {'state': 'notConfigured'},
  );
  expect(await connection.request('managed', {...selection, 'op': 'attach'}), {
    'done': true,
  });
  await connection.request('capture', const {});
  expect(
    await connection.request('managed', {
      ...selection,
      'op': 'read',
      'index': 1,
    }),
    {'state': 'ready', 'matches': true},
  );
  expect(await connection.request('managed', {...selection, 'op': 'begin'}), {
    'done': true,
  });
  return {...selection, 'op': 'commit', 'label': 'replacement'};
}

void _managedCredentialAotCases(Future<_Fixture> Function() prepare) {
  for (final fault in ['invalid-ready', 'reject-registration', 'close']) {
    test('managed AOT startup releases worker capture on $fault', () async {
      final fixture = await prepare();
      final probe = _StartupProbe(fixture);
      final starting = fixture.launch(
        arguments: {
          _owner: [fault],
        },
        reader: probe,
      );
      await Future.any([
        probe.entered.future,
        starting.then<void>((_) {
          if (!probe.entered.isCompleted) fail('No managed capture');
        }),
      ]);
      final closing = fault == 'close' ? fixture.bootstrap.close() : null;
      probe.resume.complete();
      await starting;
      await closing;
      final attempt = fixture.backend(_owner);
      if (fault == 'close') {
        expect(fixture.bootstrap.state, ApplicationPluginState.closed);
        expect(attempt.connection, isNull);
      } else {
        expect(attempt.state, InstalledBackendState.failed);
        expect(fixture.backend(_child).state, InstalledBackendState.active);
        if (fault == 'invalid-ready') {
          expect(attempt.connection, isNull);
        } else {
          // The shared host accepted readiness; activation failed later.
          expect(attempt.connection!.isClosed, isTrue);
        }
      }
      await probe.released.future;
      expect(fixture.storage.calls, isEmpty);
    });
  }

  test(
    'managed AOT reservation retires with its exact backend generation',
    () async {
      final fixture = await prepare();
      await fixture.start();
      final bootstrap = fixture.bootstrap;
      final catalog = bootstrap.catalog!;
      final host = bootstrap.host!;
      final activated = fixture.backend(_owner);
      final installation = activated.installation;
      final first = activated.connection!;
      var connection = first;
      const id = 'unconfigured';
      final selected = _selectors(id, slot: 'session');

      Future<Map<String, Object?>> managed(
        String op, {
        String observation = 'item',
        String label = 'initial',
        int index = 0,
      }) async => Map<String, Object?>.from(
        await connection.request('managed', {
              ...selected,
              'op': op,
              'observation': observation,
              'label': label,
              'index': index,
            })
            as Map,
      );

      Future<int> capture() async {
        final count = fixture.storage.calls.length;
        final captured = await connection.request('capture', const {}) as Map;
        _expectRedacted(captured, fixture);
        expect(captured['records'], contains(equals(_record(id, id))));
        expect(fixture.storage.calls, hasLength(count));
        return captured['index'] as int;
      }

      const done = {'done': true};
      const ready = {'state': 'ready', 'matches': true};
      const notConfigured = {'state': 'notConfigured'};
      const staleConfiguration = {'failure': 'staleConfiguration'};
      expect(installation.backendConsumedCredentialSlots, isEmpty);
      expect(first.capabilityExposures, isEmpty);
      expect(first.extensionExposures, isEmpty);
      final supplied = await fixture.request(_owner, 'takeStartup');
      expect(supplied['index'], 0);
      expect(supplied['records'], contains(equals(_record(id, id))));
      expect(supplied['isComplete'], isFalse); // Malformed sibling omitted.
      for (final other in [_child, _emptyOptIn, _noOptIn]) {
        expect(await fixture.request(other, 'takeStartup'), {
          'available': false,
        });
      }
      expect(await managed('read'), notConfigured);

      // The managed-only grant is not a manual read grant. The manual-only
      // sibling can request its own fresh capture but may
      // not observe even its own schema-declared, non-opted-in managed slot.
      for (final method in ['read', 'readCaptured']) {
        for (final slot in ['key', 'session']) {
          _expectFailure(
            await fixture.request(_owner, method, {
              ..._selectors('work', slot: slot),
              if (method == 'readCaptured') 'index': 0,
            }),
            'notAuthorized',
            fixture,
          );
        }
      }
      expect((await fixture.request(_child, 'capture'))['index'], 0);
      expect(
        await fixture.request(_child, 'managed', {
          ..._selectors(
            'child',
            recordType: '$_child.account',
            slot: 'session',
          ),
          'op': 'read',
          'observation': 'item',
          'index': 0,
        }),
        {'failure': 'notAuthorized'},
      );
      _expectFailure(
        await fixture.request(_noOptIn, 'capture'),
        'notAuthorized',
        fixture,
      );
      expect(fixture.storage.calls, isEmpty);

      expect(await managed('attach'), done);
      expect(await managed('read'), staleConfiguration);
      final current = await capture();
      expect(
        await managed('read', index: current, observation: 'oldReady'),
        ready,
      );
      final ref = fixture.storage.referenceFor(id);
      final config = await fixture.file(id).readAsString();
      expect(config.contains(ref.value), isTrue);
      expect(config.contains('synthetic-managed:'), isFalse);
      final protected = jsonDecode(fixture.storage.values[ref]!) as Map;
      expect(
        utf8.encode(protected['secret'] as String).length,
        greaterThan(2560),
      );

      // This owner shares only storage and roots, not the credential queue,
      // Settings edit handles or the AOT dispatcher's reservation bookkeeping.
      final peerSettings = GlobalSettingsService(
        catalog: catalog.settings,
        records: catalog.records,
        roots: fixture.roots,
      );
      final peerCredentials = CredentialService(fixture.storage);
      final peer = RecordCredentialService(
        settings: peerSettings,
        credentials: peerCredentials,
      );
      addTearDown(() async {
        await peer.close();
        await peerCredentials.close();
        await peerSettings.close();
      });
      final record = (await peerSettings.loadRecords(
        RecordCollectionId('providers'),
      )).records.singleWhere((r) => r.id.value == id);
      final slot = RecordCredentialSlotId('session');
      final observed = await peer.readManaged(record, slot);
      Future<void> expectPeerRefused(RecordCredentialFailureKind kind) =>
          expectLater(
            peer.beginManagedMutation(record, slot, observed),
            throwsA(
              isA<RecordCredentialFailure>().having(
                (e) => e.kind,
                'kind',
                kind,
              ),
            ),
          );

      final verify = fixture.storage.verifyNextWrite = _ReadGate();
      addTearDown(verify.release);
      var delivered = false;
      final admission = managed('begin', observation: 'oldReady').then((reply) {
        delivered = true;
        return reply;
      });
      // Fail promptly on a rejected admission rather than hanging on a gate
      // that was never reached. Do not include a protected response in errors.
      await Future.any([
        verify.entered.future,
        admission.then((_) {
          if (!verify.entered.isCompleted) {
            fail('Admission settled before pending verification.');
          }
        }),
      ]);
      expect(delivered, isFalse);
      expect(
        (jsonDecode(fixture.storage.values[ref]!) as Map)['state'] == 'P',
        isTrue,
      );
      final count = fixture.storage.calls.length;
      await expectPeerRefused(RecordCredentialFailureKind.busy);
      expect(delivered, isFalse);
      expect(fixture.storage.calls, hasLength(count));
      verify.release();
      expect(await admission, done);
      await expectPeerRefused(RecordCredentialFailureKind.busy);
      expect(await managed('commit', label: 'replacement'), done);
      expect(
        await managed('read', index: current, label: 'replacement'),
        ready,
      );
      expect(await managed('begin', observation: 'oldReady'), {
        'failure': 'staleObservation',
      });
      expect(await managed('commit', label: 'stale'), {
        'failure': 'retiredReservation',
      });
      expect(await fixture.file(id).readAsString() == config, isTrue);

      expect(await managed('begin'), done);
      final pending = fixture.storage.values[ref]!;
      expect((jsonDecode(pending) as Map)['state'] == 'P', isTrue);
      await first.close();
      await first.terminated;
      expect(first.isClosed, isTrue);
      expect(host.isClosed, isFalse);
      expect(fixture.storage.values[ref] == pending, isTrue);
      await expectPeerRefused(RecordCredentialFailureKind.recoveryRequired);
      expect(
        (await fixture.request(_child, 'readCaptured', {
              ..._selectors('child', recordType: '$_child.account'),
              'index': 0,
            }))['secret'] ==
            'test-only-child',
        isTrue,
      );

      // Bootstrap is startup-only. Replace just this backend through the running
      // shared host; bind the real dispatcher to its new connection and a fresh
      // worker snapshot from the same installation and application owners.
      final beforeRestart = fixture.storage.calls.length;
      final startup = await fixture.settings.loadStartupRecords(
        catalog,
        installation,
      );
      late BackendCredentialHost adapter;
      connection = await host.startPlugin(
        pluginId: installation.metadata.id.value,
        artifactUri: installation.backendArtifactUri!,
        startupArgumentsOnly: true,
        records: startup.recordsForInstallation(catalog, installation),
        createInfrastructureServices: (next) => {
          backendCredentialServiceId: adapter = BackendCredentialHost(
            connection: next,
            catalog: catalog,
            installation: installation,
            records: startup,
            associations: fixture.associations,
          ),
        },
      );
      addTearDown(() async {
        await connection.close();
        await adapter.close();
      });
      expect(fixture.storage.calls, hasLength(beforeRestart));
      expect(await capture(), 0);
      expect(await managed('read'), {'state': 'interrupted'});
      expect(await managed('recover'), {'matches': true});
      expect(fixture.storage.values[ref] == pending, isTrue);
      await expectPeerRefused(RecordCredentialFailureKind.busy);
      expect(await managed('commit', label: 'recovered'), done);
      expect(await managed('read', label: 'recovered'), ready);
      expect(await managed('forget'), done);
      expect(await managed('read'), staleConfiguration);
      expect(await managed('read', index: await capture()), notConfigured);
      expect(fixture.storage.values.containsKey(ref), isFalse);
      expect(
        (await fixture.file(id).readAsString()).contains(ref.value),
        isFalse,
      );
    },
  );
}

// Gates delivery of a genuine worker capture. The backend never initiates a
// credential operation in the startup failure scenarios.
final class _StartupProbe
    implements StartupCredentialReader, CapturedManagedCredentialReader {
  _StartupProbe(this.fixture);
  final _Fixture fixture;
  final entered = Completer<void>();
  final resume = Completer<void>();
  final released = Completer<void>();
  StartupRecordsView? batch;

  @override
  Future<StartupRecordsView> captureStartupManagedConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) async {
    final view = await fixture.associations.captureStartupManagedConfiguration(
      catalog,
      installation,
    );
    batch = view;
    entered.complete();
    await resume.future;
    return view;
  }

  @override
  Future<void> releaseStartupRecords(StartupRecordsView view) async {
    await fixture.associations.releaseStartupRecords(view);
    if (identical(view, batch)) released.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected credential operation during startup.');
}
