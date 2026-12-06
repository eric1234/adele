import 'package:adele_credential_store/credential_reference.dart';
import 'package:adele_credential_store/protected_value_limits.dart'
    show maximumProtectedValueBytes;

export 'package:adele_credential_store/credential_reference.dart';

/// Bounded opaque text. Deliberate host retrieval is through [reveal], not logs.
/// Dart strings are not zeroizable and this is not host-process isolation.
final class CredentialSecret {
  CredentialSecret(String value) : this._(value, maximumBytes);

  /// Manual record input, its complete protected envelope, and the text
  /// delivered to a declared backend slot retain their smaller policy bound.
  CredentialSecret.manualRecord(String value)
    : this._(value, maximumManualRecordBytes);

  CredentialSecret._(this._value, int limit) {
    if (!_valid(_value, limit)) {
      throw const CredentialFailure(CredentialFailureKind.invalidSecret);
    }
  }

  static const maximumBytes = maximumProtectedValueBytes;
  static const maximumManualRecordBytes = 2560;
  final String _value;

  static bool _valid(String value, int limit) {
    if (value.isEmpty || value.length > limit) return false;
    // Count strict UTF-8 bytes without creating another buffer of secret data.
    var bytes = 0;
    for (var i = 0; i < value.length; i++) {
      final unit = value.codeUnitAt(i);
      if (unit == 0 || (unit >= 0xdc00 && unit <= 0xdfff)) return false;
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++i == value.length) return false;
        final next = value.codeUnitAt(i);
        if (next < 0xdc00 || next > 0xdfff) return false;
        bytes += 4;
      } else {
        bytes += unit < 0x80 ? 1 : (unit < 0x800 ? 2 : 3);
      }
      if (bytes > limit) return false;
    }
    return true;
  }

  String reveal() => _value;

  @override
  String toString() => 'CredentialSecret([REDACTED])';
}

enum CredentialFailureKind {
  invalidReference,
  invalidSecret,
  closed,
  missing,
  alreadyExists,
  preconditionFailed,
  unavailable,
  failed,
  corruptData,
  verificationRequired,
}

/// Safe bounded diagnostics: never retains a native message, details or cause.
final class CredentialFailure implements Exception {
  const CredentialFailure(this.kind, {this.outcomeUncertain = false});

  final CredentialFailureKind kind;

  /// A mutation was invoked but its persistent outcome could not be confirmed.
  /// This does not assert either rollback or success. Do not blindly retry.
  final bool outcomeUncertain;

  @override
  String toString() =>
      'CredentialFailure(${kind.name}, outcomeUncertain: $outcomeUncertain)';
}

/// Narrow host-owned seam. Implementations must throw on inaccessible storage;
/// null/false mean successfully established absence, never an OS failure.
abstract interface class CredentialStorageAdapter {
  Future<bool> contains(CredentialReference reference);
  Future<String?> read(CredentialReference reference);
  Future<void> write(CredentialReference reference, CredentialSecret secret);
  Future<void> delete(CredentialReference reference);
}

/// One explicit host owner's serialized, uncached credential operations.
///
/// Constructing/closing performs no storage I/O. This is NOT cross-process CAS,
/// an OAuth refresh store, or a transaction with configuration/TOML persistence.
final class CredentialService {
  CredentialService(this._storage);

  final CredentialStorageAdapter _storage;
  final Set<CredentialReference> _uncertain = {};
  Future<void> _pending = Future<void>.value();
  Future<void>? _closing;

  /// Local mutation fence only; querying it performs no OS access or retry.
  bool requiresReconciliation(CredentialReference reference) =>
      _uncertain.contains(reference);

  /// No secret material is returned. An adapter may read one entry internally.
  /// Confirmed absence reconciles an uncertain mutation; presence alone cannot
  /// verify replacement contents.
  Future<bool> contains(CredentialReference reference) => _admit(() async {
    final present = await _storage.contains(reference);
    if (!present) _uncertain.remove(reference);
    return present;
  });

  /// Trusted-host-only retrieval. A successful read reconciles uncertain work.
  /// A protected-payload owner validates its envelope before the fence clears.
  /// A missing credential on this machine does not invalidate its reference.
  Future<CredentialSecret?> read(
    CredentialReference reference, {
    void Function(CredentialSecret)? validate,
    void Function()? checkLive,
    Future<void> Function()? checkAssociation,
    bool reconcile = true,
  }) => _admit(() async {
    // The optional association check uses only an already-held Settings gate.
    // Never acquire that gate while holding this queue.
    if (checkAssociation != null) await checkAssociation();
    checkLive?.call();
    if (!reconcile) _requireVerified(reference);
    final value = await _read(reference);
    if (value != null) validate?.call(value);
    // Association reconciliation must not clear a fence on a stale binding.
    // This guard uses the workflow's already-held Settings admission.
    if (checkAssociation != null) await checkAssociation();
    if (reconcile) {
      checkLive?.call();
      _uncertain.remove(reference);
    }
    return value;
  });

  /// Establish a fresh association. The caller allocates/retains the reference
  /// before admission so even an unacknowledged create can be reconciled.
  Future<void> store(
    CredentialReference reference,
    CredentialSecret secret, {
    Future<void> Function()? beforePreflight,
    Future<void> Function()? beforeMutation,
    void Function()? checkLive,
  }) => _admit(
    () => _write(
      reference,
      secret,
      replacing: false,
      beforePreflight: beforePreflight,
      beforeMutation: beforeMutation,
      checkLive: checkLive,
    ),
  );

  Future<void> replace(
    CredentialReference reference,
    CredentialSecret secret, {
    Future<void> Function()? beforePreflight,
    void Function(CredentialSecret)? validateExisting,
    Future<void> Function()? beforeMutation,
    void Function()? checkLive,
  }) => _admit(
    () => _write(
      reference,
      secret,
      replacing: true,
      beforePreflight: beforePreflight,
      validateExisting: validateExisting,
      beforeMutation: beforeMutation,
      checkLive: checkLive,
    ),
  );

  /// Already missing is a confirmed no-op unless the caller requires a
  /// validated present value. No other credential is touched.
  Future<void> delete(
    CredentialReference reference, {
    bool requirePresent = false,
    Future<void> Function()? beforePreflight,
    void Function(CredentialSecret)? validateExisting,
    Future<void> Function()? beforeMutation,
    void Function()? checkLive,
  }) => _admit(() async {
    _requireVerified(reference);
    if (beforePreflight != null) await beforePreflight();
    checkLive?.call();
    if (!await _storage.contains(reference)) {
      if (requirePresent) {
        throw const CredentialFailure(CredentialFailureKind.missing);
      }
      return;
    }
    await _validateExisting(reference, validateExisting, checkLive);
    await beforeMutation?.call();
    checkLive?.call();
    await _mutation(reference, () async {
      await _storage.delete(reference);
      if (await _storage.contains(reference)) {
        throw const CredentialFailure(CredentialFailureKind.failed);
      }
    });
  });

  Future<CredentialSecret?> _read(CredentialReference reference) async {
    final value = await _storage.read(reference);
    if (value == null) return null;
    try {
      return CredentialSecret(value);
    } on CredentialFailure {
      throw const CredentialFailure(CredentialFailureKind.corruptData);
    }
  }

  Future<void> _write(
    CredentialReference reference,
    CredentialSecret secret, {
    required bool replacing,
    Future<void> Function()? beforePreflight,
    void Function(CredentialSecret)? validateExisting,
    Future<void> Function()? beforeMutation,
    void Function()? checkLive,
  }) async {
    _requireVerified(reference);
    if (beforePreflight != null) await beforePreflight();
    checkLive?.call();
    final present = await _storage.contains(reference);
    if (present != replacing) {
      throw CredentialFailure(
        present
            ? CredentialFailureKind.alreadyExists
            : CredentialFailureKind.missing,
      );
    }
    await _validateExisting(reference, validateExisting, checkLive);
    // A cross-service owner can revalidate after queue/preflight waits. A failed
    // guard has not invoked a mutation and must not create an uncertain fence.
    await beforeMutation?.call();
    // A reservation may retire during the asynchronous association check.
    // No await between this last authority check and invoking native storage.
    checkLive?.call();
    await _mutation(reference, () async {
      await _storage.write(reference, secret);
      if ((await _read(reference))?.reveal() != secret.reveal()) {
        throw const CredentialFailure(CredentialFailureKind.failed);
      }
    });
  }

  Future<void> _validateExisting(
    CredentialReference reference,
    void Function(CredentialSecret)? validate,
    void Function()? checkLive,
  ) async {
    if (validate == null) return;
    checkLive?.call();
    final value = await _read(reference);
    if (value == null) {
      throw const CredentialFailure(CredentialFailureKind.missing);
    }
    // Recheck within this queue: another admitted host operation may have
    // changed the protected value since its association owner's earlier read.
    validate(value);
  }

  void _requireVerified(CredentialReference reference) {
    if (_uncertain.contains(reference)) {
      throw const CredentialFailure(
        CredentialFailureKind.verificationRequired,
        outcomeUncertain: true,
      );
    }
  }

  Future<void> _mutation(
    CredentialReference reference,
    Future<void> Function() operation,
  ) async {
    try {
      await operation();
    } on Object catch (error) {
      _uncertain.add(reference);
      throw CredentialFailure(
        error is CredentialFailure ? error.kind : CredentialFailureKind.failed,
        outcomeUncertain: true,
      );
    }
  }

  Future<T> _admit<T>(Future<T> Function() operation) {
    if (_closing != null) {
      return Future.error(
        const CredentialFailure(CredentialFailureKind.closed),
      );
    }
    final result = _pending.then((_) async {
      try {
        return await operation();
      } on CredentialFailure {
        rethrow;
      } on Object {
        throw const CredentialFailure(CredentialFailureKind.failed);
      }
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// Immediately fences new calls and drains all admitted work, including
  /// failures. Native calls are not canceled or automatically repeated.
  /// An OS unlock prompt can keep this pending; a timeout is not a rollback.
  Future<void> close() => _closing ??= _pending.then((_) => _uncertain.clear());
}
