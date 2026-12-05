part of 'global_settings_service.dart';

/// Protected content identity, not a configuration revision or access grant.
final class ManagedCredentialRevision {
  const ManagedCredentialRevision._(this._value);

  static final _random = Random.secure();
  static final _format = RegExp(r'^rev1_[0-9a-f]{32}$');
  final String _value;

  static ManagedCredentialRevision _fresh(ManagedCredentialRevision? previous) {
    ManagedCredentialRevision next;
    do {
      final hex = List.generate(
        16,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      next = ManagedCredentialRevision._('rev1_$hex');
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

/// Returned only to trusted managed lifecycle callers, never generic Settings
/// inspection or backend delivery. A missing-local observation is bound too.
final class ManagedCredentialObservation {
  ManagedCredentialObservation._(
    this._owner,
    _RecordCredentialWorkflow workflow,
    this._contents,
  ) : record = workflow.record,
      _slot = workflow.slot,
      _reference = workflow.reference;

  final Object _owner;
  final RecordView record;
  final RecordCredentialSlotId _slot;
  final CredentialReference? _reference;
  final _ManagedContents? _contents;
  CredentialSecret? get secret => _contents?.secret;
  ManagedCredentialRevision? get revision => _contents?.revision;
  RecordCredentialStatus get status => _reference == null
      ? RecordCredentialStatus.noReference
      : (_contents == null
            ? RecordCredentialStatus.missingLocal
            : RecordCredentialStatus.stored);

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

  @override
  String toString() => 'ManagedCredentialObservation([REDACTED])';
}

final class _ManagedContents {
  const _ManagedContents(this.secret, this.revision);

  final CredentialSecret secret;
  final ManagedCredentialRevision revision;

  CredentialSecret encode(Map<String, Object> binding) => CredentialSecret(
    jsonEncode({
      ...binding,
      'revision': revision._value,
      'secret': secret.reveal(),
    }),
  );

  static _ManagedContents decode(
    CredentialSecret protected,
    Map<String, Object> binding,
  ) {
    try {
      // CredentialService checked the actual stored text (not a compact
      // re-encoding). The v2 object is flat; reject ambiguous duplicate keys.
      final seen = <String>{};
      final value = jsonDecode(
        protected.reveal(),
        reviver: (key, value) {
          if (key != null && (key is! String || !seen.add(key))) {
            throw const FormatException();
          }
          return value;
        },
      );
      if (value is! Map<String, dynamic> ||
          value.length != binding.length + 2 ||
          value['version'] is! int ||
          binding.entries.any((entry) => value[entry.key] != entry.value)) {
        throw const FormatException();
      }
      final revision = value['revision'];
      if (revision is! String ||
          revision.length != 37 ||
          !ManagedCredentialRevision._format.hasMatch(revision)) {
        throw const FormatException();
      }
      return _ManagedContents(
        CredentialSecret(value['secret'] as String),
        ManagedCredentialRevision._(revision),
      );
    } on Object {
      // Parser/type errors can include the input. Do not retain them.
      throw const CredentialFailure(CredentialFailureKind.corruptData);
    }
  }

  void requireMatch(_ManagedContents actual) {
    if (revision != actual.revision) {
      throw const CredentialFailure(CredentialFailureKind.preconditionFailed);
    }
    if (secret.reveal() != actual.secret.reveal()) {
      // A single revision cannot name two different payloads.
      throw const CredentialFailure(CredentialFailureKind.corruptData);
    }
  }
}

/// Managed workflows use the retained coordinator, Settings gate and credential
/// queue. Only publishing/removing a reference enters the configuration epoch.
extension ManagedRecordCredentials on RecordCredentialService {
  Future<ManagedCredentialObservation> readManaged(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _admit(
    record,
    slot,
    (workflow) => _observeManaged(workflow, reconcile: false),
    kind: RecordCredentialKind.managed,
  );

  Future<ManagedCredentialObservation> reconcileManaged(
    RecordView record,
    RecordCredentialSlotId slot,
  ) => _admit(
    record,
    slot,
    (workflow) => _observeManaged(workflow, reconcile: true),
    kind: RecordCredentialKind.managed,
  );

  Future<ManagedCredentialObservation> _observeManaged(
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
      );
    }
    return ManagedCredentialObservation._(_identity, workflow, contents);
  }

  Future<ManagedCredentialObservation> attachManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _admit(
    record,
    slot,
    (workflow) => _establishManaged(workflow, secret, attach: true),
    kind: RecordCredentialKind.managed,
  );

  Future<ManagedCredentialObservation> establishManagedLocal(
    RecordView record,
    RecordCredentialSlotId slot,
    CredentialSecret secret,
  ) => _admit(
    record,
    slot,
    (workflow) => _establishManaged(workflow, secret, attach: false),
    kind: RecordCredentialKind.managed,
  );

  Future<ManagedCredentialObservation> _establishManaged(
    _RecordCredentialWorkflow workflow,
    CredentialSecret secret, {
    required bool attach,
  }) async {
    if (attach && workflow.reference != null) {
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
    );
    await workflow.validate();
    return ManagedCredentialObservation._(_identity, workflow, contents);
  }

  Future<ManagedCredentialObservation> replaceManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
    CredentialSecret secret,
  ) => _admit(record, slot, (workflow) async {
    final reference = workflow.requireReference();
    expected._requireCurrent(_identity, workflow);
    final previous = expected._contents;
    if (previous == null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.missingLocal,
      );
    }
    final binding = workflow.binding(reference);
    final contents = _ManagedContents(
      secret,
      ManagedCredentialRevision._fresh(previous.revision),
    );
    await _credentials.replace(
      reference,
      contents.encode(binding),
      beforePreflight: workflow.checkAssociation,
      validateExisting: (value) =>
          previous.requireMatch(_ManagedContents.decode(value, binding)),
      beforeMutation: workflow.beforeMutation,
    );
    await workflow.validate();
    return ManagedCredentialObservation._(_identity, workflow, contents);
  }, kind: RecordCredentialKind.managed);

  Future<RecordCredentialResult> forgetManaged(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
  ) => _admit(record, slot, (workflow) async {
    final reference = workflow.requireReference();
    expected._requireCurrent(_identity, workflow);
    if (expected._contents case final previous?) {
      final binding = workflow.binding(reference);
      await _credentials.delete(
        reference,
        requirePresent: true,
        beforePreflight: workflow.checkAssociation,
        validateExisting: (value) =>
            previous.requireMatch(_ManagedContents.decode(value, binding)),
        beforeMutation: workflow.beforeMutation,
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
  }, kind: RecordCredentialKind.managed);
}
