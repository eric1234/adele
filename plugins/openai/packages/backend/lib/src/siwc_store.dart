import 'dart:async';

import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_plugin_backend_support/adele_backend_records.dart';

import 'openai_siwc_configuration.dart' show OpenAiSiwcConfiguration;
import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';

part 'siwc_capture_scope.dart';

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
  /// The exact capture whose evidence this is. A control owner takes both.
  SiwcStore get store;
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
  @override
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

/// One exact captured record. Each store owns its own host observations and
/// reservations, not the other selections in its capture.
final class SiwcManagedStore implements SiwcStore {
  SiwcManagedStore._(this._scope, this.recordId, this._hostId);

  final String recordId;
  @override
  String get hostId => _hostId ?? (throw SiwcFailure.hostIdentity);
  final String? _hostId;
  final OpenAiSiwcCapture _scope;
  Future<void>? _closing;
  final _settlements = <Future<void>>{};
  final _allocations = <Future<void>>{};
  final _observations = <_StoreObservation>{};
  final _reservations = <_ManagedLease>{};

  static Future<SiwcManagedStore> capture(
    AdeleCredentialClient client, {
    required String recordId,
    required String hostId,
  }) async {
    if (!validSiwcHostId(hostId)) throw SiwcFailure.invalidStoredState;
    final capture = OpenAiSiwcCapture(
      await _mapped(client.captureCurrentConfiguration),
    );
    try {
      final selection = capture.retain(capture.select(recordId));
      try {
        return selection.openStore(hostId: hostId);
      } finally {
        await selection.release();
      }
    } finally {
      await capture.release();
    }
  }

  // Selection itself is synchronous, validates capture liveness and does no
  // I/O. This also sees a capture fenced internally by the managed client.
  AdeleManagedCredential _select() {
    if (_closing != null) throw SiwcFailure.generationRetired;
    return _scope._credential(recordId);
  }

  @override
  void checkLive() => _select();

  Future<T> _call<T>(
    Future<T> Function() invoke, {
    bool settling = false,
  }) async {
    try {
      return await _mapped(invoke, settling: settling);
    } on SiwcFailure catch (failure) {
      if (failure == SiwcFailure.staleConfiguration) {
        _scope._staleRecords.add(recordId);
      } else if (failure == SiwcFailure.generationRetired) {
        _scope._generationFailure ??= failure;
      }
      rethrow;
    }
  }

  // Each allocation reserves its own cleanup capacity through settlement. The
  // bound spans the whole capture; rejected calls never enter the drain set.
  Future<T> _allocate<T>(Future<T> Function(AdeleManagedCredential) run) async {
    final selection = _select();
    _scope._take();
    return _track(_allocations, () => run(selection));
  }

  Future<AdeleManagedObservation> _read(
    AdeleManagedCredential selection,
    bool reconcile,
  ) async {
    try {
      return await _call(reconcile ? selection.reconcile : selection.read);
    } catch (_) {
      _scope._tickets--;
      rethrow;
    }
  }

  Future<void> _release(AdeleManagedObservation raw) async {
    try {
      await _call(raw.release);
    } finally {
      _scope._tickets--;
    }
  }

  @override
  Future<SiwcObservation> observe({bool reconcile = false}) =>
      _allocate((selection) => _observe(selection, reconcile));

  Future<SiwcObservation> _observe(
    AdeleManagedCredential selection,
    bool reconcile,
  ) async {
    final raw = await _read(selection, reconcile);
    try {
      checkLive();
      final observation = switch (raw) {
        AdeleManagedReady(:final payload) => _ManagedObservation(
          this,
          raw,
          _decode(payload),
        ),
        AdeleManagedInterrupted() => _ManagedObservation(this, raw, null),
        AdeleManagedNotConfigured() => throw SiwcFailure.notConfigured,
        AdeleManagedMissingLocally() => throw SiwcFailure.missingLocally,
      };
      _observations.add(observation);
      return observation;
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

  /// The returned lifecycle identifies precisely the newly established local
  /// state, including across a required post-attach configuration recapture.
  Future<String> attach({void Function()? checkLive}) =>
      _allocate((s) => _initialize(s, attach: true, checkAdmission: checkLive));
  Future<String> establish({void Function()? checkLive}) => _allocate(
    (s) => _initialize(s, attach: false, checkAdmission: checkLive),
  );

  Future<String> _initialize(
    AdeleManagedCredential selection, {
    required bool attach,
    void Function()? checkAdmission,
  }) async {
    final raw = await _read(selection, false);
    try {
      checkLive();
      checkAdmission?.call();
      final initial = SiwcProtectedState.unregistered(hostId);
      await _configure(
        () => switch ((attach, raw)) {
          (true, final AdeleManagedNotConfigured evidence) => evidence.attach(
            _encode(initial),
          ),
          (false, final AdeleManagedMissingLocally evidence) =>
            evidence.establish(_encode(initial)),
          (_, AdeleManagedInterrupted _) => throw SiwcFailure.recoveryRequired,
          (_, AdeleManagedNotConfigured _) => throw SiwcFailure.notConfigured,
          (_, AdeleManagedMissingLocally _) => throw SiwcFailure.missingLocally,
          _ => throw SiwcFailure.staleObservation,
        },
        newReference: attach,
      );
      return initial.lifecycle!;
    } finally {
      await _release(raw);
    }
  }

  Future<void> _configure(
    Future<void> Function() invoke, {
    required bool newReference,
  }) async {
    try {
      await _settle(invoke);
      if (newReference) _scope._staleRecords.add(recordId);
    } on SiwcFailure catch (error) {
      if (error == SiwcFailure.settlementUnconfirmed) {
        // Never retry a possibly completed configuration change on old evidence.
        _scope._staleRecords.add(recordId);
      }
      rethrow;
    }
  }

  /// Deliberately authorize local deletion, never remote cleanup. Inspect and
  /// delete using the same host observation. The exceptional mode can discard
  /// an unreadable *plugin payload*, never an invalid host envelope/binding.
  Future<SiwcForgetObservation> observeForForget({
    bool localOnly = false,
  }) => _allocate((selection) async {
    final raw = await _read(selection, false); // All host failures propagate.
    try {
      checkLive();
      final Future<void> Function() forget;
      switch (raw) {
        case AdeleManagedNotConfigured():
          throw SiwcFailure.notConfigured;
        case AdeleManagedMissingLocally():
          if (!localOnly) throw SiwcFailure.missingLocally;
          forget = raw.forget;
        case AdeleManagedInterrupted():
          if (!localOnly) throw SiwcFailure.recoveryRequired;
          forget = raw.forget;
        case AdeleManagedReady(:final payload):
          SiwcProtectedState? state;
          try {
            state = _decode(payload);
          } on SiwcFailure catch (reason) {
            if (!localOnly || reason != SiwcFailure.invalidStoredState) rethrow;
          }
          if (state != null) {
            if (state.session != null || state.priorRenewables.isNotEmpty) {
              throw SiwcFailure.signOutRequired;
            }
            if (state.unknownRemote && !localOnly) {
              throw SiwcFailure.localOnlyRequired;
            }
          }
          forget = raw.forget;
      }
      final observation = SiwcForgetObservation._(this, raw, forget);
      _observations.add(observation);
      return observation;
    } catch (_) {
      await _release(raw);
      rethrow;
    }
  });

  Future<SiwcLease> _begin(
    _ManagedObservation observation,
    bool recovery,
  ) async {
    try {
      final raw = observation._raw;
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
        final lease = _ManagedLease(this, reservation, state);
        _reservations.add(lease);
        return lease;
      } catch (_) {
        // Admission succeeded. Even malformed retained state must relinquish
        // exclusion, never confirm no-effect or leave the lease unaccounted for.
        await _settle(reservation.abandon);
        rethrow;
      }
    } catch (_) {
      _scope._tickets--;
      rethrow;
    }
  }

  Future<T> _track<T>(
    Set<Future<void>> pending,
    Future<T> Function() invoke,
  ) async {
    final drain = Completer<void>();
    pending.add(drain.future);
    try {
      return await invoke();
    } finally {
      pending.remove(drain.future);
      drain.complete();
    }
  }

  Future<void> _settle(Future<void> Function() invoke) =>
      _track(_settlements, () => _call(invoke, settling: true));

  @override
  Future<void> close() {
    if (_closing case final closing?) return closing;
    final done = Completer<void>();
    _closing = done.future; // Fence before any cleanup or host call.
    done.complete(_close());
    return done.future;
  }

  Future<void> _close() async {
    try {
      // On final release the client/host fence late allocation themselves.
      // Otherwise account for every local admission, even if it returns a new
      // handle after close. Never wait for browser or external HTTP work.
      final pending = [
        ..._settlements,
        if (_scope._owners > 1) ...[
          ..._allocations,
          for (final observation in _observations.toList())
            observation.release(),
          for (final lease in _reservations.toList()) lease._retire(),
        ],
      ];
      if (pending.isNotEmpty) await Future.wait(pending);
    } finally {
      _observations.clear();
      _reservations.clear();
      await _scope._drop();
    }
  }
}

abstract base class _StoreObservation {
  _StoreObservation(this._store, this._raw);
  final SiwcManagedStore _store;
  final AdeleManagedObservation _raw;
  Future<void>? _releasing;
  Future<void> release() {
    if (_releasing case final pending?) return pending;
    final done = Completer<void>();
    _releasing = done.future;
    done.complete(
      _store
          ._release(_raw)
          .whenComplete(() => _store._observations.remove(this)),
    );
    return done.future;
  }
}

final class SiwcForgetObservation extends _StoreObservation {
  SiwcForgetObservation._(super.store, super.raw, this._forget);
  final Future<void> Function() _forget;
  Future<void>? _deleting;

  Future<void> forget() async {
    if (_releasing != null || _deleting != null) {
      throw SiwcFailure.staleObservation;
    }
    _store.checkLive();
    await (_deleting = _store._configure(_forget, newReference: true));
  }

  @override
  Future<void> release() async {
    // Keep the evidence's one ticket until the conditional write drains. Do not
    // spend its reserved cleanup slot on a concurrent second host request.
    if (_deleting case final pending?) {
      try {
        await pending;
      } catch (_) {
        // The forget caller receives the failure; evidence still needs release.
      }
    }
    await super.release();
  }
}

final class _ManagedObservation extends _StoreObservation
    implements SiwcObservation {
  _ManagedObservation(super.store, super.raw, this.state);
  @override
  SiwcManagedStore get store => _store;
  @override
  final SiwcProtectedState? state;
  @override
  bool get interrupted => _raw is AdeleManagedInterrupted;

  @override
  Future<SiwcLease> reserve() => _begin(false);
  @override
  Future<SiwcLease> recover() => _begin(true);
  Future<SiwcLease> _begin(bool recovery) async {
    if (_releasing != null) throw SiwcFailure.staleObservation;
    return store._allocate((_) => store._begin(this, recovery));
  }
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
    bool retiring = false,
  }) async {
    if (_consumed) throw SiwcFailure.staleObservation;
    if (!retiring && store._closing != null) {
      throw SiwcFailure.generationRetired;
    }
    _consumed = true;
    store._reservations.remove(this);
    try {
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
      store._scope._tickets--;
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

  Future<void> _retire() => _use(raw.abandon, abandoning: true, retiring: true);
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
  'notAuthorized' => SiwcFailure.notAuthorized,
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
