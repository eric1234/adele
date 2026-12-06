part of 'record_credential_service_test.dart';

void _managedReservationCases({
  required _ManagedOwners Function() owners,
  required Future<ManagedCredentialObservation> Function(String) attach,
  required File Function(RecordView) file,
  required CredentialReference Function(RecordView) reference,
  required GlobalSettingsService Function() createOwner,
  required RecordCredentialService Function(
    GlobalSettingsService,
    CredentialService,
  )
  coordinate,
  required List<String> Function() mutations,
}) {
  late GlobalSettingsService settings;
  late CredentialService credentials;
  late RecordCredentialService service;
  late _Storage storage;
  setUp(() {
    (settings, credentials, service, storage) = owners();
  });

  Future<(RecordCredentialService, RecordView)> openPeer(
    RecordView record,
  ) async {
    final settings = createOwner();
    // Share only persisted storage and roots, not either owner or queue.
    final credentials = CredentialService(storage);
    addTearDown(credentials.close);
    final peer = coordinate(settings, credentials);
    final loaded = await settings.loadRecords(record.collection);
    return (peer, loaded.records.singleWhere((r) => r.id == record.id));
  }

  Future<ManagedMutationReservation> begin(
    ManagedCredentialObservation ready,
  ) => service.beginManagedMutation(ready.record, _managed, ready);

  Future<ManagedRecoveryReservation> recover(
    RecordCredentialService owner,
    InterruptedManagedCredential interrupted,
  ) => owner.beginManagedRecovery(interrupted.record, _managed, interrupted);

  Future<InterruptedManagedCredential> interrupt(
    ManagedCredentialObservation ready,
  ) async {
    await service.abandonManagedMutation(await begin(ready));
    return service.observeInterruptedManaged(ready.record, _managed);
  }

  Future<void> expectBlocked(
    RecordCredentialService owner,
    RecordView record,
    ManagedCredentialObservation earlier,
    RecordCredentialFailureKind kind,
  ) async {
    for (final op in [
      () => owner.readManaged(record, _managed),
      () => owner.reconcileManaged(record, _managed),
      () => owner.beginManagedMutation(record, _managed, earlier),
      () => owner.replaceManaged(
        record,
        _managed,
        earlier,
        CredentialSecret(_replacement),
      ),
      () => owner.establishManagedLocal(
        record,
        _managed,
        CredentialSecret(_replacement),
      ),
      () => owner.forgetManaged(record, _managed, earlier),
      () =>
          owner.attachManaged(record, _managed, CredentialSecret(_replacement)),
      if (kind == RecordCredentialFailureKind.busy)
        () => owner.observeInterruptedManaged(record, _managed),
    ]) {
      await _expectFailure(op, kind);
    }
  }

  test(
    'simultaneous owner admissions publish exactly one pending revision',
    () async {
      final ready = await attach('work');
      final (peer, current) = await openPeer(ready.record);
      final peerReady = await peer.readManaged(current, _managed);
      final gate = _Gate();
      storage.calls.clear();
      storage.actions('write').add(_Action(gate: gate));
      final contention = Completer<void>();
      Future<bool> contender(
        RecordCredentialService owner,
        ManagedCredentialObservation expected,
      ) async {
        try {
          final reservation = await owner.beginManagedMutation(
            expected.record,
            _managed,
            expected,
          );
          await owner.abandonManagedMutation(reservation);
          return true;
        } on RecordCredentialFailure catch (e) {
          expect(e.kind, RecordCredentialFailureKind.busy);
          contention.complete();
          return false;
        }
      }

      final outcomes = Future.wait([
        contender(service, ready),
        contender(peer, peerReady),
      ]);
      await Future.wait([gate.entered.future, contention.future]);
      gate.release();
      expect((await outcomes).where((won) => won), hasLength(1));
      expect(mutations(), ['write']);
    },
  );

  void expectState(String raw, String state, String payload) {
    final body = _managedBody(raw);
    expect(
      body['state'] == state,
      isTrue,
      reason: 'Unexpected operation state.',
    );
    expect(
      body['secret'] == payload,
      isTrue,
      reason: 'Unexpected protected contents.',
    );
    expect(
      RegExp(r'^rev_[0-9a-f]{32}$').hasMatch(body['revision'] as String),
      isTrue,
    );
  }

  for (final noEffect in [false, true]) {
    test(
      'verifies pending before granting authority; settles ${noEffect ? 'no effect' : 'replacement'} only once',
      () async {
        final ready = await attach('work');
        final record = ready.record;
        final ref = reference(record);
        final toml = file(record).readAsStringSync();
        final original = storage.values[ref]!;
        final (peer, loaded) = await openPeer(record);
        final peerReady = await peer.readManaged(loaded, _managed);
        final writeGate = _Gate();
        final verificationGate = _Gate();
        storage
            .actions('write')
            .add(
              _Action(
                gate: writeGate,
                after: () => storage
                    .actions('read')
                    .add(_Action(gate: verificationGate)),
              ),
            );
        storage.calls.clear();
        var granted = false;
        final admission = begin(ready).then((value) {
          granted = true;
          return value;
        });
        await writeGate.entered.future;
        expect(granted, isFalse);
        expect(storage.values[ref] == original, isTrue);
        await _expectFailure(
          () => peer.beginManagedMutation(loaded, _managed, peerReady),
          RecordCredentialFailureKind.busy,
        );
        writeGate.release();
        await verificationGate.entered.future;
        final pending = storage.values[ref]!;
        expectState(pending, 'P', _firstSecret);
        expect(granted, isFalse);
        await _expectFailure(
          () => service.readManaged(record, _managed),
          RecordCredentialFailureKind.busy,
        );
        verificationGate.release();
        final reservation = await admission;
        final protectedStates = [original, pending];
        final calls = storage.calls.length;
        await expectBlocked(
          service,
          record,
          ready,
          RecordCredentialFailureKind.busy,
        );
        await expectBlocked(
          peer,
          loaded,
          peerReady,
          RecordCredentialFailureKind.busy,
        );
        await _expectFailure(
          () => peer.confirmManagedNoEffect(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => peer.abandonManagedMutation(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
        expect(storage.calls.length, calls);
        expect(file(record).readAsStringSync() == toml, isTrue);

        final gate = _Gate();
        storage.actions('write').add(_Action(gate: gate));
        final settlement = noEffect
            ? service.confirmManagedNoEffect(reservation)
            : service.commitManagedMutation(
                reservation,
                CredentialSecret(_replacement),
              );
        await gate.entered.future;
        await _expectFailure(
          () => service.confirmManagedNoEffect(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => peer.readManaged(loaded, _managed),
          RecordCredentialFailureKind.busy,
        );
        gate.release();
        final settled = await settlement;
        final payload = noEffect ? _firstSecret : _replacement;
        _expectManaged(settled, RecordCredentialStatus.stored, payload);
        expect(settled.revision == ready.revision, isFalse);
        final raw = storage.values[ref]!;
        expectState(raw, 'R', payload);
        protectedStates.add(raw);
        final revisions = {
          for (final raw in protectedStates)
            _managedBody(raw)['revision'] as String,
        };
        expect(revisions.length, 3);
        final diagnostics = '$reservation $settled ${settled.revision}';
        _expectRedacted(diagnostics);
        for (final value in [ref.value, ...revisions]) {
          expect(diagnostics.contains(value), isFalse);
        }
        expect(file(record).readAsStringSync() == toml, isTrue);
        _expectManaged(
          await peer.readManaged(loaded, _managed),
          RecordCredentialStatus.stored,
          payload,
        );
        await _expectFailure(
          () => begin(ready),
          RecordCredentialFailureKind.staleRevision,
        );
        expect(mutations(), ['write', 'write']);

        // Old releases must not unlock a successor (including a different owner).
        final next = await peer.beginManagedMutation(
          loaded,
          _managed,
          await peer.readManaged(loaded, _managed),
        );
        await _expectFailure(
          () => service.abandonManagedMutation(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => service.commitManagedMutation(
            reservation,
            CredentialSecret(_secondSecret),
          ),
          RecordCredentialFailureKind.staleRevision,
        );
        await _expectFailure(
          () => service.readManaged(record, _managed),
          RecordCredentialFailureKind.busy,
        );
        await peer.confirmManagedNoEffect(next);
      },
    );
  }

  test(
    'external wait leaves worker, credential queue and other associations available',
    () async {
      final target = await attach('work');
      final other = await attach('other');
      final recordWithBoth = (await service.attachManaged(
        target.record,
        _otherManaged,
        CredentialSecret(_secondSecret),
      )).record;
      final ready = await service.readManaged(recordWithBoth, _managed);
      final toml = file(recordWithBoth).readAsStringSync();
      final external = _Gate();
      final reservation = await begin(ready);
      final settlement = external.wait().then(
        (_) => service.confirmManagedNoEffect(reservation),
      );
      await external.entered.future;
      final updated = await settings.updateRecord(other.record, {
        'display-name': 'Independent edit',
      });
      final otherReady = await service.readManaged(updated, _managed);
      final otherReservation = await begin(otherReady);
      await service.commitManagedMutation(
        otherReservation,
        CredentialSecret(_secondSecret),
      );
      final sibling = await service.readManaged(recordWithBoth, _otherManaged);
      _expectManaged(sibling, RecordCredentialStatus.stored, _secondSecret);
      await expectLater(
        settings.deleteRecord(recordWithBoth),
        throwsA(isA<ConfigurationRecordCredentialsPresent>()),
      );
      external.release();
      _expectManaged(
        await settlement,
        RecordCredentialStatus.stored,
        _firstSecret,
      );
      expect(file(recordWithBoth).readAsStringSync() == toml, isTrue);
      await settings.updateRecord(recordWithBoth, recordWithBoth.values);
    },
  );

  test(
    'abandonment and reconstruction require explicit current recovery',
    () async {
      final ready = await attach('work');
      final record = ready.record;
      final ref = reference(record);
      final (peer, loaded) = await openPeer(record);
      final peerReady = await peer.readManaged(loaded, _managed);
      final toml = file(record).readAsStringSync();
      final reservation = await begin(ready);
      final pending = storage.values[ref]!;
      storage.calls.clear();
      await service.abandonManagedMutation(reservation);
      await expectBlocked(
        peer,
        loaded,
        peerReady,
        RecordCredentialFailureKind.recoveryRequired,
      );
      final earlier = await service.observeInterruptedManaged(record, _managed);
      expect(earlier.revision == ready.revision, isFalse);
      final recovery = await recover(service, earlier);
      expect(recovery.retainedSecret.reveal() == _firstSecret, isTrue);
      final diagnostics =
          '$earlier $recovery ${recovery.retainedSecret} ${earlier.revision}';
      _expectRedacted(diagnostics);
      for (final value in [
        ref.value,
        _managedBody(pending)['revision'] as String,
      ]) {
        expect(diagnostics.contains(value), isFalse);
      }
      await service.close();
      await credentials.close();
      await settings.close();

      final (fresh, current) = await openPeer(record);
      await _expectFailure(
        () => fresh.confirmManagedNoEffect(reservation),
        RecordCredentialFailureKind.staleRevision,
      );
      final interrupted = await fresh.observeInterruptedManaged(
        current,
        _managed,
      );
      expect(interrupted.revision == earlier.revision, isTrue);
      await _expectFailure(
        () => fresh.beginManagedRecovery(current, _managed, earlier),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.commitManagedMutation(
          recovery,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.recoverManaged(
          current,
          _managed,
          earlier,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.forgetInterruptedManaged(current, _managed, earlier),
        RecordCredentialFailureKind.staleRevision,
      );
      expect(mutations(), isEmpty);
      expect(storage.values[ref] == pending, isTrue);
      final admitted = await recover(fresh, interrupted);
      final recovered = await fresh.commitManagedMutation(
        admitted,
        CredentialSecret(_replacement),
      );
      await _expectFailure(
        () => fresh.commitManagedMutation(
          admitted,
          CredentialSecret(_secondSecret),
        ),
        RecordCredentialFailureKind.staleRevision,
      );
      _expectManaged(recovered, RecordCredentialStatus.stored, _replacement);
      expect(
        recovered.revision == interrupted.revision ||
            recovered.revision == ready.revision,
        isFalse,
      );
      expect(file(record).readAsStringSync() == toml, isTrue);
      final again = await fresh.beginManagedMutation(
        current,
        _managed,
        recovered,
      );
      await _expectFailure(
        () => fresh.recoverManaged(
          current,
          _managed,
          interrupted,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.busy,
      );
      await _expectFailure(
        () => fresh.forgetInterruptedManaged(current, _managed, interrupted),
        RecordCredentialFailureKind.busy,
      );
      await fresh.abandonManagedMutation(again);
      final later = await fresh.observeInterruptedManaged(current, _managed);
      expect(interrupted.revision == later.revision, isFalse);
      await _expectFailure(
        () => recover(fresh, interrupted),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.recoverManaged(
          current,
          _managed,
          interrupted,
          CredentialSecret(_firstSecret),
        ),
        RecordCredentialFailureKind.staleRevision,
      );
      await _expectFailure(
        () => fresh.forgetInterruptedManaged(current, _managed, interrupted),
        RecordCredentialFailureKind.staleRevision,
      );
      final removed = await fresh.forgetInterruptedManaged(
        current,
        _managed,
        later,
      );
      expect(removed.status, RecordCredentialStatus.noReference);
      expect(storage.values.containsKey(ref), isFalse);
      expect(file(record).readAsStringSync().contains(ref.value), isFalse);
      expect(mutations(), ['write', 'write', 'delete']);
    },
  );

  for (final close in [false, true]) {
    test(
      'recovery admission holds exclusion through ${close ? 'owner shutdown' : 'abandonment'} without rewriting pending',
      () async {
        final ready = await attach('work');
        final record = ready.record;
        final interrupted = await interrupt(ready);
        final ref = reference(record);
        final pending = storage.values[ref]!;
        final (peer, current) = await openPeer(record);
        final peerExpected = await peer.observeInterruptedManaged(
          current,
          _managed,
        );
        final checked = _Gate();
        storage.calls.clear();
        storage.actions('read').add(_Action(gate: checked));
        final admitting = recover(service, interrupted);
        await checked.entered.future;
        await _expectFailure(
          () => recover(peer, peerExpected),
          RecordCredentialFailureKind.busy,
        );
        if (close) {
          final closed = _expectFailure(
            () => admitting,
            RecordCredentialFailureKind.closed,
          );
          final closing = service.close();
          await _expectFailure(
            () => peer.readManaged(current, _managed),
            RecordCredentialFailureKind.busy,
          );
          checked.release();
          await closed;
          await closing;
        } else {
          checked.release();
          final recovery = await admitting;
          expect(recovery, isNot(isA<ManagedMutationReservation>()));
          expect(recovery.retainedSecret.reveal() == _firstSecret, isTrue);
          await _expectFailure(
            () =>
                peer.forgetInterruptedManaged(current, _managed, peerExpected),
            RecordCredentialFailureKind.busy,
          );
          await service.abandonManagedMutation(recovery);
          await _expectFailure(
            () => service.commitManagedMutation(
              recovery,
              CredentialSecret(_secondSecret),
            ),
            RecordCredentialFailureKind.staleRevision,
          );
        }
        final observed = await peer.observeInterruptedManaged(
          current,
          _managed,
        );
        expect(observed.revision == interrupted.revision, isTrue);
        expect(storage.values[ref] == pending, isTrue);
        expect(mutations(), isEmpty);
        expect(credentials.requiresReconciliation(ref), isFalse);
      },
    );
  }

  test(
    'recovery admission requires the exact actual pending envelope',
    () async {
      final ready = await attach('work');
      final record = ready.record;
      final ref = reference(record);
      final original = storage.values[ref]!;
      final interrupted = await interrupt(ready);
      final pending = storage.values[ref]!;
      storage.calls.clear();
      for (final (field, value, expected) in [
        ('state', 'R', RecordCredentialFailureKind.invalid),
        ('secret', _secondSecret, RecordCredentialFailureKind.invalid),
        ('reference', _transferred.value, RecordCredentialFailureKind.invalid),
        (
          'revision',
          _managedBody(original)['revision'],
          RecordCredentialFailureKind.staleRevision,
        ),
      ]) {
        final substituted = jsonEncode(_managedBody(pending)..[field] = value);
        storage.values[ref] = substituted;
        await _expectFailure(() => recover(service, interrupted), expected);
        expect(storage.values[ref] == substituted, isTrue);
      }
      storage.values.remove(ref);
      await _expectFailure(
        () => recover(service, interrupted),
        RecordCredentialFailureKind.missingLocal,
      );
      expect(mutations(), isEmpty);
      expect(credentials.requiresReconciliation(ref), isFalse);
    },
  );

  for (final change in [
    'same-record edit',
    'reload',
    'filename change',
    'byte-identical file replacement',
    'reference substitution',
  ]) {
    test('$change cannot redirect settlement or bypass exclusion', () async {
      final ready = await attach('work');
      final record = ready.record;
      final ref = reference(record);
      final reservation = await begin(ready);
      final pending = storage.values[ref]!;
      final originalFile = file(record);
      switch (change) {
        case 'same-record edit':
          await settings.updateRecord(record, {'display-name': 'Changed'});
        case 'reload':
          await settings.loadRecords(record.collection);
        case 'filename change':
          originalFile.renameSync('${originalFile.parent.path}/renamed.toml');
        case 'byte-identical file replacement':
          final clone = originalFile.copySync('${originalFile.path}.tmp');
          clone.renameSync(originalFile.path);
        case 'reference substitution':
          originalFile.writeAsStringSync(
            originalFile.readAsStringSync().replaceFirst(
              ref.value,
              _transferred.value,
            ),
          );
      }
      final (peer, current) = await openPeer(record);
      storage.calls.clear();
      await _expectFailure(
        () => peer.readManaged(current, _managed),
        RecordCredentialFailureKind.busy,
      );
      await _expectFailure(
        () => service.commitManagedMutation(
          reservation,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.staleRecord,
      );
      expect(storage.values[ref] == pending, isTrue);
      if (change == 'reference substitution') {
        final observation = await peer.readManaged(current, _managed);
        _expectManaged(observation, RecordCredentialStatus.missingLocal);
      } else {
        final interrupted = await peer.observeInterruptedManaged(
          current,
          _managed,
        );
        final recovery = await recover(peer, interrupted);
        expect(recovery.retainedSecret.reveal() == _firstSecret, isTrue);
        await peer.abandonManagedMutation(recovery);
      }
      expect(mutations(), isEmpty);
    });
  }

  for (final op in ['admission', 'settlement', 'recovery']) {
    for (final fault in ['preflight', 'dropped write', 'lost acknowledgment']) {
      test(
        '$op $fault distinguishes local uncertainty from interrupted state',
        () async {
          final ready = await attach('work');
          final record = ready.record;
          final ref = reference(record);
          final reservation = op == 'admission' ? null : await begin(ready);
          InterruptedManagedCredential? interrupted;
          if (op == 'recovery') {
            await service.abandonManagedMutation(reservation!);
            interrupted = await service.observeInterruptedManaged(
              record,
              _managed,
            );
          }
          final before = storage.values[ref]!;
          storage.calls.clear();
          final attempted = fault != 'preflight';
          storage.actions(attempted ? 'write' : 'contains').add(switch (fault) {
            'preflight' => _Action(errorBefore: _storageError(true)),
            'dropped write' => const _Action(drop: true),
            _ => _Action(errorAfter: _storageError(false)),
          });
          await _expectFailure(
            () => switch (op) {
              'admission' => begin(ready),
              'settlement' => service.commitManagedMutation(
                reservation!,
                CredentialSecret(_replacement),
              ),
              _ => service.recoverManaged(
                record,
                _managed,
                interrupted!,
                CredentialSecret(_replacement),
              ),
            },
            attempted
                ? RecordCredentialFailureKind.reconciliationRequired
                : RecordCredentialFailureKind.unavailable,
          );
          expect(credentials.requiresReconciliation(ref), attempted);
          if (fault != 'lost acknowledgment') {
            expect(storage.values[ref] == before, isTrue);
          }
          if (attempted) {
            final count = storage.calls.length;
            for (final read in [
              () => service.readManaged(record, _managed),
              () => service.observeInterruptedManaged(record, _managed),
            ]) {
              await _expectFailure(
                read,
                RecordCredentialFailureKind.reconciliationRequired,
              );
            }
            expect(storage.calls.length, count);
          }
          final changed = fault == 'lost acknowledgment';
          final pending = op == 'admission' ? changed : !changed;
          if (pending) {
            await _expectFailure(
              () => service.reconcileManaged(record, _managed),
              RecordCredentialFailureKind.recoveryRequired,
            );
            await _expectFailure(
              () => service.readManaged(record, _managed),
              RecordCredentialFailureKind.recoveryRequired,
            );
            final observed = await service.observeInterruptedManaged(
              record,
              _managed,
            );
            final recovery = await recover(service, observed);
            expect(recovery.retainedSecret.reveal() == _firstSecret, isTrue);
            await service.abandonManagedMutation(recovery);
            expectState(storage.values[ref]!, 'P', _firstSecret);
          } else {
            final observed = await service.reconcileManaged(record, _managed);
            _expectManaged(
              observed,
              RecordCredentialStatus.stored,
              op == 'admission' ? _firstSecret : _replacement,
            );
            expect(observed.revision == ready.revision, op == 'admission');
            final (fresh, current) = await openPeer(record);
            expect(
              (await fresh.readManaged(current, _managed)).revision ==
                  observed.revision,
              isTrue,
            );
          }
          expect(credentials.requiresReconciliation(ref), isFalse);
          expect(mutations(), [if (attempted) 'write']);
        },
      );
    }
  }

  test(
    'oversized settlement retires the authority without restoring ready state',
    () async {
      final ready = await attach('work');
      final record = ready.record;
      final ref = reference(record);
      final reservation = await begin(ready);
      final pending = storage.values[ref]!;
      storage.calls.clear();
      final oversized = CredentialSecret('x' * _protectedLimit);
      await _expectFailure(
        () => service.commitManagedMutation(reservation, oversized),
        RecordCredentialFailureKind.invalidSecret,
      );
      await _expectFailure(
        () => service.confirmManagedNoEffect(reservation),
        RecordCredentialFailureKind.staleRevision,
      );
      final interrupted = await service.observeInterruptedManaged(
        record,
        _managed,
      );
      await _expectFailure(
        () => service.recoverManaged(record, _managed, interrupted, oversized),
        RecordCredentialFailureKind.invalidSecret,
      );
      await _expectFailure(
        () => service.readManaged(record, _managed),
        RecordCredentialFailureKind.recoveryRequired,
      );
      expect(mutations(), isEmpty);
      expect(credentials.requiresReconciliation(ref), isFalse);
      expect(storage.values[ref] == pending, isTrue);
    },
  );

  test('unconfirmed interrupted deletion never detaches or retries', () async {
    final ready = await attach('work');
    final record = ready.record;
    final ref = reference(record);
    await service.abandonManagedMutation(await begin(ready));
    final interrupted = await service.observeInterruptedManaged(
      record,
      _managed,
    );
    final toml = file(record).readAsStringSync();
    final raw = storage.values[ref];
    storage.calls.clear();
    storage.actions('delete').add(const _Action(drop: true));
    await _expectFailure(
      () => service.forgetInterruptedManaged(record, _managed, interrupted),
      RecordCredentialFailureKind.reconciliationRequired,
    );
    expect(credentials.requiresReconciliation(ref), isTrue);
    expect(storage.values[ref] == raw, isTrue);
    expect(file(record).readAsStringSync() == toml, isTrue);
    expect(mutations(), ['delete']);
    await _expectFailure(
      () => service.reconcileManaged(record, _managed),
      RecordCredentialFailureKind.recoveryRequired,
    );
    expect(credentials.requiresReconciliation(ref), isFalse);
  });

  for (final change in ['revision', 'binding', 'retained payload']) {
    test(
      'settlement validates pending $change at the mutation boundary',
      () async {
        final ready = await attach('work');
        final record = ready.record;
        final ref = reference(record);
        final earlier = storage.values[ref]!;
        final reservation = await begin(ready);
        final body = _managedBody(storage.values[ref]!);
        final gate = _Gate();
        storage.actions('contains').add(_Action(gate: gate));
        storage.calls.clear();
        final failed = _expectFailure(
          () => service.commitManagedMutation(
            reservation,
            CredentialSecret(_replacement),
          ),
          change == 'revision'
              ? RecordCredentialFailureKind.staleRevision
              : RecordCredentialFailureKind.invalid,
        );
        await gate.entered.future;
        final modified = switch (change) {
          'revision' => jsonEncode(
            body..['revision'] = _managedBody(earlier)['revision'],
          ),
          'binding' => jsonEncode(body..['reference'] = _transferred.value),
          _ => jsonEncode(body..['secret'] = _secondSecret),
        };
        storage.values[ref] = modified;
        gate.release();
        await failed;
        expect(mutations(), isEmpty);
        expect(storage.values[ref] == modified, isTrue);
        expect(credentials.requiresReconciliation(ref), isFalse);
        await _expectFailure(
          () => service.confirmManagedNoEffect(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
      },
    );
  }

  for (final closeSettings in [false, true]) {
    test(
      'closing the ${closeSettings ? 'Settings' : 'association'} owner retires the external caller without waiting or writing',
      () async {
        final ready = await attach('work');
        final record = ready.record;
        final (peer, current) = await openPeer(record);
        final reservation = await begin(ready);
        final ref = reference(record);
        final pending = storage.values[ref];
        storage.calls.clear();
        final closing = closeSettings ? settings.close() : service.close();
        await _expectFailure(
          () => begin(ready),
          RecordCredentialFailureKind.closed,
        );
        await _expectFailure(
          () => service.confirmManagedNoEffect(reservation),
          RecordCredentialFailureKind.closed,
        );
        await closing;
        expect(storage.calls, isEmpty);
        await _expectFailure(
          () => peer.readManaged(current, _managed),
          RecordCredentialFailureKind.recoveryRequired,
        );
        expect(storage.values[ref] == pending, isTrue);
        await _expectFailure(
          () => peer.confirmManagedNoEffect(reservation),
          RecordCredentialFailureKind.staleRevision,
        );
      },
    );
  }

  for (final recovering in [false, true]) {
    for (final invoked in [false, true]) {
      test(
        'abandon ${recovering ? 'recovery' : 'mutation'} during ${invoked ? 'native write' : 'preflight'} drains only the exact reservation',
        () async {
          final ready = await attach('work');
          final otherReady = await attach('other');
          final record = ready.record;
          final ref = reference(record);
          final (peer, current) = await openPeer(record);
          final reservation = recovering
              ? await recover(service, await interrupt(ready))
              : await begin(ready);
          final other = await begin(otherReady);
          final pending = storage.values[ref];
          final gate = _Gate();
          storage.calls.clear();
          storage
              .actions(invoked ? 'write' : 'contains')
              .add(_Action(gate: gate));
          final rejected = _expectFailure(
            () => service.commitManagedMutation(
              reservation,
              CredentialSecret(_replacement),
            ),
            RecordCredentialFailureKind.staleRevision,
          );
          await gate.entered.future;
          var retired = false;
          final retiring = service
              .abandonManagedMutation(reservation)
              .then((_) => retired = true);
          await _expectFailure(
            () => service.abandonManagedMutation(reservation),
            RecordCredentialFailureKind.staleRevision,
          );
          await _expectFailure(
            () => peer.readManaged(current, _managed),
            RecordCredentialFailureKind.busy,
          );
          expect(retired, isFalse);
          gate.release();
          await rejected;
          await retiring;
          expect(mutations(), [if (invoked) 'write']);
          if (invoked) {
            _expectManaged(
              await peer.readManaged(current, _managed),
              RecordCredentialStatus.stored,
              _replacement,
            );
          } else {
            expect(storage.values[ref] == pending, isTrue);
            await _expectFailure(
              () => peer.readManaged(current, _managed),
              RecordCredentialFailureKind.recoveryRequired,
            );
          }
          _expectManaged(
            await service.confirmManagedNoEffect(other),
            RecordCredentialStatus.stored,
            _firstSecret,
          );
        },
      );
    }
  }

  test(
    'close before an admitted replacement reaches native mutation leaves pending',
    () async {
      final ready = await attach('work');
      final record = ready.record;
      final ref = reference(record);
      final (peer, current) = await openPeer(record);
      final reservation = await begin(ready);
      final pending = storage.values[ref];
      final preflight = _Gate();
      storage.calls.clear();
      storage.actions('contains').add(_Action(gate: preflight));
      final rejected = _expectFailure(
        () => service.commitManagedMutation(
          reservation,
          CredentialSecret(_replacement),
        ),
        RecordCredentialFailureKind.closed,
      );
      await preflight.entered.future;
      final closing = service.close();
      await _expectFailure(
        () => peer.readManaged(current, _managed),
        RecordCredentialFailureKind.busy,
      );
      preflight.release();
      await rejected;
      await closing;
      expect(mutations(), isEmpty);
      expect(credentials.requiresReconciliation(ref), isFalse);
      expect(storage.values[ref] == pending, isTrue);
      await _expectFailure(
        () => peer.readManaged(current, _managed),
        RecordCredentialFailureKind.recoveryRequired,
      );
    },
  );

  for (final admitting in [false, true]) {
    test(
      'close during ${admitting ? 'admission' : 'settlement'} drains exact verification before unlocking',
      () async {
        final ready = await attach('work');
        final record = ready.record;
        final (peer, current) = await openPeer(record);
        final reservation = admitting ? null : await begin(ready);
        final write = _Gate();
        final verify = _Gate();
        storage
            .actions('write')
            .add(
              _Action(
                gate: write,
                after: () => storage.actions('read').add(_Action(gate: verify)),
              ),
            );
        storage.calls.clear();
        final rejected = _expectFailure(
          () => admitting
              ? begin(ready)
              : service.commitManagedMutation(
                  reservation!,
                  CredentialSecret(_replacement),
                ),
          RecordCredentialFailureKind.closed,
        );
        await write.entered.future;
        var closed = false;
        final closing = service.close().then((_) => closed = true);
        for (final gate in [write, verify]) {
          await gate.entered.future;
          await _expectFailure(
            () => service.readManaged(record, _managed),
            RecordCredentialFailureKind.closed,
          );
          await _expectFailure(
            () => peer.readManaged(current, _managed),
            RecordCredentialFailureKind.busy,
          );
          expect(closed, isFalse);
          gate.release();
        }
        await rejected;
        await closing;
        expect(mutations(), ['write']);
        if (admitting) {
          final interrupted = await peer.observeInterruptedManaged(
            current,
            _managed,
          );
          final recovery = await recover(peer, interrupted);
          expect(recovery.retainedSecret.reveal() == _firstSecret, isTrue);
          await peer.abandonManagedMutation(recovery);
        } else {
          _expectManaged(
            await peer.readManaged(current, _managed),
            RecordCredentialStatus.stored,
            _replacement,
          );
        }
      },
    );
  }
}
