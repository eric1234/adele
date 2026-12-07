part of 'backend_credential_host_test.dart';

const _replacement = 'distinctive-managed-replacement';
final _managedSlot = RecordCredentialSlotId('session');

final class _Gate {
  final entered = Completer<void>();
  final _release = Completer<void>();

  Future<void> wait() {
    entered.complete();
    return _release.future;
  }

  // A rejection before the gate must fail the test, not hang waiting for I/O.
  Future<void> expectEntered(Future<Map<String, Object?>> request) =>
      Future.any([
        entered.future,
        request.then(
          (p) =>
              fail('Request settled before gate: ${p['failure'] ?? 'success'}'),
        ),
      ]);

  void release() {
    if (!_release.isCompleted) _release.complete();
  }
}

// The real flock acquisition checks/creates its local-state directory before
// opening a descriptor. Park only that async call; do not substitute a lock.
final class _HeldDirectory extends Fake implements Directory {
  _HeldDirectory(this.real, this.gate);
  final Directory real;
  final _Gate gate;

  @override
  Future<Directory> create({bool recursive = false}) async {
    await gate.wait();
    return real.create(recursive: recursive);
  }
}

final class _HostStorage implements CredentialStorageAdapter {
  final values = <CredentialReference, String>{};
  final calls = <String>[];
  final _gates = <String, _Gate>{};
  bool loseWriteAck = false;

  _Gate block(String operation) {
    final gate = _Gate();
    addTearDown(gate.release);
    return _gates[operation] = gate;
  }

  Future<void> _enter(String operation) async {
    calls.add(operation);
    await _gates.remove(operation)?.wait();
  }

  @override
  Future<bool> contains(CredentialReference reference) async {
    await _enter('contains');
    return values.containsKey(reference);
  }

  @override
  Future<String?> read(CredentialReference reference) async {
    await _enter('read');
    return values[reference];
  }

  @override
  Future<void> write(
    CredentialReference reference,
    CredentialSecret value,
  ) async {
    await _enter('write');
    values[reference] = value.reveal();
    if (loseWriteAck) {
      loseWriteAck = false;
      throw StateError('$_secret $_nativeDiagnostic');
    }
  }

  @override
  Future<void> delete(CredentialReference reference) async {
    await _enter('delete');
    values.remove(reference);
  }
}

// No test-side authority: both families, including capture and retirement, use
// the real coordinator. Only the delivery edge of an actual reservation can pause.
final class _HostReader
    implements StartupCredentialReader, CapturedManagedCredentialReader {
  _HostReader(this.service);
  final RecordCredentialService service;
  StartupRecordsView? substitutedView;
  StartupRecordsView? startupManaged;
  _Gate? startupDelivery;
  Future<void>? startupRelease;
  _Gate? beforeDelivery;

  @override
  Future<StartupRecordsView> captureStartupManagedConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) async {
    final result = startupManaged = await service
        .captureStartupManagedConfiguration(catalog, installation);
    await startupDelivery?.wait();
    return result;
  }

  @override
  Future<StartupRecordsView> captureCurrentConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) async =>
      substitutedView ??
      await service.captureCurrentConfiguration(catalog, installation);

  @override
  Future<void> releaseStartupRecords(StartupRecordsView snapshot) {
    final release = service.releaseStartupRecords(snapshot);
    if (identical(snapshot, startupManaged)) startupRelease = release;
    return release;
  }

  @override
  Future<String> readStartupCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required void Function() validateGeneration,
  }) => service.readStartupCredential(
    snapshot,
    collection: collection,
    recordType: recordType,
    recordId: recordId,
    slot: slot,
    validateGeneration: validateGeneration,
  );

  @override
  Future<CapturedManagedObservation> observeManagedCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required bool reconcile,
    required void Function() validateGeneration,
  }) async {
    final observation = await service.observeManagedCredential(
      snapshot,
      collection: collection,
      recordType: recordType,
      recordId: recordId,
      slot: slot,
      reconcile: reconcile,
      validateGeneration: validateGeneration,
    );
    return beforeDelivery == null
        ? observation
        : _HoldDelivery(observation, beforeDelivery!);
  }
}

final class _HoldDelivery implements CapturedManagedObservation {
  _HoldDelivery(this.actual, this.gate);
  final CapturedManagedObservation actual;
  final _Gate gate;

  @override
  String get state => actual.state;
  @override
  String? get payload => actual.payload;
  @override
  void validatePublication() => actual.validatePublication();
  @override
  Future<void> attach(String payload) => actual.attach(payload);
  @override
  Future<void> establish(String payload) => actual.establish(payload);
  @override
  Future<void> forget() => actual.forget();
  @override
  Future<CapturedManagedReservation> beginMutation() =>
      _deliver(actual.beginMutation());
  @override
  Future<CapturedManagedReservation> beginRecovery() =>
      _deliver(actual.beginRecovery());

  Future<CapturedManagedReservation> _deliver(
    Future<CapturedManagedReservation> admission,
  ) async {
    final reservation = await admission;
    await gate.wait();
    return reservation;
  }
}

final class _ManagedFixture {
  final storage = _HostStorage();
  late final String localStateRoot;
  late final PreparedPluginCatalog catalog;
  PreparedPluginInstallation get installation => catalog.installations.single;
  late final GlobalSettingsService settings;
  late final RecordCredentialService service;
  late final _HostReader reader;
  late final PluginBackendHost transport;
  late PluginBackendConnection connection;
  late BackendCredentialHost host;
  late Map<String, Object?> startupPayload;
  int _nextRequest = 0;

  Future<void> prepare() async {
    final temp = await Directory.systemTemp.createTemp('managed-host-');
    addTearDown(() => temp.delete(recursive: true));
    catalog = await _prepareHostCatalog(temp, managed: true);
    localStateRoot = '${temp.path}/state';
    settings = GlobalSettingsService(
      catalog: SettingsCatalog([]),
      records: catalog.records,
      roots: PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${temp.path}/config',
        localStateRoot: localStateRoot,
        localDataRoot: '${temp.path}/data',
        cacheRoot: '${temp.path}/cache',
      ),
    );
    addTearDown(settings.close);
    final credentials = CredentialService(storage);
    addTearDown(credentials.close);
    service = RecordCredentialService(
      settings: settings,
      credentials: credentials,
    );
    addTearDown(service.close);
    reader = _HostReader(service);
    transport = await _startHostPeer();
    addTearDown(transport.close);
    await startGeneration();
  }

  Future<void> startGeneration({
    Future<void> Function()? beforeManagedCapture,
  }) async {
    final startup = await settings.loadStartupRecords(catalog, installation);
    connection = await transport.startPlugin(
      pluginId: _plugin,
      artifactUri: installation.backendArtifactUri!,
      arguments: [
        jsonEncode({'capabilityExposures': <Object>[]}),
      ],
      createInfrastructureServices: (conn) {
        host = BackendCredentialHost(
          connection: conn,
          catalog: catalog,
          installation: installation,
          records: startup,
          associations: reader,
        );
        addTearDown(host.close);
        return {backendCredentialServiceId: host};
      },
      createStartupManagedCapture: beforeManagedCapture == null
          ? null
          : (conn) async {
              expect(host.connection, same(conn));
              await beforeManagedCapture();
              return startupPayload = await host.createStartupManagedCapture();
            },
    );
  }

  Future<RecordView> create(
    String id, {
    bool ready = true,
    bool manual = false,
  }) async {
    var record = await settings.createRecord(
      RecordTypeId(_type),
      ConfigurationRecordId(id),
      {'name': id},
    );
    if (manual) {
      record = (await service.attach(
        record,
        RecordCredentialSlotId('key'),
        CredentialSecret.manualRecord('manual-value'),
      )).record;
    }
    if (ready) {
      record = (await service.attachManaged(
        record,
        _managedSlot,
        CredentialSecret(_secret),
      )).record;
    }
    return record;
  }

  Future<Map<String, Object?>> request(String method, Object? payload) async {
    final id = ++_nextRequest;
    final result = await host.dispatch({
      'kind': 'request',
      'requestId': id,
      'method': method,
      'payload': payload,
    });
    expect(
      result.keys,
      unorderedEquals(['kind', 'requestId', 'ok', 'payload']),
    );
    expect(result['kind'], 'response');
    expect(result['requestId'], id);
    expect(result['ok'], isTrue);
    return result['payload']! as Map<String, Object?>;
  }

  Future<Map<String, Object?>> select([String id = 'work']) async {
    final result = await request('captureCurrentConfiguration', {});
    expect(result.keys, unorderedEquals(['capture', 'records', 'isComplete']));
    expect(jsonEncode(result).contains(_secret), isFalse);
    return {
      ..._selection,
      'capture': result['capture'],
      'recordId': id,
      'slot': 'session',
    };
  }

  Future<void> release(Map<String, Object?> selection) async {
    final result = await request('releaseCapture', {
      'capture': selection['capture'],
    });
    expect(result, {'released': true});
  }

  Future<String> observe(
    Map<String, Object?> selection, {
    String state = 'ready',
    String payload = _secret,
    bool reconcile = false,
  }) async {
    final result = await request(
      reconcile ? 'managedReconcile' : 'managedRead',
      selection,
    );
    expect(
      result.keys,
      unorderedEquals([
        'state',
        'observation',
        if (state == 'ready') 'payload',
      ]),
      reason: 'Observation failure: ${result['failure']}',
    );
    expect(result['state'], state);
    if (state == 'ready') expect(result['payload'] == payload, isTrue);
    return _handle(result, 'observation');
  }

  Future<String> begin(
    Map<String, Object?> selection,
    String observation, {
    bool recovery = false,
    String retained = _secret,
  }) async {
    final result = await request(
      recovery ? 'managedBeginRecovery' : 'managedBegin',
      {...selection, 'observation': observation},
    );
    expect(
      result.keys,
      unorderedEquals(['reservation', if (recovery) 'payload']),
      reason: 'Admission failure: ${result['failure']}',
    );
    if (recovery) expect(result['payload'] == retained, isTrue);
    return _handle(result, 'reservation');
  }

  Future<void> done(String method, Map<String, Object?> arguments) async {
    final result = await request(method, arguments);
    expect(result.keys, [
      'done',
    ], reason: 'Operation failure: ${result['failure']}');
    expect(result['done'], isTrue);
  }

  static String _handle(Map<String, Object?> result, String key) {
    final handle = result[key];
    expect(
      handle is String &&
          handle.length == 32 &&
          RegExp(r'^[0-9a-f]{32}$').hasMatch(handle),
      isTrue,
    );
    return handle! as String;
  }
}

void _expectDenied(Map<String, Object?> response, String kind) {
  expect(response.keys, ['failure']);
  expect(response['failure'], kind);
}
