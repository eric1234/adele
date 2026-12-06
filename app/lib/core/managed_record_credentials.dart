part of 'global_settings_service.dart';

/// Protected content identity, not a configuration revision or access grant.
final class ManagedCredentialRevision {
  const ManagedCredentialRevision._(this._value);

  factory ManagedCredentialRevision._parse(String value) {
    if (_format.matchAsPrefix(value)?.end != value.length) {
      throw const FormatException();
    }
    return ManagedCredentialRevision._(value);
  }

  static final _random = Random.secure();
  static final _format = RegExp(r'rev_[0-9a-f]{32}');
  final String _value;

  static ManagedCredentialRevision _fresh(ManagedCredentialRevision? previous) {
    ManagedCredentialRevision next;
    do {
      final hex = List.generate(
        16,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      next = ManagedCredentialRevision._('rev_$hex');
    } while (next == previous);
    return next;
  }

  @override
  bool operator ==(Object other) =>
      other is ManagedCredentialRevision && other._value == _value;
  @override
  int get hashCode => _value.hashCode;
  @override
  String toString() => 'ManagedCredentialRevision([REDACTED])';
}

sealed class _AssociationObservation {
  _AssociationObservation(this._owner, _RecordCredentialWorkflow workflow)
    : record = workflow.record,
      _slot = workflow.slot,
      _reference = workflow.reference;

  final Object _owner;
  final RecordView record;
  final RecordCredentialSlotId _slot;
  final CredentialReference? _reference;
  void _requireCurrent(Object owner, _RecordCredentialWorkflow workflow) {
    if (!identical(owner, _owner) ||
        !identical(record, workflow.record) ||
        _slot != workflow.slot ||
        _reference != workflow.requireReference()) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRevision,
      );
    }
  }
}

/// A ready (or confirmed absent) observation. Never external mutation authority.
final class ManagedCredentialObservation extends _AssociationObservation {
  ManagedCredentialObservation._(super.owner, super.workflow, this._contents);

  final _ManagedContents? _contents;
  CredentialSecret? get secret => _contents?.secret;
  ManagedCredentialRevision? get revision => _contents?.revision;
  RecordCredentialStatus get status => _reference == null
      ? RecordCredentialStatus.noReference
      : (_contents == null
            ? RecordCredentialStatus.missingLocal
            : RecordCredentialStatus.stored);

  @override
  String toString() => 'ManagedCredentialObservation([REDACTED])';
}

/// Retained only for explicit reconnection or local cleanup. Not a ready value
/// or permission to replay an interrupted operation.
final class InterruptedManagedCredential extends _AssociationObservation {
  InterruptedManagedCredential._(super.owner, super.workflow, this._pending);

  final _ManagedContents _pending;
  ManagedCredentialRevision get revision => _pending.revision;

  @override
  String toString() => 'InterruptedManagedCredential([REDACTED])';
}

// Equal wire widths: reserving a full-capacity ready value always fits.
enum _ManagedState {
  ready('R'),
  pending('P');

  const _ManagedState(this.wire);
  final String wire;
}

final class _ManagedContents {
  const _ManagedContents(this.secret, this.revision, this.state);

  final CredentialSecret secret;
  final ManagedCredentialRevision revision;
  final _ManagedState state;

  CredentialSecret encode(_CredentialBinding binding) =>
      binding.encode(secret, revision: revision, state: state);

  static _ManagedContents decode(
    CredentialSecret protected,
    _CredentialBinding binding,
  ) {
    final contents = binding.decode(protected);
    return _ManagedContents(
      contents.secret,
      contents.revision!,
      contents.state!,
    );
  }

  void requireMatch(
    _ManagedContents actual,
    _RecordCredentialWorkflow workflow,
  ) {
    if (revision == actual.revision) {
      if (state != actual.state || secret.reveal() != actual.secret.reveal()) {
        // A single revision cannot name two different protected states.
        throw const CredentialFailure(CredentialFailureKind.corruptData);
      }
      return;
    }
    if (state == _ManagedState.ready && actual.state == _ManagedState.pending) {
      // Preserve the fixed association classification through CredentialService's
      // sanitized native boundary. The preflight has not mutated anything.
      workflow.validationFailure = RecordCredentialFailureKind.recoveryRequired;
    }
    throw const CredentialFailure(CredentialFailureKind.preconditionFailed);
  }
}

/// Managed workflows use the retained coordinator, Settings gate and credential
/// queue. Only publishing/removing a reference enters the configuration epoch.
extension ManagedRecordCredentials on RecordCredentialService {
  Future<ManagedCredentialObservation> readManaged(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _observeManaged(workflow, reconcile: false),
  );

  Future<ManagedCredentialObservation> reconcileManaged(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _observeManaged(workflow, reconcile: true),
  );

  Future<ManagedCredentialObservation> _observeManaged(
    _RecordCredentialWorkflow workflow, {
    required bool reconcile,
  }) async {
    final contents = await _readManagedContents(workflow, reconcile: reconcile);
    if (contents?.state == _ManagedState.pending) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.recoveryRequired,
      );
    }
    return ManagedCredentialObservation._(_identity, workflow, contents);
  }

  Future<_ManagedContents?> _readManagedContents(
    _RecordCredentialWorkflow workflow, {
    required bool reconcile,
  }) async {
    final reference = workflow.reference;
    _ManagedContents? contents;
    if (reference != null) {
      await _credentials.read(
        reference,
        reconcile: reconcile,
        validate: (value) => contents = _ManagedContents.decode(
          value,
          workflow.binding(reference),
        ),
        checkAssociation: workflow.checkAssociation,
        checkLive: workflow.checkLive,
      );
    }
    return contents;
  }

  Future<ManagedCredentialObservation> attachManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _establishManaged(workflow, secret, attach: true),
  );

  Future<ManagedCredentialObservation> establishManagedLocal(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _establishManaged(workflow, secret, attach: false),
  );

  Future<ManagedCredentialObservation> _establishManaged(
    _RecordCredentialWorkflow workflow,
    CredentialSecret secret, {
    required bool attach,
  }) async {
    if (attach && workflow.reference != null) {
      // An interrupted association is not an ordinary attached credential.
      await _observeManaged(workflow, reconcile: false);
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.alreadyAttached,
      );
    }
    final reference = attach
        ? CredentialReference.generate()
        : workflow.requireReference();
    final contents = _ManagedContents(
      secret,
      ManagedCredentialRevision._fresh(null),
      _ManagedState.ready,
    );
    final envelope = contents.encode(workflow.binding(reference));
    if (attach) {
      await workflow.setReference(reference);
    } else if ((await _observeManaged(workflow, reconcile: false)).secret !=
        null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.alreadyAttached,
      );
    }
    await _credentials.store(
      reference,
      envelope,
      beforePreflight: workflow.checkAssociation,
      beforeMutation: workflow.beforeMutation,
      checkLive: workflow.checkLive,
    );
    await workflow.validate();
    return ManagedCredentialObservation._(_identity, workflow, contents);
  }

  Future<ManagedCredentialObservation> replaceManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
    CredentialSecret secret,
  ) => _mutations.run(record, slot, (workflow) async {
    final previous = await _expectedReady(workflow, expected);
    final next = await _transitionManaged(
      workflow,
      previous,
      secret,
      _ManagedState.ready,
    );
    return ManagedCredentialObservation._(_identity, workflow, next);
  });

  Future<_ManagedContents> _expectedReady(
    _RecordCredentialWorkflow workflow,
    ManagedCredentialObservation expected,
  ) async {
    expected._requireCurrent(_identity, workflow);
    if (expected._contents case final present?) return present;
    // A historical absence cannot describe a now-pending or newly stored value.
    final actual = await _observeManaged(workflow, reconcile: false);
    throw RecordCredentialFailure(
      actual._contents == null
          ? RecordCredentialFailureKind.missingLocal
          : RecordCredentialFailureKind.staleRevision,
    );
  }

  Future<_ManagedContents> _transitionManaged(
    _RecordCredentialWorkflow workflow,
    _ManagedContents previous,
    CredentialSecret secret,
    _ManagedState state,
  ) async {
    final reference = workflow.requireReference();
    final binding = workflow.binding(reference);
    final contents = _ManagedContents(
      secret,
      ManagedCredentialRevision._fresh(previous.revision),
      state,
    );
    await _credentials.replace(
      reference,
      contents.encode(binding),
      beforePreflight: workflow.checkAssociation,
      validateExisting: (value) => previous.requireMatch(
        _ManagedContents.decode(value, binding),
        workflow,
      ),
      beforeMutation: workflow.beforeMutation,
      checkLive: workflow.checkLive,
    );
    await workflow.validate();
    return contents;
  }

  Future<RecordCredentialResult> forgetManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _forgetManaged(workflow, expected, expected._contents),
  );

  Future<RecordCredentialResult> _forgetManaged(
    _RecordCredentialWorkflow workflow,
    _AssociationObservation expected,
    _ManagedContents? previous,
  ) async {
    final reference = workflow.requireReference();
    expected._requireCurrent(_identity, workflow);
    if (previous != null) {
      final binding = workflow.binding(reference);
      await _credentials.delete(
        reference,
        requirePresent: true,
        beforePreflight: workflow.checkAssociation,
        validateExisting: (value) => previous.requireMatch(
          _ManagedContents.decode(value, binding),
          workflow,
        ),
        beforeMutation: workflow.beforeMutation,
        checkLive: workflow.checkLive,
      );
    } else if ((await _observeManaged(workflow, reconcile: false)).secret !=
        null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRevision,
      );
    }
    // The shared Settings gate still excludes other association workflows.
    // Detach only after confirmed deletion or a fresh confirmed absence.
    await workflow.setReference(null);
    return RecordCredentialResult(
      workflow.record,
      RecordCredentialStatus.noReference,
    );
  }

  Future<ManagedMutationReservation> beginManagedMutation(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
  ) => _mutations.begin(record, slot, expected);

  Future<ManagedCredentialObservation> commitManagedMutation(
    ManagedCredentialReservation reservation,
    CredentialSecret replacement,
  ) => _mutations.settle(reservation, replacement);

  /// The trusted caller has proved that this operation did not mutate external
  /// state. A timeout, disconnect or malformed response is not such proof.
  Future<ManagedCredentialObservation> confirmManagedNoEffect(
    ManagedMutationReservation reservation,
  ) => _mutations.settle(reservation, null);

  Future<void> abandonManagedMutation(
    ManagedCredentialReservation reservation,
  ) => _mutations.abandon(reservation);

  Future<ManagedRecoveryReservation> beginManagedRecovery(
    RecordView record,
    RecordCredentialSlotId slot,
    InterruptedManagedCredential expected,
  ) => _mutations.beginRecovery(record, slot, expected);

  Future<InterruptedManagedCredential> observeInterruptedManaged(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _mutations.run(record, slot, (workflow) async {
    workflow.requireReference();
    final contents = await _readManagedContents(workflow, reconcile: false);
    if (contents == null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.missingLocal,
      );
    }
    if (contents.state != _ManagedState.pending) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.staleRevision,
      );
    }
    return InterruptedManagedCredential._(_identity, workflow, contents);
  });

  /// Establish externally resolved contents, not a no-effect assertion about
  /// some later operation. No automatic restoration of the retained secret.
  Future<ManagedCredentialObservation> recoverManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    InterruptedManagedCredential interrupted,
    CredentialSecret replacement,
  ) => _mutations.run(record, slot, (workflow) async {
    interrupted._requireCurrent(_identity, workflow);
    final next = await _transitionManaged(
      workflow,
      interrupted._pending,
      replacement,
      _ManagedState.ready,
    );
    return ManagedCredentialObservation._(_identity, workflow, next);
  });

  Future<RecordCredentialResult> forgetInterruptedManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    InterruptedManagedCredential interrupted,
  ) => _mutations.run(
    record,
    slot,
    (workflow) => _forgetManaged(workflow, interrupted, interrupted._pending),
  );
}
