part of 'record_credential_service_test.dart';

final _managed = RecordCredentialSlotId('managed-entry');
final _otherManaged = RecordCredentialSlotId('alternate-entry');
const _protectedLimit = 65536;

typedef _ManagedOwners = (
  GlobalSettingsService,
  CredentialService,
  RecordCredentialService,
  _Storage,
);

void _managedCredentialCases({
  required _ManagedOwners Function() owners,
  required Future<RecordView> Function(String) create,
  required File Function(RecordView) file,
  required CredentialReference Function(RecordView) reference,
  required Future<RecordView> Function(RecordView) reload,
  required Directory Function() localStateRoot,
  required GlobalSettingsService Function() createOwner,
  required RecordCredentialService Function(
    GlobalSettingsService,
    CredentialService,
  )
  coordinate,
}) {
  late GlobalSettingsService settings;
  late CredentialService credentials;
  late RecordCredentialService service;
  late _Storage storage;
  setUp(() {
    (settings, credentials, service, storage) = owners();
  });

  Future<ManagedCredentialObservation> attach([
    String id = 'work',
    String value = _firstSecret,
  ]) async => service.attachManaged(
    await create(id),
    _managed,
    CredentialSecret(value),
  );

  Future<ManagedCredentialObservation> replace(
    ManagedCredentialObservation expected, [
    String value = _replacement,
  ]) => service.replaceManaged(
    expected.record,
    _managed,
    expected,
    CredentialSecret(value),
  );

  Future<ManagedCredentialObservation> missing() async {
    final record = await create('transferred');
    file(record).writeAsStringSync(
      '\n[credentials]\n${_managed.value} = "${_transferred.value}"\n',
      mode: FileMode.append,
    );
    return service.readManaged(await reload(record), _managed);
  }

  List<String> mutations() => [
    for (final (op, _) in storage.calls)
      if (op == 'write' || op == 'delete') op,
  ];

  group('reservations', () {
    _managedReservationCases(
      owners: owners,
      attach: attach,
      reference: reference,
      file: file,
      createOwner: createOwner,
      coordinate: coordinate,
      mutations: mutations,
    );
  });

  test(
    'unavailable association exclusion never falls back to a vault operation',
    () async {
      final ready = await attach();
      final record = ready.record;
      final ref = reference(record);
      final protected = storage.values[ref];
      final toml = file(record).readAsStringSync();
      final root = localStateRoot();
      final saved = root.renameSync('${root.path}.saved');
      final obstruction = File(root.path)..writeAsStringSync(_nativeDiagnostic);
      storage.calls.clear();
      try {
        for (final op in [
          () => service.beginManagedMutation(record, _managed, ready),
          () => service.readManaged(record, _managed),
          () => service.forgetManaged(record, _managed, ready),
        ]) {
          await _expectFailure(op, RecordCredentialFailureKind.unavailable);
        }
        expect(storage.calls, isEmpty);
        expect(storage.values[ref] == protected, isTrue);
        expect(file(record).readAsStringSync() == toml, isTrue);
      } finally {
        obstruction.deleteSync();
        saved.renameSync(root.path);
      }
      expect(
        (await service.readManaged(record, _managed)).revision ==
            ready.revision,
        isTrue,
      );
    },
  );

  test('attach, read, equal-payload rotation and conditional Forget', () async {
    final base = await create('work');
    final unattached = await service.readManaged(base, _managed);
    _expectManaged(unattached, RecordCredentialStatus.noReference);
    await _expectFailure(
      () => service.beginManagedMutation(base, _managed, unattached),
      RecordCredentialFailureKind.noReference,
    );
    _expectManaged(
      await service.reconcileManaged(base, _managed),
      RecordCredentialStatus.noReference,
    );
    await _expectFailure(
      () => service.establishManagedLocal(
        base,
        _managed,
        CredentialSecret(_replacement),
      ),
      RecordCredentialFailureKind.noReference,
    );
    expect(storage.calls.isEmpty, isTrue);

    final payload = '\ufeff$_firstSecret\n "\\ not a document ${'x' * 3072} \t';
    final first = await service.attachManaged(
      base,
      _managed,
      CredentialSecret(payload),
    );
    _expectManaged(first, RecordCredentialStatus.stored, payload);
    final record = first.record;
    final ref = reference(record);
    final raw = storage.values[ref]!;
    final body = _managedBody(raw);
    final revision = body['revision'];
    expect(
      revision is String && RegExp(r'^rev_[0-9a-f]{32}$').hasMatch(revision),
      isTrue,
    );
    final expected = {
      'kind': 'managed',
      'owner': 'dev.example.credentials',
      'type': _fixtureType.value,
      'collection': _providers.value,
      'record': record.id.value,
      'slot': _managed.value,
      'reference': ref.value,
      'state': 'R',
      'revision': revision,
      'secret': payload,
    };
    expect(body.length, expected.length);
    for (final field in expected.entries) {
      expect(
        body[field.key] == field.value,
        isTrue,
        reason: 'Incorrect protected field: ${field.key}',
      );
    }
    expect(storage.values.length, 1);
    final toml = file(record).readAsStringSync();
    expect(toml.contains(ref.value), isTrue);
    expect(toml.contains(revision as String), isFalse);
    _expectRedacted(toml);
    final display =
        '$first ${first.revision} ${first.secret} $record ${record.values}';
    _expectRedacted(display);
    expect(display.contains(ref.value) || display.contains(revision), isFalse);
    await _expectFailure(
      () => service.readManaged(base, _managed),
      RecordCredentialFailureKind.staleRecord,
    );
    await _expectFailure(
      () => service.attachManaged(
        record,
        _managed,
        CredentialSecret(_secondSecret),
      ),
      RecordCredentialFailureKind.alreadyAttached,
    );
    final observed = await service.readManaged(record, _managed);
    _expectManaged(observed, RecordCredentialStatus.stored, payload);
    await _expectFailure(
      () => service.observeInterruptedManaged(record, _managed),
      RecordCredentialFailureKind.staleRevision,
    );
    expect(observed.revision == first.revision, isTrue);

    final rotated = await replace(observed, payload);
    _expectManaged(rotated, RecordCredentialStatus.stored, payload);
    expect(rotated.revision == observed.revision, isFalse);
    expect(_managedBody(storage.values[ref]!)['revision'] == revision, isFalse);
    expect(file(record).readAsStringSync() == toml, isTrue);
    expect(reference(rotated.record) == ref, isTrue);
    expect(rotated.record.fileName, record.fileName);
    storage.calls.clear();
    await _expectFailure(
      () => replace(observed),
      RecordCredentialFailureKind.staleRevision,
    );
    await _expectFailure(
      () => service.forgetManaged(record, _managed, observed),
      RecordCredentialFailureKind.staleRevision,
    );
    expect(mutations(), isEmpty);
    expect(credentials.requiresReconciliation(ref), isFalse);
    // The original edit handle is still current; it was not retired by rotation.
    final edited = await settings.updateRecord(record, {
      'display-name': 'New name',
    });
    final current = await service.readManaged(edited, _managed);
    expect(current.revision == rotated.revision, isTrue);
    final forgotten = await service.forgetManaged(edited, _managed, current);
    expect(forgotten.status, RecordCredentialStatus.noReference);
    expect(storage.values.isEmpty, isTrue);
    expect(file(edited).readAsStringSync().contains(ref.value), isFalse);
    await _expectFailure(
      () => service.readManaged(edited, _managed),
      RecordCredentialFailureKind.staleRecord,
    );
    await settings.deleteRecord(forgotten.record);
  });

  test(
    'fresh owners recover the persisted revision, not old observation authority',
    () async {
      final initial = await attach();
      final saved = await replace(initial);
      final ref = reference(saved.record);
      final toml = file(saved.record).readAsStringSync();
      final persisted = Map.of(storage.values);
      await service.close();
      await credentials.close();
      await settings.close();
      final freshSettings = createOwner();
      final freshStorage = _Storage(values: persisted);
      final freshCredentials = CredentialService(freshStorage);
      addTearDown(freshCredentials.close);
      final fresh = coordinate(freshSettings, freshCredentials);
      final loaded = (await freshSettings.loadRecords(
        _providers,
      )).records.single;
      expect(freshStorage.calls.isEmpty, isTrue);
      final observed = await fresh.readManaged(loaded, _managed);
      _expectManaged(observed, RecordCredentialStatus.stored, _replacement);
      expect(observed.revision == saved.revision, isTrue);
      expect(observed.revision.hashCode == saved.revision.hashCode, isTrue);
      await _expectFailure(
        () => fresh.forgetManaged(loaded, _managed, saved),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.readManaged(saved.record, _managed),
        RecordCredentialFailureKind.staleRecord,
      );
      expect(file(loaded).readAsStringSync() == toml, isTrue);
      expect(freshStorage.values[ref] == storage.values[ref], isTrue);
      await fresh.forgetManaged(loaded, _managed, observed);
      expect(freshStorage.values.isEmpty, isTrue);
    },
  );

  test(
    'establishment and confirmed-missing Forget retain exact reference authority',
    () async {
      final absent = await missing();
      _expectManaged(absent, RecordCredentialStatus.missingLocal);
      final record = absent.record;
      final toml = file(record).readAsStringSync();
      await _expectFailure(
        () => replace(absent),
        RecordCredentialFailureKind.missingLocal,
      );
      await _expectFailure(
        () => service.beginManagedMutation(record, _managed, absent),
        RecordCredentialFailureKind.missingLocal,
      );
      final established = await service.establishManagedLocal(
        record,
        _managed,
        CredentialSecret(_firstSecret),
      );
      _expectManaged(established, RecordCredentialStatus.stored, _firstSecret);
      expect(reference(established.record) == _transferred, isTrue);
      expect(file(record).readAsStringSync() == toml, isTrue);
      final raw = storage.values[_transferred];
      storage.calls.clear();
      await _expectFailure(
        () => service.establishManagedLocal(
          established.record,
          _managed,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.alreadyAttached,
      );
      await _expectFailure(
        () => service.forgetManaged(established.record, _managed, absent),
        RecordCredentialFailureKind.staleRevision,
      );
      expect(storage.values[_transferred] == raw, isTrue);
      expect(mutations(), isEmpty);
      storage.values.remove(_transferred);
      final absentAgain = await service.readManaged(
        established.record,
        _managed,
      );
      _expectManaged(absentAgain, RecordCredentialStatus.missingLocal);
      final detached = await service.forgetManaged(
        absentAgain.record,
        _managed,
        absentAgain,
      );
      expect(detached.status, RecordCredentialStatus.noReference);
      expect(mutations(), isEmpty);
      expect(
        file(record).readAsStringSync().contains(_transferred.value),
        isFalse,
      );
    },
  );

  test(
    'matching revision bytes cannot authorize another record, slot, coordinator, or reference',
    () async {
      final source = await attach();
      final ref = reference(source.record);
      final raw = _managedBody(storage.values[ref]!);
      final other = await attach('other');
      final alternate = await service.attachManaged(
        source.record,
        _otherManaged,
        CredentialSecret(_firstSecret),
      );
      final altRef = storage.calls.lastWhere((entry) => entry.$1 == 'write').$2;
      for (final key in [reference(other.record), altRef]) {
        storage.values[key] = jsonEncode(
          _managedBody(storage.values[key]!)..['revision'] = raw['revision'],
        );
      }
      final current = await service.readManaged(alternate.record, _managed);
      final otherCoordinator = coordinate(settings, credentials);
      for (final (coordinator, record, slot) in [
        (service, other.record, _managed),
        (service, alternate.record, _otherManaged),
        (otherCoordinator, alternate.record, _managed),
      ]) {
        final own = await coordinator.readManaged(record, slot);
        expect(own.revision == current.revision, isTrue);
        storage.calls.clear();
        await _expectFailure(
          () => coordinator.replaceManaged(
            record,
            slot,
            current,
            CredentialSecret(_replacement),
          ),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => coordinator.forgetManaged(record, slot, current),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => coordinator.beginManagedMutation(record, slot, current),
          RecordCredentialFailureKind.staleRevision,
        );
        expect(mutations(), isEmpty);
      }
      final removed = await service.forgetManaged(
        current.record,
        _managed,
        current,
      );
      final reattached = await service.attachManaged(
        removed.record,
        _managed,
        CredentialSecret(_firstSecret),
      );
      final newRef = reference(reattached.record);
      expect(newRef == ref, isFalse);
      storage.values[newRef] = jsonEncode(
        _managedBody(storage.values[newRef]!)..['revision'] = raw['revision'],
      );
      storage.calls.clear();
      await _expectFailure(
        () => service.forgetManaged(reattached.record, _managed, current),
        RecordCredentialFailureKind.staleRevision,
      );
      expect(mutations(), isEmpty);
      expect(
        (await service.readManaged(reattached.record, _managed)).revision ==
            current.revision,
        isTrue,
      );
    },
  );

  test(
    'trusted operation families reject the opposite declaration before vault access',
    () async {
      final current = await attach();
      final record = current.record;
      final manual = await service.attach(
        record,
        _apiKey,
        CredentialSecret(_firstSecret),
      );
      storage.calls.clear();
      for (final operation in _operations) {
        await _expectFailure(
          () => _invoke(service, operation, manual.record, _managed),
          RecordCredentialFailureKind.invalidSlot,
        );
      }
      for (final operation in [
        () => service.readManaged(manual.record, _apiKey),
        () => service.reconcileManaged(manual.record, _apiKey),
        () => service.observeInterruptedManaged(manual.record, _apiKey),
        () => service.beginManagedMutation(manual.record, _apiKey, current),
        () => service.attachManaged(
          manual.record,
          _apiKey,
          CredentialSecret(_replacement),
        ),
        () => service.establishManagedLocal(
          manual.record,
          _apiKey,
          CredentialSecret(_replacement),
        ),
        () => service.replaceManaged(
          manual.record,
          _apiKey,
          current,
          CredentialSecret(_replacement),
        ),
        () => service.forgetManaged(manual.record, _apiKey, current),
      ]) {
        await _expectFailure(
          operation,
          RecordCredentialFailureKind.invalidSlot,
        );
      }
      expect(storage.calls.isEmpty, isTrue);
    },
  );

  for (final operation in ['attach', 'replace', 'establish']) {
    test(
      '$operation validates the entire UTF-8 envelope before either mutation',
      () async {
        // Observe this codec's overhead once, using a different record of equal ID length.
        final probe = await attach('calibrator');
        final prototype = _managedBody(
          storage.values[reference(probe.record)]!,
        );
        final record = switch (operation) {
          'attach' => await create('standalone'),
          'replace' => (await attach('standalone')).record,
          _ => (await missing()).record,
        };
        final prior = await service.readManaged(record, _managed);
        Future<ManagedCredentialObservation> write(String value) =>
            switch (operation) {
              'attach' => service.attachManaged(
                record,
                _managed,
                CredentialSecret(value),
              ),
              'replace' => service.replaceManaged(
                record,
                _managed,
                prior,
                CredentialSecret(value),
              ),
              _ => service.establishManagedLocal(
                record,
                _managed,
                CredentialSecret(value),
              ),
            };
        const prefix = '$_firstSecret "\\\n\t\u0001\u00e9\u{1f642}';
        prototype['record'] = record.id.value;
        prototype['secret'] = prefix;
        final exact =
            '$prefix${'x' * (_protectedLimit - utf8.encode(jsonEncode(prototype)).length)}';
        final before = file(record).readAsStringSync();
        final vault = Map.of(storage.values);
        storage.calls.clear();
        for (final value in [
          '${exact}x',
          '$prefix${'"' * (_protectedLimit ~/ 2)}',
        ]) {
          await _expectFailure(
            () => write(value),
            RecordCredentialFailureKind.invalidSecret,
            secret: value,
          );
          expect(file(record).readAsStringSync() == before, isTrue);
          expect(mutations(), isEmpty);
          expect(storage.values.length, vault.length);
          expect(
            vault.entries.every(
              (entry) => storage.values[entry.key] == entry.value,
            ),
            isTrue,
          );
        }
        final saved = await write(exact);
        _expectManaged(saved, RecordCredentialStatus.stored, exact);
        expect(
          utf8.encode(storage.values[reference(saved.record)]!).length,
          _protectedLimit,
        );
        _expectManaged(
          await service.readManaged(saved.record, _managed),
          RecordCredentialStatus.stored,
          exact,
        );
        expect(mutations(), ['write']);
        if (operation == 'attach') {
          final reservation = await service.beginManagedMutation(
            saved.record,
            _managed,
            saved,
          );
          final raw = storage.values[reference(saved.record)]!;
          expect(utf8.encode(raw).length, _protectedLimit);
          expect(_managedBody(raw)['state'] == 'P', isTrue);
          final restored = await service.confirmManagedNoEffect(reservation);
          _expectManaged(restored, RecordCredentialStatus.stored, exact);
          expect(
            utf8.encode(storage.values[reference(saved.record)]!).length,
            _protectedLimit,
          );
        }
      },
    );
  }

  for (final defect in [
    'raw text',
    'array',
    'invalid outer Unicode',
    'BOM prefix',
    'padded bytes',
    'manual envelope',
    'missing state',
    'unknown state',
    'null state',
    'numeric state',
    'duplicate state',
    'duplicate revision',
    'absent revision',
    'null revision',
    'empty revision',
    'numeric revision',
    'wrong revision prefix',
    'short revision',
    'non-hex revision',
    'uppercase revision',
    'padded revision',
    'extra key',
    'missing kind',
    'wrong kind',
    'unexpected version field',
    'non-text secret',
    'missing secret',
    'empty secret',
    'NUL secret',
    'unpaired surrogate secret',
    for (final field in [
      'owner',
      'type',
      'collection',
      'record',
      'slot',
      'reference',
    ])
      'foreign $field',
  ]) {
    test(
      'rejects $defect without disclosing, rewriting or deleting it',
      () async {
        final stored = await attach();
        final record = stored.record;
        final ref = reference(record);
        final raw = storage.values[ref]!;
        final body = _managedBody(raw);
        final damaged = switch (defect) {
          'raw text' => _firstSecret,
          'array' => jsonEncode([body]),
          'invalid outer Unicode' => '$raw${String.fromCharCode(0xd800)}',
          'BOM prefix' => '\ufeff$raw',
          'padded bytes' => raw.padRight(_protectedLimit + 1),
          'manual envelope' => jsonEncode(
            body
              ..['kind'] = 'secret-text'
              ..remove('state')
              ..remove('revision'),
          ),
          'missing state' => jsonEncode(body..remove('state')),
          'unknown state' => jsonEncode(body..['state'] = 'p'),
          'null state' => jsonEncode(body..['state'] = null),
          'numeric state' => jsonEncode(body..['state'] = 0),
          'duplicate state' => '{"st\\u0061te":"P",${raw.substring(1)}',
          'duplicate revision' =>
            '{"revis\\u0069on":"rev_${'a' * 32}",${raw.substring(1)}',
          'absent revision' => jsonEncode(body..remove('revision')),
          'null revision' => jsonEncode(body..['revision'] = null),
          'empty revision' => jsonEncode(body..['revision'] = ''),
          'numeric revision' => jsonEncode(body..['revision'] = 1),
          'wrong revision prefix' => jsonEncode(body..['revision'] = ref.value),
          'short revision' => jsonEncode(body..['revision'] = 'rev_12'),
          'non-hex revision' => jsonEncode(
            body..['revision'] = 'rev_${'g' * 32}',
          ),
          'uppercase revision' => jsonEncode(
            body..['revision'] = 'rev_${'F' * 32}',
          ),
          'padded revision' => jsonEncode(
            body..['revision'] = '${body['revision']}\n',
          ),
          'extra key' => jsonEncode(body..['extension'] = 'unexpected'),
          'missing kind' => jsonEncode(body..remove('kind')),
          'wrong kind' => jsonEncode(body..['kind'] = 'secret-text'),
          'unexpected version field' => jsonEncode(body..['version'] = 2),
          'non-text secret' => jsonEncode(body..['secret'] = [_firstSecret]),
          'missing secret' => jsonEncode(body..remove('secret')),
          'empty secret' => jsonEncode(body..['secret'] = ''),
          'NUL secret' => jsonEncode(body..['secret'] = '$_firstSecret\x00'),
          'unpaired surrogate secret' => jsonEncode(
            body..['secret'] = String.fromCharCode(0xd800),
          ),
          'foreign reference' => jsonEncode(
            body..['reference'] = _transferred.value,
          ),
          _ => jsonEncode(
            body..[defect.substring('foreign '.length)] = 'different',
          ),
        };
        storage.values[ref] = damaged;
        storage.calls.clear();
        final before = file(record).readAsStringSync();
        for (final operation in [
          () => service.readManaged(record, _managed),
          () => service.reconcileManaged(record, _managed),
          () => service.observeInterruptedManaged(record, _managed),
          () => service.beginManagedMutation(record, _managed, stored),
          () => replace(stored),
          () => service.establishManagedLocal(
            record,
            _managed,
            CredentialSecret(_replacement),
          ),
          () => service.forgetManaged(record, _managed, stored),
        ]) {
          await _expectFailure(operation, RecordCredentialFailureKind.invalid);
        }
        expect(mutations(), isEmpty);
        expect(storage.values[ref] == damaged, isTrue);
        expect(file(record).readAsStringSync() == before, isTrue);
        expect(credentials.requiresReconciliation(ref), isFalse);
      },
    );
  }

  test('a valid managed envelope cannot be adopted by a manual slot', () async {
    final stored = await attach();
    final manual = await service.attach(
      stored.record,
      _apiKey,
      CredentialSecret(_firstSecret),
    );
    final manualRef = storage.calls
        .lastWhere((entry) => entry.$1 == 'write')
        .$2;
    final body = _managedBody(storage.values[reference(stored.record)]!)
      ..['reference'] = manualRef.value
      ..['slot'] = _apiKey.value;
    final raw = jsonEncode(body);
    storage.values[manualRef] = raw;
    storage.calls.clear();
    expect(
      (await service.inspect(manual.record, _apiKey)).status,
      RecordCredentialStatus.invalid,
    );
    for (final op in ['replace', 'forget', 'establishLocal']) {
      await _expectFailure(
        () => _invoke(service, op, manual.record, _apiKey),
        RecordCredentialFailureKind.invalid,
      );
    }
    expect(mutations(), isEmpty);
    expect(storage.values[manualRef] == raw, isTrue);
  });
  test(
    'preflight failure after attach persists only the reference for recovery',
    () async {
      final record = await create('work');
      storage
          .actions('contains')
          .add(_Action(errorBefore: _storageError(true)));
      final failure = await _expectFailure(
        () => service.attachManaged(
          record,
          _managed,
          CredentialSecret(_firstSecret),
        ),
        RecordCredentialFailureKind.unavailable,
      );
      final retained = failure.record!;
      final ref = reference(retained);
      expect(mutations(), isEmpty);
      expect(storage.values.isEmpty, isTrue);
      expect(credentials.requiresReconciliation(ref), isFalse);
      _expectRedacted(file(retained).readAsStringSync());
      _expectManaged(
        await service.readManaged(retained, _managed),
        RecordCredentialStatus.missingLocal,
      );
      await _expectFailure(
        () => service.attachManaged(
          retained,
          _managed,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.alreadyAttached,
      );
      final recovered = await service.establishManagedLocal(
        retained,
        _managed,
        CredentialSecret(_replacement),
      );
      _expectManaged(recovered, RecordCredentialStatus.stored, _replacement);
      expect(reference(recovered.record) == ref, isTrue);
    },
  );

  test(
    'inaccessible storage is not absence, a stale revision, or an uncertain mutation',
    () async {
      final saved = await attach();
      final record = saved.record;
      final ref = reference(record);
      final before = storage.values[ref];
      final toml = file(record).readAsStringSync();
      storage.calls.clear();
      for (final unavailable in [false, true]) {
        for (final op in [
          () => service.readManaged(record, _managed),
          () => service.establishManagedLocal(
            record,
            _managed,
            CredentialSecret(_replacement),
          ),
          () => replace(saved),
          () => service.forgetManaged(record, _managed, saved),
        ]) {
          storage
              .actions('read')
              .add(_Action(errorBefore: _storageError(unavailable)));
          await _expectFailure(
            op,
            unavailable
                ? RecordCredentialFailureKind.unavailable
                : RecordCredentialFailureKind.storageFailure,
          );
        }
      }
      expect(mutations(), isEmpty);
      expect(credentials.requiresReconciliation(ref), isFalse);
      expect(storage.values[ref] == before, isTrue);
      expect(file(record).readAsStringSync() == toml, isTrue);
      _expectManaged(
        await replace(saved),
        RecordCredentialStatus.stored,
        _replacement,
      );
    },
  );

  for (final op in ['attach', 'establish', 'replace', 'forget']) {
    for (final changed in [false, true]) {
      test(
        '$op requires explicit reconciliation after ${changed ? 'lost acknowledgment' : 'failed verification'}',
        () async {
          final initial = switch (op) {
            'attach' => await service.readManaged(
              await create('work'),
              _managed,
            ),
            'establish' => await missing(),
            _ => await attach(),
          };
          final record = initial.record;
          storage.calls.clear();
          final native = op == 'forget' ? 'delete' : 'write';
          storage
              .actions(native)
              .add(
                changed
                    ? _Action(errorAfter: _storageError(false))
                    : const _Action(drop: true),
              );
          final failed = await _expectFailure(
            () => switch (op) {
              'attach' => service.attachManaged(
                record,
                _managed,
                CredentialSecret(_replacement),
              ),
              'establish' => service.establishManagedLocal(
                record,
                _managed,
                CredentialSecret(_replacement),
              ),
              'replace' => replace(initial),
              _ => service.forgetManaged(record, _managed, initial),
            },
            RecordCredentialFailureKind.reconciliationRequired,
          );
          final retained = failed.record!;
          final ref = reference(retained);
          final before = file(retained).readAsStringSync();
          expect(credentials.requiresReconciliation(ref), isTrue);
          final calls = storage.calls.length;
          for (final reader in [service, coordinate(settings, credentials)]) {
            await _expectFailure(
              () => reader.readManaged(retained, _managed),
              RecordCredentialFailureKind.reconciliationRequired,
            );
          }
          expect(storage.calls.length, calls);
          expect(mutations(), [native]);
          // A failed or unvalidated read may not consume the fence.
          storage
              .actions('read')
              .add(_Action(errorBefore: _storageError(true)));
          await _expectFailure(
            () => service.reconcileManaged(retained, _managed),
            RecordCredentialFailureKind.unavailable,
          );
          expect(credentials.requiresReconciliation(ref), isTrue);
          final persisted = storage.values[ref];
          storage.values[ref] = _firstSecret;
          await _expectFailure(
            () => service.reconcileManaged(retained, _managed),
            RecordCredentialFailureKind.invalid,
          );
          expect(credentials.requiresReconciliation(ref), isTrue);
          if (persisted == null) {
            storage.values.remove(ref);
          } else {
            storage.values[ref] = persisted;
          }
          final reconciled = await service.reconcileManaged(retained, _managed);
          final actual = changed
              ? (op == 'forget' ? null : _replacement)
              : (op == 'replace' || op == 'forget' ? _firstSecret : null);
          _expectManaged(
            reconciled,
            actual == null
                ? RecordCredentialStatus.missingLocal
                : RecordCredentialStatus.stored,
            actual,
          );
          if (initial.revision != null && actual != null) {
            expect(reconciled.revision == initial.revision, !changed);
          }
          final observed = await service.readManaged(
            reconciled.record,
            _managed,
          );
          expect(observed.revision == reconciled.revision, isTrue);
          expect(credentials.requiresReconciliation(ref), isFalse);
          expect(file(retained).readAsStringSync() == before, isTrue);
          expect(mutations(), [native]);
          await service.forgetManaged(observed.record, _managed, observed);
        },
      );
    }
  }

  test(
    'confirmed deletion followed by detach conflict retains reference, never retries delete',
    () async {
      final saved = await attach();
      final record = saved.record;
      final ref = reference(record);
      final toml =
          '${file(record).readAsStringSync()}# external edit after delete\n';
      storage
          .actions('delete')
          .add(_Action(after: () => file(record).writeAsStringSync(toml)));
      storage.calls.clear();
      await _expectFailure(
        () => service.forgetManaged(record, _managed, saved),
        RecordCredentialFailureKind.staleRecord,
      );
      expect(file(record).readAsStringSync() == toml, isTrue);
      expect(storage.values.containsKey(ref), isFalse);
      expect(credentials.requiresReconciliation(ref), isFalse);
      final absent = await service.readManaged(await reload(record), _managed);
      _expectManaged(absent, RecordCredentialStatus.missingLocal);
      await service.forgetManaged(absent.record, _managed, absent);
      expect(mutations(), ['delete']);
    },
  );

  test(
    'verification checks the revision even when the payload is unchanged',
    () async {
      final saved = await attach();
      final ref = reference(saved.record);
      final persisted = storage.values[ref]!;
      storage.calls.clear();
      storage.actions('write').add(_Action(writtenValue: persisted));
      await _expectFailure(
        () => replace(saved, _firstSecret),
        RecordCredentialFailureKind.reconciliationRequired,
      );
      await _expectFailure(
        () => service.forgetManaged(saved.record, _managed, saved),
        RecordCredentialFailureKind.reconciliationRequired,
      );
      expect(credentials.requiresReconciliation(ref), isTrue);
      final actual = await service.reconcileManaged(saved.record, _managed);
      _expectManaged(actual, RecordCredentialStatus.stored, _firstSecret);
      expect(actual.revision == saved.revision, isTrue);
      expect(credentials.requiresReconciliation(ref), isFalse);
      expect(mutations(), ['write']);
    },
  );

  for (final deleted in [false, true]) {
    test(
      'stale authority during ${deleted ? 'missing' : 'present'} reconciliation retains the fence',
      () async {
        final saved = await attach();
        final record = saved.record;
        final ref = reference(record);
        storage
            .actions(deleted ? 'delete' : 'write')
            .add(_Action(errorAfter: _storageError(true)));
        await _expectFailure(
          () => deleted
              ? service.forgetManaged(record, _managed, saved)
              : replace(saved),
          RecordCredentialFailureKind.reconciliationRequired,
        );
        storage.calls.clear();
        final gate = _Gate();
        storage.actions('read').add(_Action(gate: gate));
        final rejected = _expectFailure(
          () => service.reconcileManaged(record, _managed),
          RecordCredentialFailureKind.staleRecord,
        );
        await gate.entered.future;
        file(record).writeAsStringSync(
          '# changed while reading protected storage\n',
          mode: FileMode.append,
        );
        gate.release();
        await rejected;
        expect(credentials.requiresReconciliation(ref), isTrue);
        final fresh = await reload(record);
        await _expectFailure(
          () => service.readManaged(fresh, _managed),
          RecordCredentialFailureKind.reconciliationRequired,
        );
        final actual = await service.reconcileManaged(fresh, _managed);
        _expectManaged(
          actual,
          deleted
              ? RecordCredentialStatus.missingLocal
              : RecordCredentialStatus.stored,
          deleted ? null : _replacement,
        );
        expect(actual.revision == saved.revision, isFalse);
        expect(credentials.requiresReconciliation(ref), isFalse);
        expect(mutations(), isEmpty);
      },
    );
  }

  test(
    'establishment cannot overwrite a value appearing after confirmed absence',
    () async {
      final absent = await missing();
      final first = await service.establishManagedLocal(
        absent.record,
        _managed,
        CredentialSecret(_firstSecret),
      );
      final persisted = storage.values.remove(_transferred)!;
      storage.calls.clear();
      final gate = _Gate();
      storage.actions('contains').add(_Action(gate: gate));
      final rejected = _expectFailure(
        () => service.establishManagedLocal(
          first.record,
          _managed,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.alreadyAttached,
      );
      await gate.entered.future;
      storage.values[_transferred] = persisted;
      gate.release();
      await rejected;
      expect(storage.values[_transferred] == persisted, isTrue);
      expect(mutations(), isEmpty);
      expect(credentials.requiresReconciliation(_transferred), isFalse);
      final current = await service.readManaged(first.record, _managed);
      expect(current.revision == first.revision, isTrue);
    },
  );
  for (final losingOp in ['replace', 'forget']) {
    test(
      'overlapping $losingOp is busy, then stale after confirmed rotation',
      () async {
        final prior = await attach();
        final record = prior.record;
        final gate = _Gate();
        storage.calls.clear();
        storage.actions('write').add(_Action(gate: gate));
        final winning = replace(prior, _secondSecret);
        await gate.entered.future;
        Future<Object> lose() => losingOp == 'replace'
            ? replace(prior)
            : service.forgetManaged(record, _managed, prior);
        await _expectFailure(lose, RecordCredentialFailureKind.busy);
        await _expectFailure(
          () => service.readManaged(record, _managed),
          RecordCredentialFailureKind.busy,
        );
        gate.release();
        final winner = await winning;
        await _expectFailure(lose, RecordCredentialFailureKind.staleRevision);
        final observed = await service.readManaged(record, _managed);
        _expectManaged(observed, RecordCredentialStatus.stored, _secondSecret);
        expect(observed.revision == winner.revision, isTrue);
        expect(credentials.requiresReconciliation(reference(record)), isFalse);
        expect(mutations(), ['write']);
      },
    );
  }

  for (final op in ['replace', 'forget']) {
    for (final change in [
      'new revision',
      'reused revision',
      'foreign binding',
      'missing',
      'changed TOML',
    ]) {
      test(
        '$op validates $change after native preflight, before mutation',
        () async {
          final earlier = await attach();
          final saved = await replace(earlier, _secondSecret);
          final record = saved.record;
          final ref = reference(record);
          final original = storage.values[ref]!;
          final firstRevision = _managedBody(original)['revision'];
          // Obtain an independently valid revision without depending on a raw revision accessor.
          final another = await attach('another');
          final alternate = _managedBody(
            storage.values[reference(another.record)]!,
          )['revision'];
          expect(alternate == firstRevision, isFalse);
          final body = _managedBody(original);
          final changedValue = switch (change) {
            'new revision' => jsonEncode(body..['revision'] = alternate),
            'reused revision' => jsonEncode(body..['secret'] = _firstSecret),
            'foreign binding' => jsonEncode(
              body..['slot'] = _otherManaged.value,
            ),
            'missing' => null,
            _ => original,
          };
          var toml = file(record).readAsStringSync();
          storage.calls.clear();
          final gate = _Gate();
          storage.actions('contains').add(_Action(gate: gate));
          final failed = _expectFailure(
            () => op == 'replace'
                ? replace(saved)
                : service.forgetManaged(record, _managed, saved),
            switch (change) {
              'new revision' => RecordCredentialFailureKind.staleRevision,
              'missing' => RecordCredentialFailureKind.missingLocal,
              'changed TOML' => RecordCredentialFailureKind.staleRecord,
              _ => RecordCredentialFailureKind.invalid,
            },
          );
          await gate.entered.future;
          if (change == 'changed TOML') {
            toml += '# modified during unlock\n';
            file(record).writeAsStringSync(toml);
          } else if (changedValue == null) {
            storage.values.remove(ref);
          } else {
            storage.values[ref] = changedValue;
          }
          gate.release();
          await failed;
          expect(mutations(), isEmpty);
          expect(credentials.requiresReconciliation(ref), isFalse);
          expect(storage.values[ref] == changedValue, isTrue);
          expect(file(record).readAsStringSync() == toml, isTrue);
        },
      );
    }
  }

  test(
    'a prior queued credential-owner write invalidates the observed revision',
    () async {
      final earlier = await attach();
      final ref = reference(earlier.record);
      final previous = storage.values[ref]!;
      final latest = await replace(earlier);
      final next = storage.values[ref]!;
      storage.calls.clear();
      final gate = _Gate();
      storage.actions('write').add(_Action(gate: gate));
      // Competing trusted work owns the P1 queue (not the Settings worker).
      // Restore the previously valid envelope while a conditional request waits.
      final direct = credentials.replace(ref, CredentialSecret(previous));
      await gate.entered.future;
      expect(storage.values[ref] == next, isTrue);
      final conditional = _expectFailure(
        () => replace(latest, _secondSecret),
        RecordCredentialFailureKind.staleRevision,
      );
      gate.release();
      await direct;
      await conditional;
      expect(mutations(), ['write']);
      expect(credentials.requiresReconciliation(ref), isFalse);
      final observed = await service.readManaged(latest.record, _managed);
      expect(observed.revision == earlier.revision, isTrue);
      _expectManaged(observed, RecordCredentialStatus.stored, _firstSecret);
    },
  );

  test(
    'a second Settings owner edits only after managed content verification',
    () async {
      final saved = await attach();
      final other = createOwner();
      final foreignRecord = (await other.loadRecords(
        _providers,
      )).records.single;
      final gate = _Gate();
      storage.actions('write').add(_Action(gate: gate));
      final order = <String>[];
      final rotation = replace(saved).then((value) {
        order.add('rotation');
        return value;
      });
      await gate.entered.future;
      final edit = other
          .updateRecord(foreignRecord, {
            'display-name': 'Edited after rotation',
          })
          .then((value) {
            order.add('edit');
            return value;
          });
      gate.release();
      final rotated = await rotation;
      final edited = await edit;
      expect(order, ['rotation', 'edit']);
      await _expectFailure(
        () => service.readManaged(rotated.record, _managed),
        RecordCredentialFailureKind.staleRecord,
      );
      final current = await coordinate(
        other,
        credentials,
      ).readManaged(edited, _managed);
      _expectManaged(current, RecordCredentialStatus.stored, _replacement);
      expect(current.revision == rotated.revision, isTrue);
    },
  );

  test(
    'coordinator close fences new requests and drains admitted managed work',
    () async {
      final saved = await attach();
      final writeGate = _Gate();
      final readGate = _Gate();
      storage.actions('write').add(_Action(gate: writeGate));
      final replacing = replace(saved);
      await writeGate.entered.future;
      storage.actions('read').add(_Action(gate: readGate));
      var closed = false;
      final closing = service.close().then((_) => closed = true);
      await _expectFailure(
        () => service.readManaged(saved.record, _managed),
        RecordCredentialFailureKind.closed,
      );
      expect(closed, isFalse);
      writeGate.release();
      await readGate.entered.future;
      expect(closed, isFalse);
      readGate.release();
      final observed = await replacing;
      await closing;
      expect(observed.revision == saved.revision, isFalse);
      _expectManaged(observed, RecordCredentialStatus.stored, _replacement);
    },
  );
}

// Avoid ever handing raw storage, observations, or parser diagnostics to matchers.
Map<String, dynamic> _managedBody(String raw) {
  try {
    return jsonDecode(raw) as Map<String, dynamic>;
  } on Object {
    throw StateError('The protected value was not a JSON object.');
  }
}

void _expectManaged(
  ManagedCredentialObservation observed,
  RecordCredentialStatus status, [
  String? secret,
]) {
  expect(observed.status, status);
  expect(
    observed.secret?.reveal() == secret,
    isTrue,
    reason: 'Unexpected protected contents.',
  );
  expect(observed.revision != null, status == RecordCredentialStatus.stored);
  _expectRedacted(
    '$observed ${observed.secret} ${observed.revision}',
    secret: secret,
  );
}
