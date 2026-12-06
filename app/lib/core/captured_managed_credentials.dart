part of 'global_settings_service.dart';

/// An actual worker capture plus the dispatcher's lifetime fence. This target
/// is accepted only by managed workflows; it cannot edit ordinary values.
final class _CapturedManagedScope {
  _CapturedManagedScope(
    this.service,
    this.record,
    this.slot,
    this.validateGeneration,
  );

  final RecordCredentialService service;
  final _CapturedManagedRecord record;
  final RecordCredentialSlotId slot;
  final void Function() validateGeneration;

  static Future<CapturedManagedObservation> observe(
    RecordCredentialService service,
    StartupRecordsView view, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required bool reconcile,
    required void Function() validateGeneration,
  }) async {
    final authority = service._settings._startupAuthorities[view];
    if (authority == null ||
        !identical(authority.liveAssociationOwner, service._identity) ||
        !adeleValidManagedCredentialSelector(
          collection: collection,
          recordType: recordType,
          recordId: recordId,
          slot: slot,
        )) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.notAuthorized,
      );
    }
    final key = (
      RecordCollectionId(collection),
      RecordTypeId(recordType),
      ConfigurationRecordId(recordId),
    );
    final target = authority.targets[key];
    final slotId = RecordCredentialSlotId(slot);
    if (target == null ||
        !(authority.managedSlots[key.$2]?.contains(slotId) ?? false)) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.notAuthorized,
      );
    }
    final record = _CapturedManagedRecord(authority, key, target);
    final scope = _CapturedManagedScope(
      service,
      record,
      slotId,
      validateGeneration,
    );
    return scope.run(
      () => service._mutations.run(record, slotId, (workflow) async {
        // Read once under the actual association exclusion. A pending envelope
        // grants only evidence here, never its payload or permission to replay.
        final contents = await service._readManagedContents(
          workflow,
          reconcile: reconcile,
        );
        final evidence =
            contents != null && contents.state == _ManagedState.pending
            ? InterruptedManagedCredential._(
                service._identity,
                workflow,
                contents,
              )
            : ManagedCredentialObservation._(
                service._identity,
                workflow,
                contents,
              );
        return _CapturedObservation(scope, evidence);
      }, requireLive: scope.requireOriginal),
    );
  }

  void requireLive() {
    void requireOwner() {
      if (service._closing != null || service._settings._closing != null) {
        throw const RecordCredentialFailure(RecordCredentialFailureKind.closed);
      }
    }

    requireOwner();
    try {
      validateGeneration();
    } on AdeleCredentialFailure catch (error) {
      throw RecordCredentialFailure(_capturedFailureKind(error));
    } on AdeleManagedCredentialFailure catch (error) {
      throw RecordCredentialFailure(switch (error.kind) {
        AdeleManagedCredentialFailureKind.staleConfiguration =>
          RecordCredentialFailureKind.staleRecord,
        AdeleManagedCredentialFailureKind.notAuthorized =>
          RecordCredentialFailureKind.invalidSlot,
        _ => RecordCredentialFailureKind.closed,
      });
    } on Object {
      throw const RecordCredentialFailure(RecordCredentialFailureKind.closed);
    }
    requireOwner();
    if (record.authority.released) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRecord,
      );
    }
  }

  void requireOriginal() {
    requireLive();
    if ((service._settings._worker._mutationEpochs[record.epoch.$1] ?? 0) !=
        record.epoch.$2) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRecord,
      );
    }
  }

  void validatePublication() {
    try {
      requireOriginal();
    } on RecordCredentialFailure catch (failure) {
      throw _backendFailure(failure);
    }
  }

  Future<T> run<T>(
    Future<T> Function() operation, {
    bool changesReference = false,
  }) {
    final result = () async {
      try {
        requireOriginal();
        final value = await operation();
        try {
          changesReference ? requireLive() : requireOriginal();
        } on Object {
          if (value is _CapturedReservation) await value.abandon();
          rethrow;
        }
        return value;
      } on RecordCredentialFailure catch (error) {
        // A failed native preflight also owes the caller its lifetime fence.
        // For partial Attach/Forget the old epoch can already be obsolete.
        try {
          changesReference ? requireLive() : requireOriginal();
        } on RecordCredentialFailure catch (retired) {
          throw _backendFailure(retired);
        }
        throw _backendFailure(error);
      } on CredentialFailure catch (error) {
        throw AdeleManagedCredentialFailure(
          error.kind == CredentialFailureKind.invalidSecret
              ? AdeleManagedCredentialFailureKind.invalidPayload
              : AdeleManagedCredentialFailureKind.credentialAccessFailed,
        );
      }
    }();
    final drained = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    record.authority.reads.add(drained);
    service._backendOperations.add(drained);
    service._settings._trackStartupRead(drained);
    unawaited(
      drained.then((_) {
        record.authority.reads.remove(drained);
        service._backendOperations.remove(drained);
      }),
    );
    return result;
  }

  static AdeleManagedCredentialFailure _backendFailure(
    RecordCredentialFailure error,
  ) => AdeleManagedCredentialFailure(switch (error.kind) {
    RecordCredentialFailureKind.closed =>
      AdeleManagedCredentialFailureKind.generationUnavailable,
    RecordCredentialFailureKind.invalidSlot =>
      AdeleManagedCredentialFailureKind.notAuthorized,
    RecordCredentialFailureKind.invalidSecret =>
      AdeleManagedCredentialFailureKind.invalidPayload,
    RecordCredentialFailureKind.busy => AdeleManagedCredentialFailureKind.busy,
    RecordCredentialFailureKind.staleRecord =>
      AdeleManagedCredentialFailureKind.staleConfiguration,
    RecordCredentialFailureKind.staleRevision ||
    RecordCredentialFailureKind.alreadyAttached =>
      AdeleManagedCredentialFailureKind.staleObservation,
    RecordCredentialFailureKind.noReference =>
      AdeleManagedCredentialFailureKind.notConfigured,
    RecordCredentialFailureKind.missingLocal =>
      AdeleManagedCredentialFailureKind.missingLocally,
    RecordCredentialFailureKind.unavailable =>
      AdeleManagedCredentialFailureKind.storageUnavailable,
    RecordCredentialFailureKind.invalid =>
      AdeleManagedCredentialFailureKind.invalidCredentialBinding,
    RecordCredentialFailureKind.reconciliationRequired =>
      AdeleManagedCredentialFailureKind.reconciliationRequired,
    RecordCredentialFailureKind.recoveryRequired =>
      AdeleManagedCredentialFailureKind.recoveryRequired,
    RecordCredentialFailureKind.storageFailure ||
    RecordCredentialFailureKind.configurationFailure =>
      AdeleManagedCredentialFailureKind.credentialAccessFailed,
  });
}

final class _CapturedObservation implements CapturedManagedObservation {
  _CapturedObservation(this.scope, this.evidence);

  final _CapturedManagedScope scope;
  final _AssociationObservation evidence;

  @override
  String get state => switch (evidence) {
    InterruptedManagedCredential() => 'interrupted',
    ManagedCredentialObservation(:final status) => switch (status) {
      RecordCredentialStatus.noReference => 'notConfigured',
      RecordCredentialStatus.missingLocal => 'missingLocally',
      RecordCredentialStatus.stored => 'ready',
      _ => throw StateError('Invalid managed observation.'),
    },
  };

  @override
  String? get payload => switch (evidence) {
    ManagedCredentialObservation(:final secret) => secret?.reveal(),
    InterruptedManagedCredential() => null,
  };

  @override
  void validatePublication() => scope.validatePublication();

  Never _wrongState() => throw const RecordCredentialFailure(
    RecordCredentialFailureKind.staleRevision,
  );

  @override
  Future<void> attach(String payload) => _establish(payload, attach: true);

  @override
  Future<void> establish(String payload) => _establish(payload, attach: false);

  Future<void> _establish(
    String payload, {
    required bool attach,
  }) => scope.run(() {
    if (state != (attach ? 'notConfigured' : 'missingLocally')) _wrongState();
    final secret = CredentialSecret(payload);
    final service = scope.service;
    return service._mutations.run(
      scope.record,
      scope.slot,
      (workflow) async {
        // The captured record pins the association. The coordinator also freshly
        // checks protected presence and uses verify-after-write establishment.
        await service._establishManaged(workflow, secret, attach: attach);
      },
      requireLive: attach ? scope.requireLive : scope.requireOriginal,
    );
  }, changesReference: attach);

  @override
  Future<void> forget() => scope.run(() {
    final service = scope.service;
    if (evidence._reference == null) _wrongState();
    return service._mutations.run(scope.record, scope.slot, (workflow) async {
      await service._forgetManaged(workflow, evidence, switch (evidence) {
        ManagedCredentialObservation(:final _contents) => _contents,
        InterruptedManagedCredential(:final _pending) => _pending,
      });
    }, requireLive: scope.requireLive);
  }, changesReference: true);

  @override
  Future<CapturedManagedReservation> beginMutation() => scope.run(() async {
    final current = evidence;
    if (current is! ManagedCredentialObservation || current._contents == null) {
      _wrongState();
    }
    final handle = await scope.service._mutations.begin(
      scope.record,
      scope.slot,
      current,
      requireLive: scope.requireOriginal,
    );
    return _CapturedReservation(scope, handle);
  });

  @override
  Future<CapturedManagedReservation> beginRecovery() => scope.run(() async {
    final current = evidence;
    if (current is! InterruptedManagedCredential) _wrongState();
    final handle = await scope.service._mutations.beginRecovery(
      scope.record,
      scope.slot,
      current,
      requireLive: scope.requireOriginal,
    );
    return _CapturedReservation(scope, handle);
  });
}

final class _CapturedReservation implements CapturedManagedReservation {
  _CapturedReservation(this.scope, this.reservation);

  final _CapturedManagedScope scope;
  final ManagedCredentialReservation reservation;

  @override
  String? get retainedPayload => reservation is ManagedRecoveryReservation
      ? (reservation as ManagedRecoveryReservation).retainedSecret.reveal()
      : null;

  @override
  void validatePublication() => scope.validatePublication();

  @override
  Future<void> commit(String payload) => scope.run(() async {
    await scope.service._mutations.settle(
      reservation,
      CredentialSecret(payload),
    );
  });

  @override
  Future<void> confirmNoEffect() => scope.run(() async {
    if (reservation is! ManagedMutationReservation) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.notAuthorized,
      );
    }
    await scope.service._mutations.settle(reservation, null);
  });

  @override
  Future<void> abandon() async {
    // Cleanup must work after this capture/connection is no longer live.
    try {
      await scope.service._mutations.abandon(reservation);
    } on RecordCredentialFailure catch (error) {
      if (error.kind == RecordCredentialFailureKind.staleRevision) {
        throw const AdeleManagedCredentialFailure(
          AdeleManagedCredentialFailureKind.retiredReservation,
        );
      }
      throw _CapturedManagedScope._backendFailure(error);
    }
  }
}
