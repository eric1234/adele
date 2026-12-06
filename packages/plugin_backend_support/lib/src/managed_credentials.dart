part of '../adele_backend_credentials.dart';

/// Fixed, payload-free failures. A failed mutation is not proof of rollback.
enum AdeleManagedCredentialFailureKind {
  notAuthorized,
  notConfigured,
  missingLocally,
  invalidCredentialBinding,
  invalidPayload,
  staleConfiguration,
  staleObservation,
  busy,
  storageUnavailable,
  reconciliationRequired,
  recoveryRequired,
  retiredReservation,
  generationUnavailable,
  credentialAccessFailed,
}

final class AdeleManagedCredentialFailure implements Exception {
  const AdeleManagedCredentialFailure(this.kind);
  final AdeleManagedCredentialFailureKind kind;

  @override
  String toString() => 'Managed credential access failed (${kind.name}).';
}

const _managedStaleCapture = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.staleConfiguration,
);
const _managedAccessFailed = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.credentialAccessFailed,
);
const _managedBusy = AdeleManagedCredentialFailure(
  AdeleManagedCredentialFailureKind.busy,
);

/// Wire grammar only. Matching a selector or handle does not confer authority.
bool adeleValidManagedCredentialSelector({
  required Object? collection,
  required Object? recordType,
  required Object? recordId,
  required Object? slot,
}) =>
    backendRecordLocalId(collection, portable: true) &&
    backendRecordTypeId(recordType) &&
    backendRecordLocalId(recordId, portable: true) &&
    backendRecordLocalId(slot);

final _managedHandle = RegExp(r'[0-9a-f]{32}');

/// Observation and reservation handles, not configuration-capture handles.
bool adeleValidManagedCredentialHandle(Object? value) =>
    value is String &&
    value.length == 32 &&
    _managedHandle.matchAsPrefix(value) != null;

/// Outer transport bound. The host separately checks the whole bound envelope.
bool adeleValidManagedCredentialPayload(Object? value) =>
    value is String && _validSecret(value, 65536);

/// Opaque plugin-owned contents. Do not log the deliberately revealed string.
final class AdeleManagedPayload {
  const AdeleManagedPayload._(this._value);
  final String _value;

  String reveal() => _value;

  @override
  String toString() => 'AdeleManagedPayload([REDACTED])';
}

/// Selects one managed slot in a live capture. No native key, reference or
/// revision is an input or result of this API.
final class AdeleManagedCredential {
  AdeleManagedCredential._(
    this._capture,
    this._collection,
    this._recordType,
    this._recordId,
    this._slot,
  );
  final AdeleCredentialCapture _capture;
  final String _collection, _recordType, _recordId, _slot;

  /// Bounds outstanding managed calls across all selectors on this capture.
  /// Capture release does not use an admission slot.
  static const maxConcurrentRequestsPerCapture = 16;

  Future<AdeleManagedObservation> read() => _observe('managedRead');

  /// Explicitly reconciles local storage. A verified pending value is still
  /// interrupted; this operation does not resolve any earlier external effect.
  Future<AdeleManagedObservation> reconcile() => _observe('managedReconcile');

  Future<AdeleManagedObservation> _observe(String method) =>
      _request(method, {}, (result) {
        final handle = result['observation'];
        if (handle is! String || !adeleValidManagedCredentialHandle(handle)) {
          throw _managedAccessFailed;
        }
        return switch (result['state']) {
          'notConfigured' when result.length == 2 =>
            AdeleManagedNotConfigured._(this, handle),
          'missingLocally' when result.length == 2 =>
            AdeleManagedMissingLocally._(this, handle),
          'interrupted' when result.length == 2 => AdeleManagedInterrupted._(
            this,
            handle,
          ),
          'ready' when result.length == 3 => AdeleManagedReady._(
            this,
            handle,
            _payload(result),
          ),
          _ => throw _managedAccessFailed,
        };
      }, allocatesHandle: true);

  Future<T> _request<T>(
    String method,
    Map<String, Object?> fields,
    T Function(Map<String, Object?>) decode, {
    void Function()? onAdmission,
    bool allocatesHandle = false,
    bool retiresHandle = false,
  }) async {
    if (_capture._released) throw _managedStaleCapture;
    if (_capture._managedInFlight >= maxConcurrentRequestsPerCapture) {
      throw _managedBusy;
    }
    if (fields.containsKey('payload') &&
        !adeleValidManagedCredentialPayload(fields['payload'])) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.invalidPayload,
      );
    }
    onAdmission?.call();
    _capture._managedInFlight++;
    try {
      final Object? response;
      try {
        response = await _credentialRequest(_capture._channel, method, {
          'capture': _capture._capture,
          'collection': _collection,
          'recordType': _recordType,
          'recordId': _recordId,
          'slot': _slot,
          ...fields,
        });
      } on AdeleCredentialFailure catch (failure) {
        if (_capture._released) throw _managedStaleCapture;
        if (allocatesHandle || retiresHandle) await _releaseCapture();
        throw _managedTransportFailure(failure);
      }
      if (_capture._released) throw _managedStaleCapture;
      if (response is Map<String, Object?>) {
        if (response.length == 1 && response.containsKey('failure')) {
          for (final kind in AdeleManagedCredentialFailureKind.values) {
            if (response['failure'] == kind.name) {
              // A refused settlement may not have consumed the host reservation
              // (e.g. admission was full). Do not strand a one-use local handle.
              final retired =
                  kind ==
                      AdeleManagedCredentialFailureKind.retiredReservation ||
                  kind == AdeleManagedCredentialFailureKind.staleObservation;
              final uncertain =
                  kind ==
                  AdeleManagedCredentialFailureKind.credentialAccessFailed;
              if ((retiresHandle && !retired) ||
                  (allocatesHandle && uncertain)) {
                await _releaseCapture();
              }
              throw AdeleManagedCredentialFailure(kind);
            }
          }
        } else {
          try {
            return decode(response);
          } on AdeleManagedCredentialFailure {
            // A malformed success cannot tell us whether authority was installed.
          }
        }
      }
      if (allocatesHandle || retiresHandle) await _releaseCapture();
      throw _managedAccessFailed;
    } finally {
      _capture._managedInFlight--;
    }
  }

  /// Never extract or target an untrusted handle from a broken response. Use
  /// the independently known capture, even when admission failed in transport.
  Future<void> _releaseCapture() async {
    try {
      await _capture.release();
    } on AdeleCredentialFailure catch (failure) {
      throw _managedTransportFailure(failure);
    }
  }
}

AdeleManagedCredentialFailure _managedTransportFailure(
  AdeleCredentialFailure failure,
) => switch (failure.kind) {
  AdeleCredentialFailureKind.generationUnavailable =>
    const AdeleManagedCredentialFailure(
      AdeleManagedCredentialFailureKind.generationUnavailable,
    ),
  AdeleCredentialFailureKind.notAuthorized =>
    const AdeleManagedCredentialFailure(
      AdeleManagedCredentialFailureKind.notAuthorized,
    ),
  _ => _managedAccessFailed,
};

AdeleManagedPayload _payload(Map<String, Object?> result) {
  final payload = result['payload'];
  if (payload is! String || !adeleValidManagedCredentialPayload(payload)) {
    throw _managedAccessFailed;
  }
  return AdeleManagedPayload._(payload);
}

void _done(Map<String, Object?> result) {
  if (result.length != 1 || result['done'] != true) throw _managedAccessFailed;
}

/// Evidence only, scoped to one captured association. It cannot authorize an
/// external operation. Release observations when their conditional use ends.
sealed class AdeleManagedObservation {
  AdeleManagedObservation._(this._selection, this._handle);
  final AdeleManagedCredential _selection;
  final String _handle;
  Future<void>? _releasing;

  Future<T> _use<T>(
    String method,
    T Function(Map<String, Object?>) decode, {
    String? payload,
    bool allocatesHandle = false,
  }) => _selection._request(
    method,
    {'observation': _handle, 'payload': ?payload},
    decode,
    allocatesHandle: allocatesHandle,
    onAdmission: () {
      if (_releasing != null) {
        throw const AdeleManagedCredentialFailure(
          AdeleManagedCredentialFailureKind.staleObservation,
        );
      }
    },
  );

  /// Retires only this observation, not reservations already admitted from it.
  Future<void> release() {
    if (_releasing case final pending?) return pending;
    if (_selection._capture._released) return _selection._releaseCapture();
    if (_selection._capture._managedInFlight >=
        AdeleManagedCredential.maxConcurrentRequestsPerCapture) {
      return Future.error(_managedBusy);
    }
    final releasing = Completer<void>();
    _releasing = releasing.future;
    releasing.complete(
      _selection._request(
        'managedReleaseObservation',
        {'observation': _handle},
        _done,
        retiresHandle: true,
      ),
    );
    return releasing.future;
  }

  @override
  String toString() => '$runtimeType([REDACTED])';
}

final class AdeleManagedNotConfigured extends AdeleManagedObservation {
  AdeleManagedNotConfigured._(super.selection, super.handle) : super._();

  /// Conditionally attaches initial contents. Recapture after attachment.
  Future<void> attach(String payload) =>
      _use('managedAttach', _done, payload: payload);
}

final class AdeleManagedMissingLocally extends AdeleManagedObservation {
  AdeleManagedMissingLocally._(super.selection, super.handle) : super._();

  Future<void> establish(String payload) =>
      _use('managedEstablish', _done, payload: payload);
  Future<void> forget() => _use('managedForget', _done);
}

final class AdeleManagedReady extends AdeleManagedObservation {
  AdeleManagedReady._(super.selection, super.handle, this.payload) : super._();
  final AdeleManagedPayload payload;

  /// Only successful admission authorizes the external operation.
  Future<AdeleManagedMutationReservation> beginMutation() =>
      _use('managedBegin', (result) {
        final handle = result['reservation'];
        if (result.length != 1 ||
            handle is! String ||
            !adeleValidManagedCredentialHandle(handle)) {
          throw _managedAccessFailed;
        }
        return AdeleManagedMutationReservation._(_selection, handle);
      }, allocatesHandle: true);
  Future<void> forget() => _use('managedForget', _done);
}

final class AdeleManagedInterrupted extends AdeleManagedObservation {
  AdeleManagedInterrupted._(super.selection, super.handle) : super._();

  /// Obtain exclusive recovery authority before accessing retained contents.
  Future<AdeleManagedRecoveryReservation> beginRecovery() =>
      _use('managedBeginRecovery', (result) {
        final handle = result['reservation'];
        if (result.length != 2 ||
            handle is! String ||
            !adeleValidManagedCredentialHandle(handle)) {
          throw _managedAccessFailed;
        }
        return AdeleManagedRecoveryReservation._(
          _selection,
          handle,
          _payload(result),
        );
      }, allocatesHandle: true);
  Future<void> forget() => _use('managedForget', _done);
}

/// One-use authority backed by verified pending protected state at admission.
sealed class AdeleManagedReservation {
  AdeleManagedReservation._(this._selection, this._handle);
  final AdeleManagedCredential _selection;
  final String _handle;
  bool _consumed = false;

  Future<void> _settle(String method, [String? payload]) => _selection._request(
    method,
    {'reservation': _handle, 'payload': ?payload},
    _done,
    retiresHandle: true,
    onAdmission: () {
      if (_consumed) {
        throw const AdeleManagedCredentialFailure(
          AdeleManagedCredentialFailureKind.retiredReservation,
        );
      }
      _consumed = true;
    },
  );

  Future<void> commit(String replacement) =>
      _settle('managedCommit', replacement);

  /// Relinquishes exclusion without restoring ready contents or rolling back.
  Future<void> abandon() => _settle('managedAbandon');

  @override
  String toString() => '$runtimeType([REDACTED])';
}

final class AdeleManagedMutationReservation extends AdeleManagedReservation {
  AdeleManagedMutationReservation._(super.selection, super.handle) : super._();

  /// Use only when the admitted external operation conclusively had no effect.
  /// Timeout, transport loss and malformed responses are not such evidence.
  Future<void> confirmNoEffect() => _settle('managedConfirmNoEffect');
}

final class AdeleManagedRecoveryReservation extends AdeleManagedReservation {
  AdeleManagedRecoveryReservation._(super.selection, super.handle, this.payload)
    : super._();

  /// For this explicit recovery only, not permission to replay earlier work.
  final AdeleManagedPayload payload;
}
