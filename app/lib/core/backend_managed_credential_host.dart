part of 'backend_credential_host.dart';

enum _ManagedMethod {
  managedRead(),
  managedReconcile(),
  managedAttach('observation', true),
  managedEstablish('observation', true),
  managedForget('observation'),
  managedReleaseObservation('observation'),
  managedBegin('observation'),
  managedBeginRecovery('observation'),
  managedCommit('reservation', true),
  managedConfirmNoEffect('reservation'),
  managedAbandon('reservation');

  const _ManagedMethod([this.handle, this.takesPayload = false]);
  final String? handle;
  final bool takesPayload;
}

const _denied = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.notAuthorized,
);
const _busy = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.busy,
);
const _staleObservation = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.staleObservation,
);
const _retiredReservation = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.retiredReservation,
);

/// Transport ownership only. No configuration or protected-state transition is
/// implemented here: both live objects below belong to the association owner.
extension _ManagedCredentialDispatch on BackendCredentialHost {
  Future<Map<String, Object?>> _dispatchManaged(
    int requestId,
    String name,
    Map<Object?, Object?> request,
  ) async {
    final method = _ManagedMethod.values
        .where((m) => m.name == name)
        .firstOrNull;
    if (method == null ||
        request.length !=
            5 +
                (method.handle == null ? 0 : 1) +
                (method.takesPayload ? 1 : 0) ||
        !adeleValidManagedCredentialSelector(
          collection: request['collection'],
          recordType: request['recordType'],
          recordId: request['recordId'],
          slot: request['slot'],
        ) ||
        (method.takesPayload && !request.containsKey('payload')) ||
        (method.handle != null &&
            !adeleValidManagedCredentialHandle(request[method.handle]))) {
      throw _denied;
    }
    final captureHandle = _validateHandle(request['capture']);
    final capture = _captures[captureHandle];
    if (capture == null) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.staleConfiguration,
      );
    }
    final selection = (
      request['collection']! as String,
      request['recordType']! as String,
      request['recordId']! as String,
      request['slot']! as String,
    );
    if (!capture.managed.contains(selection)) throw _denied;
    if (method.takesPayload &&
        !adeleValidManagedCredentialPayload(request['payload'])) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.invalidPayload,
      );
    }
    void validate() {
      _validateGeneration();
      if (!identical(_captures[captureHandle], capture)) {
        throw const AdeleCredentialFailure(
          AdeleCredentialFailureKind.staleConfiguration,
        );
      }
    }

    if (_managedOperations >= BackendCredentialHost.maxManagedOperations) {
      throw _busy;
    }
    _managedOperations++;
    final drain = Completer<void>();
    capture.operations.add(drain.future);
    try {
      final handle = request[method.handle] as String?;
      final payload = request['payload'] as String?;
      Map<String, Object?> reply(Map<String, Object?> result) =>
          BackendCredentialHost._response(requestId, result);
      switch (method.handle) {
        case null:
          if (_observationCount >=
              BackendCredentialHost.maxManagedObservations) {
            throw _busy;
          }
          _observationCount++;
          try {
            final observation =
                await (_associations as CapturedManagedCredentialReader)
                    .observeManagedCredential(
                      capture.records,
                      collection: selection.$1,
                      recordType: selection.$2,
                      recordId: selection.$3,
                      slot: selection.$4,
                      reconcile: method == _ManagedMethod.managedReconcile,
                      validateGeneration: validate,
                    );
            final token = _newHandle(capture);
            final result = _observationResponse(token, observation);
            validate();
            observation.validatePublication();
            capture.observations[token] = (selection, observation);
            return reply(result);
          } on Object {
            _observationCount--;
            rethrow;
          }
        case 'observation':
          final bound = capture.observations[handle];
          if (bound == null || bound.$1 != selection) throw _staleObservation;
          final observation = bound.$2;
          switch (method) {
            case _ManagedMethod.managedReleaseObservation:
              capture.observations.remove(handle);
              _observationCount--;
            case _ManagedMethod.managedAttach:
              if (observation.state != 'notConfigured') throw _staleObservation;
              await observation.attach(payload!);
            case _ManagedMethod.managedEstablish:
              if (observation.state != 'missingLocally') {
                throw _staleObservation;
              }
              await observation.establish(payload!);
              observation.validatePublication();
            case _ManagedMethod.managedForget:
              if (observation.state == 'notConfigured') {
                throw const AdeleManagedCredentialFailure(
                  AdeleManagedCredentialFailureKind.notConfigured,
                );
              }
              await observation.forget();
            case _ManagedMethod.managedBegin ||
                _ManagedMethod.managedBeginRecovery:
              final recovery = method == _ManagedMethod.managedBeginRecovery;
              if (observation.state != (recovery ? 'interrupted' : 'ready')) {
                if (observation.state == 'interrupted') {
                  throw const AdeleManagedCredentialFailure(
                    AdeleManagedCredentialFailureKind.recoveryRequired,
                  );
                }
                throw _staleObservation;
              }
              if (_reservationCount >=
                  BackendCredentialHost.maxManagedReservations) {
                throw _busy;
              }
              _reservationCount++;
              CapturedManagedReservation? authority;
              try {
                authority = await (recovery
                    ? observation.beginRecovery()
                    : observation.beginMutation());
                final token = _newHandle(capture);
                final result = _reservationResponse(token, authority, recovery);
                // No async gap between the last scope/epoch check, installing
                // the one-use authority and committing its response.
                validate();
                authority.validatePublication();
                capture.reservations[token] = (selection, authority);
                return reply(result);
              } on Object {
                if (authority != null) await _abandon(authority);
                _reservationCount--;
                rethrow;
              }
            default:
              throw _denied;
          }
        case 'reservation':
          final bound = capture.reservations[handle];
          if (bound == null || bound.$1 != selection) throw _retiredReservation;
          final reservation = bound.$2;
          if (method == _ManagedMethod.managedConfirmNoEffect &&
              reservation.retainedPayload != null) {
            throw _denied;
          }
          // Consume before awaiting. Release/close tracks this entire invocation
          // as a drain, and the trusted settlement still checks its scope fence.
          capture.reservations.remove(handle);
          try {
            switch (method) {
              case _ManagedMethod.managedAbandon:
                await reservation.abandon();
              case _ManagedMethod.managedConfirmNoEffect:
                await reservation.confirmNoEffect();
                reservation.validatePublication();
              case _ManagedMethod.managedCommit:
                await reservation.commit(payload!);
                reservation.validatePublication();
              default:
                throw _denied;
            }
          } on Object {
            // A bridge-side rejection before coordinator admission must not
            // strand a one-use reservation whose wire handle was consumed.
            if (method != _ManagedMethod.managedAbandon) {
              await _abandon(reservation);
            }
            rethrow;
          } finally {
            _reservationCount--;
          }
        default:
          throw _denied;
      }
      return reply({'done': true});
    } finally {
      capture.operations.remove(drain.future);
      _managedOperations--;
      drain.complete();
      validate();
    }
  }

  String _newHandle(_CredentialCapture capture) {
    String handle;
    do {
      handle = List.generate(
        16,
        (_) => BackendCredentialHost._random
            .nextInt(256)
            .toRadixString(16)
            .padLeft(2, '0'),
      ).join();
    } while (capture.observations.containsKey(handle) ||
        capture.reservations.containsKey(handle));
    return handle;
  }

  Map<String, Object?> _observationResponse(
    String handle,
    CapturedManagedObservation observation,
  ) {
    final state = observation.state;
    final contents = observation.payload;
    if (!const {
          'notConfigured',
          'missingLocally',
          'ready',
          'interrupted',
        }.contains(state) ||
        (state == 'ready'
            ? !adeleValidManagedCredentialPayload(contents)
            : contents != null)) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.credentialAccessFailed,
      );
    }
    return <String, Object?>{
      'observation': handle,
      'state': state,
      if (state == 'ready') 'payload': contents,
    };
  }

  Map<String, Object?> _reservationResponse(
    String handle,
    CapturedManagedReservation authority,
    bool recovery,
  ) {
    final contents = authority.retainedPayload;
    if (recovery
        ? !adeleValidManagedCredentialPayload(contents)
        : contents != null) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.credentialAccessFailed,
      );
    }
    return <String, Object?>{
      'reservation': handle,
      if (recovery) 'payload': contents,
    };
  }

  Future<void> _abandon(CapturedManagedReservation reservation) async {
    try {
      await reservation.abandon();
    } on AdeleManagedCredentialFailure catch (failure) {
      if (failure.kind !=
              AdeleManagedCredentialFailureKind.retiredReservation &&
          failure.kind !=
              AdeleManagedCredentialFailureKind.generationUnavailable) {
        rethrow;
      }
    }
  }

  void _releaseCapture(_CredentialCapture capture) {
    _observationCount -= capture.observations.length;
    capture.observations.clear();
    final drains = [
      ...capture.operations,
      for (final (_, reservation) in capture.reservations.values)
        _abandon(reservation).then((_) {
          _reservationCount--;
        }),
    ];
    capture.reservations.clear();
    _release(capture.records, live: true, drains: drains);
  }
}
