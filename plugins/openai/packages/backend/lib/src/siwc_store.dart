import 'dart:async';

import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';

import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';

/// One explicitly selected account record. An observation is evidence, not
/// authority to start a credential-changing operation.
abstract interface class SiwcStore {
  String get hostId;

  /// Synchronous local fence, not a substitute for observing current state.
  void checkLive();
  Future<SiwcObservation> observe({bool reconcile = false});
  Future<void> close();
}

abstract interface class SiwcObservation {
  SiwcProtectedState? get state;
  bool get interrupted;
  Future<SiwcLease> reserve();
  Future<SiwcLease> recover();
  Future<void> release();
}

abstract interface class SiwcLease {
  SiwcProtectedState get state;
  bool get recovery;
  Future<void> commit(SiwcProtectedState replacement);
  Future<void> confirmNoEffect();
  Future<void> abandon();
}

final class SiwcMemoryStore implements SiwcStore {
  SiwcMemoryStore(SiwcProtectedState initial)
    : hostId = initial.hostId,
      _state = initial;

  @override
  final String hostId;
  SiwcProtectedState? _state;
  int _version = 0;
  bool _interrupted = false;
  _MemoryLease? _active;

  @override
  void checkLive() {
    if (_state == null) throw SiwcFailure.generationRetired;
  }

  @override
  Future<SiwcObservation> observe({bool reconcile = false}) async {
    checkLive();
    if (_active != null) throw SiwcFailure.busy;
    return _MemoryObservation(this, _version, _interrupted ? null : _state);
  }

  @override
  Future<void> close() async {
    _state = null;
    _active = null;
  }
}

final class _MemoryObservation implements SiwcObservation {
  _MemoryObservation(this.store, this.version, this.state);
  final SiwcMemoryStore store;
  final int version;
  @override
  final SiwcProtectedState? state;
  @override
  bool get interrupted => state == null;
  bool _released = false;

  @override
  Future<SiwcLease> reserve() => _begin(false);
  @override
  Future<SiwcLease> recover() => _begin(true);

  Future<SiwcLease> _begin(bool recovery) async {
    store.checkLive();
    if (_released) throw SiwcFailure.staleObservation;
    if (store._active != null) throw SiwcFailure.busy;
    if (version != store._version) throw SiwcFailure.staleObservation;
    if (interrupted != recovery) {
      throw interrupted
          ? SiwcFailure.recoveryRequired
          : SiwcFailure.staleObservation;
    }
    store._interrupted = true;
    if (!recovery) store._version++;
    return store._active = _MemoryLease(store, store._state!, recovery);
  }

  @override
  Future<void> release() async => _released = true;
}

final class _MemoryLease implements SiwcLease {
  _MemoryLease(this.store, this.state, this.recovery);
  final SiwcMemoryStore store;
  @override
  final SiwcProtectedState state;
  @override
  final bool recovery;

  void _consume() {
    store.checkLive();
    if (!identical(store._active, this)) throw SiwcFailure.staleObservation;
    store._active = null;
  }

  @override
  Future<void> commit(SiwcProtectedState replacement) async {
    _consume();
    if (replacement.hostId != store.hostId) {
      throw SiwcFailure.invalidStoredState;
    }
    store._state = replacement;
    store._interrupted = false;
    store._version++;
  }

  @override
  Future<void> confirmNoEffect() async {
    if (recovery) throw SiwcFailure.recoveryRequired;
    await commit(state);
  }

  @override
  Future<void> abandon() async => _consume();
}

/// Owns one fresh host capture, never a startup/manual credential grant. No
/// method can recapture or follow an edited record: composition must explicitly
/// close the old store and select again after Attach or Forget.
final class SiwcManagedStore implements SiwcStore {
  SiwcManagedStore._(this._capture, this.recordId, this.hostId);

  static const collection = 'providers';
  static const recordType = 'dev.adele.openai.siwc';
  static const slot = 'session';
  final String recordId;
  @override
  final String hostId;
  final AdeleCredentialCapture _capture;
  SiwcFailure? _retired;
  Future<void>? _closing;
  final _settlements = <Future<void>>{};

  // A ticket is held from allocation through release/settlement. Each ticket
  // can use at most one client call concurrently. Even a burst of concurrent
  // cleanup therefore fits the client's bound, without evicting evidence or
  // queueing unbounded work. Observation and reservation have separate tickets.
  int _tickets = 0;

  static Future<SiwcManagedStore> capture(
    AdeleCredentialClient client, {
    required String recordId,
    required String hostId,
  }) async {
    if (!validSiwcHostId(hostId)) throw SiwcFailure.invalidStoredState;
    final capture = await _mapped(client.captureCurrentConfiguration);
    try {
      if (!capture.isComplete) throw SiwcFailure.staleConfiguration;
      if (!capture.records.any(
        (r) =>
            r['collection'] == collection &&
            r['type'] == recordType &&
            r['id'] == recordId,
      )) {
        throw SiwcFailure.notConfigured;
      }
      return SiwcManagedStore._(capture, recordId, hostId);
    } catch (_) {
      await _mapped(capture.release);
      rethrow;
    }
  }

  // Selection itself is synchronous, validates capture liveness and does no
  // I/O. This also sees a capture fenced internally by the managed client.
  AdeleManagedCredential _select() {
    if (_retired case final reason?) throw reason;
    try {
      return _capture.managedCredential(
        collection: collection,
        recordType: recordType,
        recordId: recordId,
        slot: slot,
      );
    } on AdeleManagedCredentialFailure catch (error) {
      throw _failure(error.kind.name);
    }
  }

  @override
  void checkLive() => _select();

  void _take() {
    if (_tickets >= AdeleManagedCredential.maxConcurrentRequestsPerCapture) {
      throw SiwcFailure.busy;
    }
    _tickets++;
  }

  Future<T> _call<T>(
    Future<T> Function() invoke, {
    bool settling = false,
  }) async {
    try {
      return await _mapped(invoke, settling: settling);
    } on SiwcFailure catch (failure) {
      if (failure == SiwcFailure.staleConfiguration ||
          failure == SiwcFailure.generationRetired) {
        _retired ??= failure;
      }
      rethrow;
    }
  }

  Future<AdeleManagedObservation> _read(bool reconcile) async {
    final selection = _select();
    _take();
    try {
      return await _call(reconcile ? selection.reconcile : selection.read);
    } catch (_) {
      _tickets--;
      rethrow;
    }
  }

  Future<void> _release(AdeleManagedObservation raw) async {
    try {
      await _call(raw.release);
    } finally {
      _tickets--;
    }
  }

  @override
  Future<SiwcObservation> observe({bool reconcile = false}) async {
    final raw = await _read(reconcile);
    try {
      checkLive();
      return switch (raw) {
        AdeleManagedReady(:final payload) => _ManagedObservation(
          this,
          raw,
          _decode(payload),
        ),
        AdeleManagedInterrupted() => _ManagedObservation(this, raw, null),
        AdeleManagedNotConfigured() => throw SiwcFailure.notConfigured,
        AdeleManagedMissingLocally() => throw SiwcFailure.missingLocally,
      };
    } catch (_) {
      await _release(raw);
      rethrow;
    }
  }

  SiwcProtectedState _decode(AdeleManagedPayload payload) =>
      SiwcProtectedState.restore(payload, hostId: hostId);

  String _encode(SiwcProtectedState state) {
    if (state.hostId != hostId) throw SiwcFailure.invalidStoredState;
    try {
      final payload = state.encode();
      if (adeleValidManagedCredentialPayload(payload)) return payload;
    } catch (_) {
      // Never return codec or payload validation diagnostics.
    }
    throw SiwcFailure.invalidStoredState;
  }

  Future<void> attach() => _configure(_Configuration.attach);
  Future<void> establish() => _configure(_Configuration.establish);
  Future<void> forget() => _configure(_Configuration.forget);

  Future<void> _configure(_Configuration operation) async {
    final raw = await _read(false);
    try {
      checkLive();
      String initial() => _encode(
        SiwcProtectedState(hostId: hostId, status: SiwcStatus.unregistered),
      );
      await _settle(
        () => switch ((operation, raw)) {
          (_Configuration.attach, final AdeleManagedNotConfigured evidence) =>
            evidence.attach(initial()),
          (
            _Configuration.establish,
            final AdeleManagedMissingLocally evidence,
          ) =>
            evidence.establish(initial()),
          (_Configuration.forget, final AdeleManagedReady evidence) =>
            evidence.forget(),
          (_Configuration.forget, final AdeleManagedMissingLocally evidence) =>
            evidence.forget(),
          (_Configuration.forget, final AdeleManagedInterrupted evidence) =>
            evidence.forget(),
          (_, AdeleManagedInterrupted _) => throw SiwcFailure.recoveryRequired,
          (_, AdeleManagedNotConfigured _) => throw SiwcFailure.notConfigured,
          (_, AdeleManagedMissingLocally _) => throw SiwcFailure.missingLocally,
          _ => throw SiwcFailure.staleObservation,
        },
      );
      if (operation != _Configuration.establish) {
        _retired ??= SiwcFailure.staleConfiguration;
      }
    } on SiwcFailure catch (error) {
      if (error == SiwcFailure.settlementUnconfirmed) {
        // Never retry a possibly completed configuration change on old evidence.
        _retired ??= SiwcFailure.staleConfiguration;
      }
      rethrow;
    } finally {
      await _release(raw);
    }
  }

  Future<SiwcLease> _begin(
    _ManagedObservation observation,
    bool recovery,
  ) async {
    checkLive();
    _take();
    try {
      final raw = observation.raw;
      final AdeleManagedReservation reservation = switch ((raw, recovery)) {
        (final AdeleManagedReady evidence, false) => await _call(
          evidence.beginMutation,
        ),
        (final AdeleManagedInterrupted evidence, true) => await _call(
          evidence.beginRecovery,
        ),
        (AdeleManagedInterrupted _, false) =>
          throw SiwcFailure.recoveryRequired,
        _ => throw SiwcFailure.staleObservation,
      };
      try {
        checkLive();
        final state = reservation is AdeleManagedRecoveryReservation
            ? _decode(reservation.payload)
            : observation.state!;
        return _ManagedLease(this, reservation, state);
      } catch (_) {
        // Admission succeeded. Even malformed retained state must relinquish
        // exclusion, never confirm no-effect or leave the lease unaccounted for.
        if (_closing == null) await _settle(reservation.abandon);
        rethrow;
      }
    } catch (_) {
      _tickets--;
      rethrow;
    }
  }

  Future<void> _settle(Future<void> Function() invoke) {
    final result = _call(invoke, settling: true);
    final drain = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _settlements.add(drain);
    unawaited(drain.then((_) => _settlements.remove(drain)));
    return result;
  }

  @override
  Future<void> close() {
    _retired ??= SiwcFailure.generationRetired;
    return _closing ??= _close();
  }

  Future<void> _close() async {
    // Do not cut off an already invoked local settlement, and never wait on
    // external OAuth work. Capture release abandons every unconsumed lease,
    // clears observations, and fences authority still in flight on the host.
    if (_settlements.isNotEmpty) await Future.wait(_settlements.toList());
    await _mapped(_capture.release, settling: true);
  }
}

enum _Configuration { attach, establish, forget }

final class _ManagedObservation implements SiwcObservation {
  _ManagedObservation(this.store, this.raw, this.state);
  final SiwcManagedStore store;
  final AdeleManagedObservation raw;
  @override
  final SiwcProtectedState? state;
  @override
  bool get interrupted => raw is AdeleManagedInterrupted;
  Future<void>? _releasing;

  @override
  Future<SiwcLease> reserve() => _begin(false);
  @override
  Future<SiwcLease> recover() => _begin(true);
  Future<SiwcLease> _begin(bool recovery) async {
    if (_releasing != null) throw SiwcFailure.staleObservation;
    return store._begin(this, recovery);
  }

  @override
  Future<void> release() => _releasing ??= store._release(raw);
}

final class _ManagedLease implements SiwcLease {
  _ManagedLease(this.store, this.raw, this.state);
  final SiwcManagedStore store;
  final AdeleManagedReservation raw;
  @override
  final SiwcProtectedState state;
  @override
  bool get recovery => raw is AdeleManagedRecoveryReservation;
  bool _consumed = false;

  Future<void> _use(
    Future<void> Function() invoke, {
    bool abandoning = false,
  }) async {
    if (_consumed) throw SiwcFailure.staleObservation;
    _consumed = true;
    try {
      if (store._closing != null) throw SiwcFailure.generationRetired;
      await store._settle(() async {
        if (!abandoning) {
          try {
            store.checkLive();
          } catch (_) {
            // Locally stale configuration is not itself host-side cleanup.
            await raw.abandon();
            rethrow;
          }
        }
        await invoke();
      });
    } finally {
      store._tickets--;
    }
  }

  @override
  Future<void> commit(SiwcProtectedState replacement) => _use(() async {
    final String payload;
    try {
      payload = store._encode(replacement);
    } catch (_) {
      await raw.abandon();
      rethrow;
    }
    await raw.commit(payload);
  });

  @override
  Future<void> confirmNoEffect() async {
    final reservation = raw;
    if (reservation is! AdeleManagedMutationReservation) {
      throw SiwcFailure.recoveryRequired;
    }
    await _use(reservation.confirmNoEffect);
  }

  @override
  Future<void> abandon() => _use(raw.abandon, abandoning: true);
}

Future<T> _mapped<T>(
  Future<T> Function() invoke, {
  bool settling = false,
}) async {
  try {
    return await invoke();
  } on AdeleManagedCredentialFailure catch (e) {
    throw _failure(e.kind.name, settling: settling);
  } on AdeleCredentialFailure catch (e) {
    throw _failure(e.kind.name, settling: settling);
  }
}

SiwcFailure _failure(String kind, {bool settling = false}) => switch (kind) {
  'notConfigured' => SiwcFailure.notConfigured,
  'missingLocally' => SiwcFailure.missingLocally,
  'invalidPayload' ||
  'invalidCredentialBinding' => SiwcFailure.invalidStoredState,
  'staleConfiguration' => SiwcFailure.staleConfiguration,
  'staleObservation' || 'retiredReservation' => SiwcFailure.staleObservation,
  'busy' => SiwcFailure.busy,
  'recoveryRequired' => SiwcFailure.recoveryRequired,
  'reconciliationRequired' => SiwcFailure.reconciliationRequired,
  'generationUnavailable' => SiwcFailure.generationRetired,
  'credentialAccessFailed' when settling => SiwcFailure.settlementUnconfirmed,
  _ => SiwcFailure.storageUnavailable,
};
