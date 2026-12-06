part of 'global_settings_service.dart';

/// One-use authority. Neither a reference nor a revision can construct it.
/// The owner, not the consumer, retains the lock and pending observation.
final class ManagedMutationReservation {
  ManagedMutationReservation._();

  @override
  String toString() => 'ManagedMutationReservation([REDACTED])';
}

final class _HeldMutation {
  _HeldMutation(this.lock, this.interrupted, this.epoch);

  final _ManagedAssociationLock lock;
  final InterruptedManagedCredential interrupted;
  final (int, int) epoch;
  Completer<void>? settling;
}

/// Association exclusion precedes Settings workflow admission, which precedes
/// CredentialService admission. Only the association lock spans external work.
final class _ManagedMutationCoordinator {
  _ManagedMutationCoordinator(this.host);

  final RecordCredentialService host;
  final _live = Map<ManagedMutationReservation, _HeldMutation>.identity();
  final _local = <Future<void>>{};
  Future<void>? _closing;

  void _requireOpen() {
    if (_closing != null ||
        host._closing != null ||
        host._settings._closing != null) {
      throw const RecordCredentialFailure(
        RecordCredentialFailureKind.closed,
        preservesApplyState: true,
      );
    }
  }

  Future<T> _track<T>(Future<T> Function() operation) {
    // Include acquisition and descriptor close, not just the shorter Settings
    // workflow. Never make owner shutdown wait on the external caller.
    final result = Future<T>.sync(() {
      _requireOpen();
      host._settings._managedOwners.add(this);
      return operation();
    });
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _local.add(settled);
    unawaited(
      settled.then((_) {
        _local.remove(settled);
        if (_closing == null && _live.isEmpty && _local.isEmpty) {
          host._settings._managedOwners.remove(this);
        }
      }),
    );
    return result;
  }

  Future<T> run<T>(
    RecordView record,
    RecordCredentialSlotId slot,
    Future<T> Function(_RecordCredentialWorkflow) workflow,
  ) => _track(() async {
    final lock = await _ManagedAssociationLock.acquire(
      host._settings,
      record,
      slot,
    );
    try {
      return await host._admit(
        record,
        slot,
        workflow,
        kind: RecordCredentialKind.managed,
      );
    } finally {
      await lock.release();
    }
  });

  Future<ManagedMutationReservation> begin(
    RecordView record,
    RecordCredentialSlotId slot,
    ManagedCredentialObservation expected,
  ) => _track(() async {
    final lock = await _ManagedAssociationLock.acquire(
      host._settings,
      record,
      slot,
    );
    try {
      final held = await host._admit(
        record,
        slot,
        (workflow) async {
          final previous = await host._expectedReady(workflow, expected);
          final pending = await host._transitionManaged(
            workflow,
            previous,
            previous.secret,
            _ManagedState.pending,
          );
          return _HeldMutation(
            lock,
            InterruptedManagedCredential._(host._identity, workflow, pending),
            workflow.epoch!,
          );
        },
        kind: RecordCredentialKind.managed,
        requireLive: _requireOpen,
      );
      _requireOpen();
      final authority = ManagedMutationReservation._();
      _live[authority] = held;
      return authority;
    } on Object {
      await lock.release();
      rethrow;
    }
  });

  static const _retired = RecordCredentialFailure(
    RecordCredentialFailureKind.staleRevision,
  );

  Future<ManagedCredentialObservation> settle(
    ManagedMutationReservation reservation,
    CredentialSecret? replacement,
  ) => _track(() async {
    final held = _live[reservation];
    if (held == null || held.settling != null) throw _retired;
    // Consume settlement authority before any await. Only this call releases
    // the descriptor; consumer/owner retirement can fence and join it.
    final drain = held.settling = Completer<void>();
    void requireLive() {
      _requireOpen();
      if (!identical(_live[reservation], held)) throw _retired;
    }

    final ManagedCredentialObservation result;
    final bool liveOnRelease;
    try {
      final interrupted = held.interrupted;
      result = await host._admit(
        interrupted.record,
        interrupted._slot,
        (workflow) async {
          interrupted._requireCurrent(host._identity, workflow);
          final contents = await host._transitionManaged(
            workflow,
            interrupted._pending,
            replacement ?? interrupted.retainedSecret,
            _ManagedState.ready,
          );
          return ManagedCredentialObservation._(
            host._identity,
            workflow,
            contents,
          );
        },
        kind: RecordCredentialKind.managed,
        requireLive: requireLive,
        expectedEpoch: held.epoch,
      );
    } finally {
      try {
        await held.lock.release();
      } finally {
        liveOnRelease = identical(_live.remove(reservation), held);
        drain.complete();
      }
    }
    _requireOpen();
    // Retirement cannot cancel an invoked write, but fences late delivery.
    if (!liveOnRelease) throw _retired;
    return result;
  });

  Future<void> abandon(ManagedMutationReservation reservation) => _track(() {
    final held = _live.remove(reservation) ?? (throw _retired);
    return held.settling?.future ?? held.lock.release();
  });

  Future<void> close() => _closing ??= _drain();

  Future<void> _drain() async {
    final unresolved = _live.values.toList();
    _live.clear();
    try {
      await Future.wait([
        ..._local,
        for (final held in unresolved)
          if (held.settling == null) held.lock.release(),
      ]);
    } finally {
      host._settings._managedOwners.remove(this);
    }
  }
}
