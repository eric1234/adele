import 'dart:async';

import 'openai_browser_launcher.dart' show OpenAiBrowserLauncher;
import 'siwc_authorization.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';
import 'siwc_store.dart';

enum SiwcRevocation { confirmed, noRefreshToken, unconfirmed }

/// Either an already selected lifecycle or a configured instance's first open.
/// Only [SiwcAuth] can issue the binding that actually authorizes a request.
abstract interface class SiwcBindingSource {
  FutureOr<SiwcAuthBinding> selectBinding();
}

/// A binding follows rotations, never another sign-in. Consumers must validate
/// the attempt snapshot after opening the connection, then synchronously check
/// their own cancellation and borrow the bearer in the same submission turn.
final class SiwcAuthBinding implements SiwcBindingSource {
  SiwcAuthBinding._(this._owner, this._lifecycle);
  final SiwcAuth _owner;
  final String? _lifecycle;

  @override
  SiwcAuthBinding selectBinding() => this;

  Future<SiwcSession> acquire() => _owner._acquire(_lifecycle);
  Future<void> validate(SiwcSession snapshot) =>
      _owner._validate(_lifecycle, snapshot);
  String accessToken(SiwcSession snapshot) =>
      _owner._accessToken(_lifecycle, snapshot);
}

/// One deliberate authorization, including the time before its host admission.
/// It never cancels another operation on the owner, or retracts a commit.
final class SiwcAuthorizationCancellation {
  bool _claimed = false, _cancelled = false;
  SiwcAttempt? _attempt;
  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _attempt?.cancel();
  }

  void _check() {
    if (_cancelled) throw SiwcFailure.cancelled;
  }
}

SiwcProtectedState _active(
  SiwcSession session,
  String lifecycle, {
  Set<String> prior = const {},
  bool unknown = false,
}) => SiwcProtectedState(
  hostId: session.registration.hostId,
  status: SiwcStatus.active,
  registration: session.registration,
  session: session,
  lifecycle: lifecycle,
  priorRenewables: prior,
  unknownRemote: unknown,
);

/// One OAuth owner for one selected association. The last validated snapshot
/// supports synchronous local fencing and reflection guards; it is not a read
/// authority. Only the store can authorize a mutation of the external session.
final class SiwcAuth {
  factory SiwcAuth(
    SiwcSession initial, {
    SiwcHttp? http,
    DateTime Function() now = DateTime.now,
    Duration revocationBackoff = const Duration(milliseconds: 500),
  }) {
    final state = _active(initial, newSiwcLifecycle());
    return SiwcAuth._(
      SiwcMemoryStore(state),
      state,
      http ?? SiwcHttp(),
      now,
      revocationBackoff,
    );
  }

  SiwcAuth._(
    this._store,
    SiwcProtectedState? initial,
    this._http,
    this._now,
    this.revocationBackoff, {
    SiwcObservation? selection,
  }) : _selection = selection,
       _exactControl = selection != null {
    _remember(initial);
  }

  /// Transfers the selected evidence AND its store. For a deliberate control,
  /// reserve the exact checked observation; never reopen even an apparently
  /// identical registration or another interrupted operation. To publish just
  /// the selected binding, call [releaseSelection] before handing off ownership.
  factory SiwcAuth.fromObservation(
    SiwcObservation selected, {
    SiwcHttp? http,
    DateTime Function() now = DateTime.now,
    Duration revocationBackoff = const Duration(milliseconds: 500),
  }) => SiwcAuth._(
    selected.store,
    selected.state,
    http ?? SiwcHttp(),
    now,
    revocationBackoff,
    selection: selected,
  );

  /// Takes ownership of the exact store/capture, including on failed open.
  /// Reconciliation is an explicit storage operation, not remote recovery.
  static Future<SiwcAuth> open(
    SiwcStore store, {
    SiwcHttp? http,
    DateTime Function() now = DateTime.now,
    Duration revocationBackoff = const Duration(milliseconds: 500),
    bool reconcile = false,
  }) async {
    try {
      final observation = await store.observe(reconcile: reconcile);
      final state = observation.state;
      await observation.release();
      store.checkLive();
      return SiwcAuth._(
        store,
        state,
        http ?? SiwcHttp(),
        now,
        revocationBackoff,
      );
    } catch (_) {
      http?.close();
      await store.close();
      rethrow;
    }
  }

  final SiwcStore _store;
  final SiwcHttp _http;
  final DateTime Function() _now;
  final Duration revocationBackoff;
  SiwcRegistration? _registration;
  SiwcRegistration? get registration => _registration;
  String? _lifecycle;
  SiwcStatus? _status;
  // Only for projecting a selection or acknowledged commit. Not read authority.
  SiwcProtectedState? _selectedState;
  SiwcProtectedState? get selectedState => _selectedState;
  SiwcSession? get _snapshot => _selectedState?.session;
  int _revision = 0;
  // Local change counter for the live development proof, not host authority.
  int get revision => _revision;
  bool _retired = false, _logoutFence = false, _settlementLost = false;
  bool _dataPlaneFenced = false;
  SiwcObservation? _selection;
  final bool _exactControl;
  SiwcFailure? _cooldown;
  DateTime? _retryAt;
  SiwcAttempt? _attempt;
  Future<SiwcSession>? _acquiring, _reauthorizing;
  Future<SiwcRevocation>? _signingOut;
  Future<void>? _closing;

  void _remember(SiwcProtectedState? state) {
    _registration = state?.registration;
    _status = state?.status;
    _lifecycle = state?.lifecycle;
    _selectedState = state;
    _cooldown = null;
    _retryAt = null;
  }

  static DateTime? _renewalAt(SiwcSession? s) {
    if (s == null || s.refreshToken == null || s.expiresIn == null) return null;
    final tenth = Duration(seconds: s.expiresIn!) ~/ 10;
    const cap = Duration(minutes: 5);
    return s.expiresAt!.subtract(tenth < cap ? tenth : cap);
  }

  DateTime? get renewalAt => _renewalAt(_snapshot);
  bool isSelectedBy(OpenAiSiwcCapture capture, String recordId) =>
      capture.ownsStore(_store, recordId);

  /// Rejects even already-issued bindings now. An admitted rotation must
  /// settle on its original lease; this fence is not retirement or rollback.
  Future<void> fenceDataPlane() {
    _dataPlaneFenced = true;
    return _settled(_acquiring);
  }

  Future<void> releaseSelection() async {
    final selected = _selection;
    _selection = null;
    await selected?.release();
  }

  SiwcAuthBinding bind() => SiwcAuthBinding._(this, _lifecycle);

  void _live() {
    if (_retired) throw SiwcFailure.sessionChanged;
    if (_settlementLost) throw SiwcFailure.settlementUnconfirmed;
    _store.checkLive();
  }

  void _check(String? lifecycle, {bool admitted = false}) {
    _live();
    if ((!admitted && _dataPlaneFenced) ||
        _logoutFence ||
        lifecycle != _lifecycle) {
      throw SiwcFailure.sessionChanged;
    }
    if (_reauthorizing != null) throw SiwcFailure.busy;
  }

  void _selected(SiwcProtectedState s) {
    if (s.hostId != _store.hostId ||
        _status != s.status ||
        _lifecycle != s.lifecycle ||
        (_registration == null
            ? s.registration != null
            : s.registration == null ||
                  !_registration!.sameAccount(s.registration!))) {
      _selectedState = null;
      throw SiwcFailure.sessionChanged;
    }
  }

  SiwcProtectedState _ready(SiwcObservation observation) {
    final state = observation.state;
    if (state == null) {
      _selectedState = null;
      throw SiwcFailure.recoveryRequired;
    }
    _selected(state);
    return state;
  }

  String _accessToken(String? lifecycle, SiwcSession captured) {
    _check(lifecycle);
    if (!identical(_snapshot, captured)) throw SiwcFailure.sessionChanged;
    if (_renewing) throw SiwcFailure.busy;
    if (_cooldown case final reason?
        when reason != SiwcFailure.refreshTooEarly) {
      throw reason;
    }
    return captured.requirePlanAccessToken(_now());
  }

  Future<void> _validate(String? lifecycle, SiwcSession snapshot) async {
    _accessToken(lifecycle, snapshot);
    final observation = await _store.observe();
    try {
      _check(lifecycle);
      final state = _ready(observation);
      if (state.session?.sameCredentials(snapshot) != true) {
        if (identical(_snapshot, snapshot)) _selectedState = null;
        throw SiwcFailure.sessionChanged;
      }
    } finally {
      await observation.release();
    }
    _accessToken(lifecycle, snapshot);
  }

  Future<SiwcSession> _acquire(String? lifecycle) async {
    _check(lifecycle);
    final result = await (_acquiring ??=
        Future.microtask(() => _load(lifecycle)).whenComplete(() {
          _acquiring = null;
          _renewing = false;
        }));
    _accessToken(lifecycle, result);
    return result;
  }

  bool _renewing = false;
  Future<SiwcSession> _load(String? lifecycle) async {
    // One re-observation on a stale reservation, and one after settlement.
    // Never blindly resubmit a rotating request, including after an uncertain
    // commit or when a freshly issued but very short-lived grant is already due.
    var stale = false, settled = false;
    while (true) {
      _check(lifecycle);
      final observation = await _store.observe();
      SiwcLease? lease;
      try {
        _check(lifecycle);
        final state = _ready(observation);
        final current = state.session;
        if (current == null) {
          throw state.status == SiwcStatus.invalidClient
              ? SiwcFailure.invalidClient
              : SiwcFailure.authenticationRequired;
        }
        if (_snapshot?.sameCredentials(current) != true) {
          _remember(state);
          _revision++;
        }
        if (!current.planAuthorized) throw SiwcFailure.permission;
        final now = _now();
        final due = _renewalAt(current);
        if (_cooldown case final reason? when _retryAt!.isAfter(now)) {
          if (reason != SiwcFailure.refreshTooEarly ||
              !current.expiresAt!.isAfter(now)) {
            throw reason;
          }
        } else if (!settled && due != null && !now.isBefore(due)) {
          try {
            _renewing = true;
            lease = await observation.reserve();
          } on SiwcFailure catch (failure) {
            if (failure != SiwcFailure.staleObservation || stale) rethrow;
            stale = true;
            continue;
          }
        }
        if (lease == null) return _snapshot!;
      } finally {
        await _release(observation, lease);
      }
      await _operate(lease, (op) async {
        try {
          _check(lifecycle, admitted: true);
        } on SiwcFailure {
          // Local sign-out or reauthorization won admission before the POST.
          await op.noEffect();
          rethrow;
        }
        await _rotate(op);
      });
      settled = true;
    }
  }

  // Release evidence before waiting on remote work. A failed release after a
  // successful admission must not strand that reservation.
  Future<void> _release(SiwcObservation observation, SiwcLease? lease) async {
    try {
      await observation.release();
    } catch (_) {
      if (lease != null) await _Operation(this, lease).abandon();
      rethrow;
    }
  }

  Future<T> _operate<T>(
    SiwcLease lease,
    Future<T> Function(_Operation) body,
  ) async {
    final op = _Operation(this, lease);
    try {
      _live();
      return await body(op);
    } finally {
      if (!op.finished && !_retired) await op.abandon();
    }
  }

  Future<void> _rotate(_Operation op) async {
    final before = op.lease.state;
    final previous = before.session!;
    final started = _now();
    var exchanged = false;
    final SiwcSession verified;
    try {
      final response = await _http.refresh(
        previous.refreshToken!,
        previous.registration.clientId,
      );
      _live();
      exchanged = true;
      verified = await verifySiwcRefresh(
        http: _http,
        previous: previous,
        response: response,
        acquiredAt: started,
        now: _now,
      );
    } catch (error) {
      _live();
      final reason = error is SiwcFailure
          ? error
          : SiwcFailure.rotationUncertain;
      switch (exchanged ? _Outcome.unknown : _outcome(reason)) {
        case _Outcome.temporary:
          await op.noEffect();
          _cooldown = reason;
          final now = _now();
          if (reason == SiwcFailure.refreshTooEarly &&
              previous.expiresAt!.isAfter(now)) {
            _retryAt = previous.expiresAt;
            return;
          }
          _retryAt = now.add(const Duration(seconds: 30));
        case _Outcome.unusable || _Outcome.invalidClient:
          await op.disable(reason);
        case _Outcome.unknown:
          _selectedState = null;
          if (exchanged && _outcome(reason) != _Outcome.unknown) {
            throw SiwcFailure.rotationUncertain;
          }
      }
      throw reason;
    }
    await op.commit(
      _active(
        verified,
        before.lifecycle!,
        prior: {...before.priorRenewables}..remove(verified.refreshToken),
        unknown: before.unknownRemote,
      ),
    );
  }

  /// Real browser authorization, admitted *before* starting any browser work.
  Future<SiwcSession> authorize({
    required OpenAiBrowserLauncher browser,
    bool recovery = false,
    bool requestPlanConsent = false,
    SiwcHttp Function()? createHttp,
    SiwcAuthorizationCancellation? cancellation,
  }) {
    if (cancellation != null) {
      if (cancellation._claimed) {
        return Future.error(SiwcFailure.staleObservation);
      }
      cancellation._claimed = true;
    }
    SiwcAttempt? attempt;
    return _authorize(
      (r, session) {
        attempt = _attempt = startSiwcAuthorization(
          browser: browser,
          hostId: _store.hostId,
          returningRegistration: r,
          returning: session,
          requestPlanConsent: requestPlanConsent,
          createHttp: createHttp,
          now: _now,
        );
        if (cancellation != null) {
          cancellation._attempt = attempt;
          if (cancellation.isCancelled) attempt!.cancel();
        }
        return attempt!.result;
      },
      recovery: recovery,
      harmless: () => attempt?.mayHaveRemoteEffect == false,
      cancellation: cancellation,
    ).whenComplete(() => cancellation?._attempt = null);
  }

  /// Returning authorization with a trusted verifier (also used by the local
  /// live proof). An opaque callback cannot attest to absence of remote effect.
  Future<SiwcSession> reauthorize(
    Future<SiwcSession> Function(SiwcRegistration, SiwcSession?) authorize, {
    bool recovery = false,
  }) => _authorize(
    (r, session) {
      if (r == null) throw SiwcFailure.authenticationRequired;
      return authorize(r, session);
    },
    recovery: recovery,
    harmless: () => false,
  );

  Future<SiwcSession> _authorize(
    Future<SiwcSession> Function(SiwcRegistration?, SiwcSession?) run, {
    required bool recovery,
    required bool Function() harmless,
    SiwcAuthorizationCancellation? cancellation,
  }) {
    if (_retired) return Future.error(SiwcFailure.sessionChanged);
    if (_logoutFence || _reauthorizing != null) {
      return Future.error(SiwcFailure.busy);
    }
    final acquiring = _acquiring;
    return _reauthorizing =
        Future.microtask(() async {
          await _settled(acquiring);
          _live();
          if (_logoutFence) throw SiwcFailure.sessionChanged;
          final lease = await _controlLease(
            recovery,
            forAuthorization: true,
            cancellation: cancellation,
          );
          return _operate(lease, (op) async {
            final before = lease.state;
            if (_logoutFence || cancellation?.isCancelled == true) {
              if (!recovery) await op.noEffect();
              cancellation?._check();
              throw SiwcFailure.sessionChanged;
            }
            final SiwcSession verified;
            try {
              verified = await run(
                before.registration,
                recovery ? null : before.session,
              );
            } catch (e) {
              _live();
              if (!recovery && harmless()) {
                if (e == SiwcFailure.invalidClient &&
                    before.registration != null) {
                  await op.disable(SiwcFailure.invalidClient);
                } else {
                  await op.noEffect();
                }
              }
              throw e is SiwcFailure ? e : SiwcFailure.providerFailure;
            }
            // A cancellation after verification but before invoking the commit
            // cannot attest that issuance was harmless. Once commit is invoked
            // it must drain normally, even if the original listener leaves.
            cancellation?._check();
            if (verified.registration.hostId != before.hostId ||
                before.registration?.sameAccount(verified.registration) ==
                    false) {
              throw SiwcFailure.invalidIdentity;
            }
            final prior = {
              ...before.priorRenewables,
              ?before.session?.refreshToken,
            }..remove(verified.refreshToken);
            final candidate = _active(
              verified,
              newSiwcLifecycle(),
              prior: prior,
              unknown: before.unknownRemote || recovery,
            );
            await op.commit(candidate);
            _live();
            if (_logoutFence) throw SiwcFailure.sessionChanged;
            // The caller can only bind to the committed lifecycle, and the binding
            // must observe again to acquire an eligible grant (including scope).
            return verified;
          });
        }).whenComplete(() {
          _attempt = null;
          _reauthorizing = null;
        });
  }

  Future<SiwcLease> _controlLease(
    bool recovery, {
    bool forAuthorization = false,
    SiwcAuthorizationCancellation? cancellation,
  }) async {
    final selected = _selection;
    _selection = null;
    if (selected == null && (_exactControl || (_status == null && recovery))) {
      // An interrupted open has no registration to match on a later read.
      // Only its original evidence can select this recovery reservation.
      throw SiwcFailure.staleObservation;
    }
    final obs = selected ?? await _store.observe();
    SiwcLease? lease;
    void select(SiwcProtectedState state) {
      // Opening an interrupted store intentionally reveals no registration.
      if (_status != null || !recovery) _selected(state);
      if (forAuthorization) {
        if (state.status == SiwcStatus.invalidClient) {
          throw SiwcFailure.invalidClient;
        }
        if (state.priorRenewables.length >= 8) {
          throw SiwcFailure.signOutRequired;
        }
      }
    }

    try {
      _live();
      cancellation?._check();
      if (obs.interrupted != recovery) {
        throw obs.interrupted
            ? SiwcFailure.recoveryRequired
            : SiwcFailure.staleObservation;
      }
      if (!recovery) select(obs.state!);
      lease = recovery ? await obs.recover() : await obs.reserve();
      if (recovery) {
        try {
          select(lease.state);
        } catch (_) {
          await lease.abandon();
          lease = null;
          rethrow;
        }
      }
      return lease;
    } finally {
      await _release(obs, lease);
    }
  }

  Future<SiwcRevocation> signOut({bool recovery = false}) {
    if (_signingOut case final pending?) return pending;
    if (_retired) return Future.error(SiwcFailure.sessionChanged);
    _logoutFence = true;
    final acquisition = _acquiring, browser = _reauthorizing;
    return _signingOut = Future.microtask(() async {
      await _settled(acquisition);
      await _settled(browser);
      _live();
      final lease = await _controlLease(recovery);
      return _operate(lease, (op) async {
        final state = lease.state;
        final tokens = {?state.session?.refreshToken, ...state.priorRenewables};
        var unknown = state.unknownRemote || lease.recovery;
        for (final token in tokens) {
          _live();
          if (!await _revoke(token, state.registration!.clientId)) {
            unknown = true;
          }
        }
        await op.commit(
          state.registration == null
              ? SiwcProtectedState.unregistered(
                  state.hostId,
                  unknownRemote: unknown,
                )
              : SiwcProtectedState(
                  hostId: state.hostId,
                  registration: state.registration,
                  status: state.status == SiwcStatus.invalidClient
                      ? SiwcStatus.invalidClient
                      : SiwcStatus.signedOut,
                  unknownRemote: unknown,
                ),
        );
        _live();
        _logoutFence = false;
        return unknown
            ? SiwcRevocation.unconfirmed
            : tokens.isEmpty
            ? SiwcRevocation.noRefreshToken
            : SiwcRevocation.confirmed;
      });
    }).whenComplete(() => _signingOut = null);
  }

  Future<bool> _revoke(String token, String clientId) async {
    for (var i = 0; i < 2; i++) {
      _live();
      try {
        await _http.revoke(token, clientId);
        return true;
      } catch (e) {
        if (i != 0 ||
            (e != SiwcFailure.temporary &&
                e != SiwcFailure.network &&
                e != SiwcFailure.deadline)) {
          break;
        }
        await Future<void>.delayed(revocationBackoff);
      }
    }
    return false;
  }

  /// Normal generation shutdown. Capture release fences late remote completion
  /// without presuming cancellation, rollback, or successful remote cleanup.
  Future<void> retire() {
    _retired = true;
    _attempt?.cancel();
    _http.close();
    _remember(null);
    _selection = null; // Closing the store releases all its host evidence.
    return _closing ??= _store.close();
  }
}

final class _Operation {
  _Operation(this.owner, this.lease);
  final SiwcAuth owner;
  final SiwcLease lease;
  bool finished = false;

  Future<void> _settle(Future<void> Function() settle) async {
    finished = true;
    try {
      owner._live();
      await settle();
    } catch (_) {
      owner._selectedState = null;
      owner._settlementLost = true;
      // Even a locally refused/oversize commit can leave a live reservation.
      // Release the exact capture; don't guess whether a host write happened.
      try {
        await owner._store.close();
      } catch (_) {}
      throw SiwcFailure.settlementUnconfirmed;
    }
    owner._live();
  }

  Future<void> abandon() async {
    owner._selectedState = null;
    await _settle(lease.abandon);
  }

  Future<void> noEffect() => _settle(lease.confirmNoEffect);
  Future<void> disable(SiwcFailure reason) {
    final before = lease.state;
    final invalid = reason == SiwcFailure.invalidClient;
    return commit(
      SiwcProtectedState(
        hostId: before.hostId,
        registration: before.registration,
        status: invalid
            ? SiwcStatus.invalidClient
            : SiwcStatus.reauthorizationRequired,
        priorRenewables: {
          ...before.priorRenewables,
          if (invalid) ?before.session?.refreshToken,
        },
        unknownRemote: before.unknownRemote,
      ),
    );
  }

  Future<void> commit(SiwcProtectedState replacement) async {
    await _settle(() => lease.commit(replacement));
    owner._live();
    owner._remember(replacement);
    owner._revision++;
  }
}

enum _Outcome { unusable, invalidClient, temporary, unknown }

_Outcome _outcome(SiwcFailure reason) => switch (reason) {
  SiwcFailure.invalidGrant ||
  SiwcFailure.invalidRefreshToken ||
  SiwcFailure.tokenExpired ||
  SiwcFailure.refreshTokenExpired ||
  SiwcFailure.refreshTokenInvalidated ||
  SiwcFailure.refreshTokenReused => _Outcome.unusable,
  SiwcFailure.invalidClient => _Outcome.invalidClient,
  SiwcFailure.refreshTooEarly ||
  SiwcFailure.rateLimited ||
  SiwcFailure.temporary => _Outcome.temporary,
  _ => _Outcome.unknown,
};

Future<void> _settled(Future<void>? operation) async {
  try {
    await operation;
  } catch (_) {
    // Explicit controls need settlement, not success, before observing again.
  }
}
