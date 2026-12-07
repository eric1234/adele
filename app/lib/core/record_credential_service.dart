part of 'global_settings_service.dart';

/// Local storage state only. None of these states assert provider authentication.
enum RecordCredentialStatus {
  noReference,
  missingLocal,
  stored,
  unavailable,
  invalid,
  failed,
  reconciliationRequired,
}

enum RecordCredentialFailureKind {
  closed,
  busy,
  invalidSlot,
  invalidSecret,
  staleRecord,
  staleRevision,
  configurationFailure,
  noReference,
  alreadyAttached,
  missingLocal,
  unavailable,
  invalid,
  storageFailure,
  reconciliationRequired,
  recoveryRequired,
}

/// Safe host result: no reference, protected envelope, or secret is projected.
final class RecordCredentialResult {
  const RecordCredentialResult(this.record, this.status);

  final RecordView record;
  final RecordCredentialStatus status;
}

/// Fixed diagnostics without a native cause or secret-bearing payload.
final class RecordCredentialFailure implements Exception {
  const RecordCredentialFailure(
    this.kind, {
    this.record,
    this.preservesApplyState = false,
  });

  final RecordCredentialFailureKind kind;

  /// This attempt was rejected before either mutation or epoch invalidation.
  final bool preservesApplyState;

  /// Latest acknowledged handle, including a reference saved before OS failure.
  /// Null after a configuration failure: explicitly Reload before proceeding.
  final RecordView? record;

  @override
  String toString() => 'RecordCredentialFailure(${kind.name})';
}

/// App-private association authority over CFG5's owner and P1's credential owner.
///
/// Callers supply only an owner-bound view, a declared slot and (for writes) a
/// secret. They cannot select a plugin owner, native key or credential reference.
/// No construction/startup I/O, automatic recovery, cross-store transaction or
/// cross-process keyring CAS is implied. Close this owner before its dependencies.
final class RecordCredentialService
    implements StartupCredentialReader, CapturedManagedCredentialReader {
  RecordCredentialService({
    required GlobalSettingsService settings,
    required CredentialService credentials,
  }) : _settings = settings,
       _credentials = credentials;

  final GlobalSettingsService _settings;
  final CredentialService _credentials;
  late final _mutations = _ManagedMutationCoordinator(this);
  final Object _identity = Object();
  final Set<(RecordCollectionId, ConfigurationRecordId)> _activeManual = {};
  Future<void> _pending = Future<void>.value();
  Future<void>? _closing;
  final Set<Future<void>> _backendOperations = {};

  @override
  Future<StartupRecordsView> captureCurrentConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) => _capture(catalog, installation, _RecordProjection.liveCapture);

  @override
  Future<StartupRecordsView> captureStartupManagedConfiguration(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) => _capture(catalog, installation, _RecordProjection.startupManaged);

  Future<StartupRecordsView> _capture(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
    _RecordProjection projection,
  ) {
    void validate() {
      if (_closing != null || _settings._closing != null) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.generationUnavailable,
        );
      }
    }

    final result = () async {
      validate();
      if (installation.backendConsumedRecordTypes.isEmpty ||
          !installation.hasBackendCredentialAccess ||
          (projection == _RecordProjection.startupManaged &&
              !installation.hasBackendManagedCredentialAccess)) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.notAuthorized,
        );
      }
      // The startup projection already captures ordinary values and private
      // bindings from the same validated worker snapshots, with no vault access.
      final view = await _settings._loadRecordProjection(
        catalog,
        installation,
        projection,
      );
      try {
        validate();
        final authority = _settings._startupAuthorities[view];
        if (authority == null) {
          throw const AdeleCredentialFailure(
            AdeleCredentialFailureKind.notAuthorized,
          );
        }
        authority.liveAssociationOwner = _identity;
        return view;
      } on Object {
        final release = _settings.releaseStartupRecords(view);
        // Settings close drains this operation and then drops the entire owner.
        // Joining that same close here would form a drain cycle.
        if (_settings._closing == null) await release;
        rethrow;
      }
    }();
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _backendOperations.add(settled);
    _settings._trackStartupRead(settled);
    unawaited(settled.then((_) => _backendOperations.remove(settled)));
    return result;
  }

  @override
  Future<void> releaseStartupRecords(StartupRecordsView snapshot) =>
      _settings.releaseStartupRecords(snapshot);

  @override
  Future<CapturedManagedObservation> observeManagedCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required bool reconcile,
    required void Function() validateGeneration,
  }) => _CapturedManagedScope.observe(
    this,
    snapshot,
    collection: collection,
    recordType: recordType,
    recordId: recordId,
    slot: slot,
    reconcile: reconcile,
    validateGeneration: validateGeneration,
  );

  /// Reads only an exact captured startup association. A keyring wait does not
  /// reserve the Settings writer; both sides are checked on that writer instead.
  @override
  Future<String> readStartupCredential(
    StartupRecordsView snapshot, {
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
    required void Function() validateGeneration,
  }) {
    final authority = _settings._startupAuthorities[snapshot];
    (int, int)? publicationEpoch;
    void validate() {
      if (_closing != null || _settings._closing != null) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.generationUnavailable,
        );
      }
      try {
        validateGeneration();
      } on AdeleCredentialFailure {
        rethrow;
      } on Object {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.generationUnavailable,
        );
      }
      if (_closing != null || _settings._closing != null) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.generationUnavailable,
        );
      }
      if (authority == null) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.notAuthorized,
        );
      }
      if (authority.released) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.staleConfiguration,
        );
      }
      if (publicationEpoch case final captured?) {
        if ((_settings._worker._mutationEpochs[captured.$1] ?? 0) !=
            captured.$2) {
          throw const AdeleCredentialFailure(
            AdeleCredentialFailureKind.staleConfiguration,
          );
        }
      }
    }

    Future<T> guarded<T>(
      Future<T> Function() operation, {
      bool drain = false,
    }) async {
      try {
        validate();
      } on AdeleCredentialFailure {
        if (!drain) rethrow;
        // An admitted OS call still owes its serial postcheck after retirement.
      }
      try {
        return await operation();
      } finally {
        validate();
      }
    }

    final result = () async {
      try {
        validate();
        final RecordCollectionId collectionId;
        final RecordTypeId typeId;
        final ConfigurationRecordId id;
        final RecordCredentialSlotId slotId;
        try {
          collectionId = RecordCollectionId(collection);
          typeId = RecordTypeId(recordType);
          id = ConfigurationRecordId(recordId);
          slotId = RecordCredentialSlotId(slot);
        } on Object {
          throw const AdeleCredentialFailure(
            AdeleCredentialFailureKind.notAuthorized,
          );
        }
        Future<_CredentialValues> checkRecord() async =>
            await _settings._worker.request(
                  _Request(
                    owner: _settings._owner,
                    operation: _Operation.inspectStartupCredential,
                    startupBatch: authority!.batch,
                    collection: collectionId,
                    recordType: typeId,
                    recordId: id,
                    credentialSlot: slotId,
                  ),
                )
                as _CredentialValues;

        final bound = await guarded(checkRecord);
        publicationEpoch = bound.mutation;
        validate();
        final reference = bound.reference;
        if (reference == null) {
          throw const AdeleCredentialFailure(
            AdeleCredentialFailureKind.notConfigured,
          );
        }
        final CredentialSecret? protected;
        try {
          protected = await guarded(
            () => _credentials.read(
              reference,
              checkLive: validate,
              reconcile: false,
            ),
          );
        } finally {
          await guarded(checkRecord, drain: true);
          validate();
        }
        if (protected == null) {
          throw const AdeleCredentialFailure(
            AdeleCredentialFailureKind.missingLocally,
          );
        }
        final contents = _CredentialBinding(
          owner: bound.owner,
          type: recordType,
          collection: collection,
          record: recordId,
          slot: slot,
          reference: reference,
          kind: RecordCredentialKind.secretText,
        ).decode(protected);
        validate();
        return contents.secret.reveal();
      } on AdeleCredentialFailure {
        rethrow;
      } on CredentialFailure catch (failure) {
        throw AdeleCredentialFailure(
          failure.outcomeUncertain ||
                  failure.kind == CredentialFailureKind.verificationRequired
              ? AdeleCredentialFailureKind.reconciliationRequired
              : switch (failure.kind) {
                  CredentialFailureKind.missing =>
                    AdeleCredentialFailureKind.missingLocally,
                  CredentialFailureKind.unavailable =>
                    AdeleCredentialFailureKind.storageUnavailable,
                  CredentialFailureKind.corruptData =>
                    AdeleCredentialFailureKind.invalidCredentialBinding,
                  _ => AdeleCredentialFailureKind.credentialAccessFailed,
                },
        );
      } on Object {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.credentialAccessFailed,
        );
      }
    }();
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _backendOperations.add(settled);
    authority?.reads.add(settled);
    _settings._trackStartupRead(settled);
    unawaited(
      settled.then((_) {
        _backendOperations.remove(settled);
        authority?.reads.remove(settled);
      }),
    );
    return result;
  }

  Future<RecordCredentialResult> inspect(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _admit(record, slot, (workflow) => _inspect(workflow, reconcile: false));

  /// An explicit read reconciles uncertain OS outcomes, not a retry of a mutation.
  Future<RecordCredentialResult> reconcile(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _admit(record, slot, (workflow) => _inspect(workflow, reconcile: true));

  Future<RecordCredentialResult> attach(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _admit(record, slot, (workflow) async {
    if (workflow.reference != null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.alreadyAttached,
      );
    }
    final reference = CredentialReference.generate();
    // Includes all binding metadata and JSON escaping in the manual record bound.
    // Validate before either store is mutated, not just before the native write.
    final payload = workflow.payload(reference, secret);
    await workflow.setReference(reference);
    await _credentials.store(
      reference,
      payload,
      beforeMutation: workflow.beforeMutation,
    );
    await workflow.refresh();
    return RecordCredentialResult(
      workflow.record,
      RecordCredentialStatus.stored,
    );
  });

  Future<RecordCredentialResult> replace(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _admit(record, slot, (workflow) async {
    final reference = workflow.requireReference();
    final payload = workflow.payload(reference, secret);
    _requireReconciled(reference);
    if (!await _readBound(workflow)) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.missingLocal,
      );
    }
    // OS reads/unlock prompts may block. Check the same bytes again before write.
    await workflow.validate();
    await _credentials.replace(
      reference,
      payload,
      validateExisting: (value) => _validateBound(workflow, value),
      beforeMutation: workflow.beforeMutation,
    );
    await workflow.refresh();
    return RecordCredentialResult(
      workflow.record,
      RecordCredentialStatus.stored,
    );
  });

  /// Establishes a transferred/partially attached reference only after confirmed
  /// local absence. Reuses that reference and never overwrites an existing value.
  Future<RecordCredentialResult> establishLocal(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _admit(record, slot, (workflow) async {
    final reference = workflow.requireReference();
    final payload = workflow.payload(reference, secret);
    _requireReconciled(reference);
    if (await _readBound(workflow)) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.alreadyAttached,
      );
    }
    await workflow.validate();
    await _credentials.store(
      reference,
      payload,
      beforeMutation: workflow.beforeMutation,
    );
    await workflow.refresh();
    return RecordCredentialResult(
      workflow.record,
      RecordCredentialStatus.stored,
    );
  });

  Future<RecordCredentialResult> forget(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _admit(record, slot, (workflow) async {
    final reference = workflow.requireReference();
    _requireReconciled(reference);
    final present = await _readBound(workflow);
    await workflow.validate();
    // Absence is already confirmed by the successful read. Never delete an
    // unverified value, including corrupt or foreign protected bindings.
    if (present) {
      await _credentials.delete(
        reference,
        validateExisting: (value) => _validateBound(workflow, value),
        beforeMutation: workflow.beforeMutation,
      );
    }
    await workflow.setReference(null);
    return RecordCredentialResult(
      workflow.record,
      RecordCredentialStatus.noReference,
    );
  });

  Future<RecordCredentialResult> _inspect(
    _RecordCredentialWorkflow workflow, {
    required bool reconcile,
  }) async {
    final reference = workflow.reference;
    if (reference == null) {
      return RecordCredentialResult(
        workflow.record,
        RecordCredentialStatus.noReference,
      );
    }
    if (!reconcile && _credentials.requiresReconciliation(reference)) {
      return RecordCredentialResult(
        workflow.record,
        RecordCredentialStatus.reconciliationRequired,
      );
    }
    final RecordCredentialStatus status;
    try {
      status = await _readBound(workflow, reconcile: reconcile)
          ? RecordCredentialStatus.stored
          : RecordCredentialStatus.missingLocal;
    } on CredentialFailure catch (failure) {
      return RecordCredentialResult(workflow.record, _status(failure));
    }
    if (reconcile) {
      await workflow.refresh();
    } else {
      await workflow.validate();
    }
    return RecordCredentialResult(workflow.record, status);
  }

  void _requireReconciled(CredentialReference reference) {
    if (_credentials.requiresReconciliation(reference)) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.reconciliationRequired,
      );
    }
  }

  Future<bool> _readBound(
    _RecordCredentialWorkflow workflow, {
    bool reconcile = false,
  }) async {
    final protected = await _credentials.read(
      workflow.requireReference(),
      validate: (value) => _validateBound(workflow, value),
      reconcile: reconcile,
    );
    return protected != null;
  }

  void _validateBound(
    _RecordCredentialWorkflow workflow,
    CredentialSecret protected,
  ) {
    workflow.binding(workflow.requireReference()).decode(protected);
  }

  Future<T> _admit<T>(
    RecordView record,
    RecordCredentialSlotId slot,
    Future<T> Function(_RecordCredentialWorkflow) operation, {
    RecordCredentialKind kind = RecordCredentialKind.secretText,
    void Function()? requireLive,
    (int, int)? expectedEpoch,
  }) {
    if (_closing != null || _settings._closing != null) {
      return Future.error(
        const RecordCredentialFailure(
          RecordCredentialFailureKind.closed,
          preservesApplyState: true,
        ),
      );
    }
    if (!_settings._ownsAssociation(record) ||
        (record is _CapturedManagedRecord &&
            (kind != RecordCredentialKind.managed || requireLive == null))) {
      return Future.error(
        const RecordCredentialFailure(RecordCredentialFailureKind.staleRecord),
      );
    }
    final key = (record.collection, record.id);
    // Manual UI operations retain their existing duplicate-action guard.
    // Managed callers already hold the association lock before entering here.
    final manual = kind == RecordCredentialKind.secretText;
    if (manual && !_activeManual.add(key)) {
      return Future.error(
        const RecordCredentialFailure(
          RecordCredentialFailureKind.busy,
          preservesApplyState: true,
        ),
      );
    }
    final result = _settings._pending
        .then(
          (_) => _settings._worker.exclusive(() async {
            final workflow = _RecordCredentialWorkflow(
              _settings,
              record,
              slot,
              kind,
              requireLive,
              expectedEpoch ??
                  (record is _CapturedManagedRecord ? record.epoch : null),
            );
            try {
              await workflow.validate();
              return await operation(workflow);
            } on RecordCredentialFailure catch (error) {
              throw RecordCredentialFailure(
                error.kind,
                record: workflow.record,
                preservesApplyState:
                    !workflow.mutationStarted &&
                    error.kind !=
                        RecordCredentialFailureKind.reconciliationRequired,
              );
            } on CredentialFailure catch (error) {
              if (workflow.validationFailure case final failure?) {
                throw RecordCredentialFailure(failure);
              }
              throw RecordCredentialFailure(
                _failureKind(error, kind),
                record: workflow.record,
                preservesApplyState:
                    !workflow.mutationStarted &&
                    !error.outcomeUncertain &&
                    error.kind != CredentialFailureKind.verificationRequired,
              );
            } on ConfigurationConflictException {
              throw const RecordCredentialFailure(
                RecordCredentialFailureKind.staleRecord,
              );
            } on AdeleCredentialFailure catch (failure) {
              throw RecordCredentialFailure(_capturedFailureKind(failure));
            } on ConfigurationStartupIdentityUnavailable {
              throw const RecordCredentialFailure(
                RecordCredentialFailureKind.unavailable,
              );
            } on Object {
              // Filesystem/native/transport diagnostics must not reach presentation.
              throw const RecordCredentialFailure(
                RecordCredentialFailureKind.configurationFailure,
              );
            } finally {
              if (workflow.attachment != null) {
                await workflow._request(_Operation.releaseAttachment);
              }
            }
          }),
        )
        .whenComplete(() {
          if (manual) _activeManual.remove(key);
        });
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _settings._pending = settled;
    _pending = settled;
    return result;
  }

  static RecordCredentialStatus _status(CredentialFailure failure) {
    if (failure.outcomeUncertain ||
        failure.kind == CredentialFailureKind.verificationRequired) {
      return RecordCredentialStatus.reconciliationRequired;
    }
    return switch (failure.kind) {
      CredentialFailureKind.unavailable => RecordCredentialStatus.unavailable,
      CredentialFailureKind.corruptData => RecordCredentialStatus.invalid,
      _ => RecordCredentialStatus.failed,
    };
  }

  static RecordCredentialFailureKind _failureKind(
    CredentialFailure failure,
    RecordCredentialKind kind,
  ) {
    if (failure.outcomeUncertain ||
        failure.kind == CredentialFailureKind.verificationRequired) {
      return RecordCredentialFailureKind.reconciliationRequired;
    }
    return switch (failure.kind) {
      CredentialFailureKind.invalidSecret =>
        RecordCredentialFailureKind.invalidSecret,
      CredentialFailureKind.unavailable =>
        RecordCredentialFailureKind.unavailable,
      CredentialFailureKind.corruptData => RecordCredentialFailureKind.invalid,
      CredentialFailureKind.missing => RecordCredentialFailureKind.missingLocal,
      CredentialFailureKind.preconditionFailed =>
        RecordCredentialFailureKind.staleRevision,
      CredentialFailureKind.alreadyExists
          when kind == RecordCredentialKind.managed =>
        RecordCredentialFailureKind.alreadyAttached,
      CredentialFailureKind.closed when kind == RecordCredentialKind.managed =>
        RecordCredentialFailureKind.closed,
      _ => RecordCredentialFailureKind.storageFailure,
    };
  }

  /// Fence immediately, then drain admitted workflows before closing dependencies.
  /// A blocked OS unlock prompt cannot be canceled or rolled back by a timeout.
  Future<void> close() => _closing ??= Future.wait([
    _mutations.close(),
    _pending,
    ..._backendOperations,
  ]).then((_) {});
}

/// No native documents cross this boundary. Each request retains the same owner
/// and its private worker revision, even across a keyring wait.
final class _RecordCredentialWorkflow {
  _RecordCredentialWorkflow(
    this.settings,
    this.record,
    this.slot,
    this.kind,
    this.requireLive,
    this.epoch,
  );

  final GlobalSettingsService settings;
  RecordView record;
  final RecordCredentialSlotId slot;
  final RecordCredentialKind kind;
  // Only a live external-operation reservation pins the file incarnation/epoch.
  final void Function()? requireLive;
  (int, int)? epoch;
  late String owner;
  CredentialReference? reference;
  RecordCredentialFailureKind? validationFailure;
  bool mutationStarted = false;
  int? attachment;

  Future<void> beforeMutation() => _guard(mutating: true);

  Future<void> checkAssociation() => _guard(mutating: false);

  void checkLive() {
    try {
      requireLive?.call();
      final captured = epoch;
      if (record is _CapturedManagedRecord && captured != null) {
        if ((settings._worker._mutationEpochs[captured.$1] ?? 0) !=
            captured.$2) {
          throw const RecordCredentialFailure(
            RecordCredentialFailureKind.staleRecord,
          );
        }
      }
    } on RecordCredentialFailure catch (error) {
      validationFailure = error.kind;
      rethrow;
    }
  }

  Future<void> _guard({required bool mutating}) async {
    try {
      // Fence captures before OS mutation, but not for input/preflight failures
      // that have not touched either store. The Settings gate is still held.
      await validate(
        mutating: mutating && kind == RecordCredentialKind.secretText,
      );
      if (mutating) mutationStarted = true;
    } on Object catch (error) {
      // P1 sanitizes callback failures. Retain only the safe classification so
      // the association result still requests Reload, not keyring reconciliation.
      validationFailure = switch (error) {
        RecordCredentialFailure() => error.kind,
        ConfigurationConflictException() =>
          RecordCredentialFailureKind.staleRecord,
        AdeleCredentialFailure() => _capturedFailureKind(error),
        _ => RecordCredentialFailureKind.configurationFailure,
      };
      rethrow;
    }
  }

  Future<Object?> _request(
    _Operation operation, {
    CredentialReference? reference,
    SendPort? writeGate,
  }) => settings._worker._request(
    _Request(
      owner: settings._owner,
      operation: operation,
      catalog: settings.catalog,
      records: settings.records,
      roots: settings._roots,
      revision: record._revision,
      collection: record.collection,
      recordType: record.type,
      recordId: record.id,
      observedFileName: record.fileName,
      credentialSlot: slot,
      credentialKind: kind,
      credentialReference: reference,
      startupBatch: record is _CapturedManagedRecord
          ? (record as _CapturedManagedRecord).authority.batch
          : null,
      attachment: attachment,
      writeGate: writeGate,
    ),
  );

  Future<void> validate({bool mutating = false}) async {
    requireLive?.call();
    final value =
        await _request(
              mutating
                  ? _Operation.beginCredentialMutation
                  : requireLive != null
                  ? _Operation.inspectReservedCredential
                  : _Operation.inspectCredential,
            )
            as _CredentialValues;
    requireLive?.call();
    if (epoch != null && epoch != value.mutation) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRecord,
      );
    }
    epoch = value.mutation;
    owner = value.owner;
    reference = value.reference;
  }

  Future<void> setReference(CredentialReference? value) async {
    if (record is _CapturedManagedRecord) {
      checkLive();
      // The worker asks only after its asynchronous file/identity preflight.
      // This root-side admission is the point of invocation: retirements before
      // it veto both write and epoch change, later ones can only fence delivery.
      final gate = ReceivePort();
      gate.listen((event) {
        final (marker, next, reply) = event as (int, int, SendPort);
        try {
          checkLive();
          if (epoch != (marker, next - 1)) {
            throw const RecordCredentialFailure(
              RecordCredentialFailureKind.staleRecord,
            );
          }
          mutationStarted = true;
          settings._worker._mutationEpochs[marker] = next;
          reply.send(null);
        } on RecordCredentialFailure catch (error) {
          reply.send(error.kind);
        }
      });
      try {
        final saved = await _request(
          _Operation.setCredentialReference,
          reference: value,
          writeGate: gate.sendPort,
        );
        if (saved case (final int receipt, final (int, int) mutation)) {
          attachment = receipt;
          epoch = mutation;
        }
        reference = value;
        requireLive?.call();
      } finally {
        gate.close();
      }
      return;
    }
    mutationStarted = true;
    final saved =
        await _request(_Operation.setCredentialReference, reference: value)
            as _RecordValues;
    record = RecordView._(settings._identity, saved);
    reference = value;
  }

  Future<void> refresh() async {
    final saved = await _request(_Operation.refreshRecord) as _RecordValues;
    record = RecordView._(settings._identity, saved);
  }

  CredentialReference requireReference() =>
      reference ??
      (throw const RecordCredentialFailure(
        RecordCredentialFailureKind.noReference,
      ));

  _CredentialBinding binding(CredentialReference reference) =>
      _CredentialBinding(
        owner: owner,
        type: record.type.value,
        collection: record.collection.value,
        record: record.id.value,
        slot: slot.value,
        reference: reference,
        kind: kind,
      );

  CredentialSecret payload(
    CredentialReference reference,
    CredentialSecret secret,
  ) => binding(reference).encode(secret);
}

RecordCredentialFailureKind _capturedFailureKind(
  AdeleCredentialFailure failure,
) => switch (failure.kind) {
  AdeleCredentialFailureKind.generationUnavailable =>
    RecordCredentialFailureKind.closed,
  AdeleCredentialFailureKind.staleConfiguration =>
    RecordCredentialFailureKind.staleRecord,
  AdeleCredentialFailureKind.notAuthorized =>
    RecordCredentialFailureKind.invalidSlot,
  AdeleCredentialFailureKind.storageUnavailable =>
    RecordCredentialFailureKind.unavailable,
  _ => RecordCredentialFailureKind.configurationFailure,
};

/// The validated association, never a kind or selector taken from vault data.
final class _CredentialBinding {
  _CredentialBinding({
    required String owner,
    required String type,
    required String collection,
    required String record,
    required String slot,
    required CredentialReference reference,
    required this.kind,
  }) : _fields = {
         'kind': switch (kind) {
           RecordCredentialKind.secretText => 'secret-text',
           RecordCredentialKind.managed => 'managed',
         },
         'owner': owner,
         'type': type,
         'collection': collection,
         'record': record,
         'slot': slot,
         'reference': reference.value,
       };

  final RecordCredentialKind kind;
  final Map<String, String> _fields;

  CredentialSecret _bounded(String text) => switch (kind) {
    RecordCredentialKind.secretText => CredentialSecret.manualRecord(text),
    RecordCredentialKind.managed => CredentialSecret(text),
  };

  CredentialSecret encode(
    CredentialSecret secret, {
    ManagedCredentialRevision? revision,
    _ManagedState? state,
  }) {
    if ((kind == RecordCredentialKind.managed) != (revision != null) ||
        (revision == null) != (state == null)) {
      throw StateError('Metadata does not match the credential kind.');
    }
    return _bounded(
      jsonEncode({
        ..._fields,
        if (revision != null) 'revision': revision._value,
        if (state != null) 'state': state.wire,
        'secret': _bounded(secret.reveal()).reveal(),
      }),
    );
  }

  ({
    CredentialSecret secret,
    ManagedCredentialRevision? revision,
    _ManagedState? state,
  })
  decode(CredentialSecret protected) {
    try {
      // Check the actual stored text, not a compact re-encoding of parsed JSON.
      final text = _bounded(protected.reveal()).reveal();
      final seen = <String>{};
      final value = jsonDecode(
        text,
        reviver: (key, value) {
          // The envelope is flat. Check every property before repeated names
          // collapse in the map, including names spelled with JSON escapes.
          if (key != null &&
              (key is! String || value is! String || !seen.add(key))) {
            throw const FormatException();
          }
          return value;
        },
      );
      final managed = kind == RecordCredentialKind.managed;
      if (value is! Map<String, dynamic> ||
          value.length != _fields.length + (managed ? 3 : 1) ||
          _fields.entries.any((entry) => value[entry.key] != entry.value)) {
        throw const FormatException();
      }
      return (
        secret: _bounded(value['secret'] as String),
        state: managed
            ? _ManagedState.values.singleWhere(
                (state) => state.wire == value['state'],
              )
            : null,
        revision: managed
            ? ManagedCredentialRevision._parse(value['revision'] as String)
            : null,
      );
    } on Object {
      // Never retain decoder errors: FormatException may contain the input.
      throw const CredentialFailure(CredentialFailureKind.corruptData);
    }
  }
}
