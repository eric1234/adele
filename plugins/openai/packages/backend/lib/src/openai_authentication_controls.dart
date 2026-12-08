import 'dart:async';

import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import 'openai_browser_launcher.dart';
import 'openai_configured_refresh.dart';
import 'openai_siwc_configuration.dart';
import 'siwc_auth.dart';
import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_session.dart';
import 'siwc_store.dart';

/// Deliberate operations in one backend generation. No control chooses an
/// endpoint, a slot, a credential reference or a configured executable route.
final class OpenAiAuthenticationControls
    implements ChatGptAuthenticationService {
  OpenAiAuthenticationControls(
    this._providers, {
    this.browser = const DesktopOpenAiBrowserLauncher(),
    this.createHttp,
    this.now = DateTime.now,
  });

  final OpenAiConfiguredProviders Function() _providers;
  final OpenAiBrowserLauncher browser;
  final SiwcHttp Function()? createHttp;
  final DateTime Function() now;
  final _active = <_Control>{};
  bool _closed = false;

  void _admit(_Control control) {
    if (_closed) throw SiwcFailure.generationRetired;
    if (_active.length >= 8) throw SiwcFailure.busy;
    _active.add(control);
  }

  @override
  Future<ChatGptStatus> readStatus(ChatGptRecord record) async {
    final op = _Control(this, record.recordId);
    late ChatGptStatus result;
    try {
      _admit(op);
      if (_providers().siwcBusy(record.recordId)) throw SiwcFailure.busy;
      await op.open();
      result = op.status!;
      _providers().validateSiwcStatus(op.scope!, record.recordId);
      if (_providers().siwcBusy(record.recordId)) throw SiwcFailure.busy;
    } catch (error) {
      result = _failureStatus(error);
    } finally {
      await op.finish();
    }
    return _closed ? _failureStatus(SiwcFailure.generationRetired) : result;
  }

  @override
  Stream<ChatGptResult> authorize(
    ChatGptRecord record,
    ChatGptAuthorizationIntent intent,
  ) {
    final op = _Control(this, record.recordId);
    late final StreamController<ChatGptResult> stream;
    stream = StreamController(
      onListen: () async {
        final result = await _run(op, () => op.authorize(intent));
        if (stream.hasListener) stream.add(result);
        unawaited(stream.close());
      },
      // Acknowledge withdrawal before waiting for a keyring write. Delaying
      // stream cancellation past the transport deadline retires the whole
      // backend; it is not an acknowledgement of durable settlement.
      onCancel: op.cancellation.cancel,
    );
    return stream.stream;
  }

  @override
  Future<ChatGptResult> change(
    ChatGptRecord record,
    ChatGptChangeIntent intent,
  ) {
    final op = _Control(this, record.recordId);
    return _run(op, () => op.change(intent));
  }

  Future<ChatGptResult> _run(_Control op, Future<void> Function() run) async {
    try {
      _admit(op);
      op.claim = _providers().claimSiwc(op.id);
      await op.open();
      op.check();
      await run();
    } catch (error) {
      // A confirmed Forget is independent of its subsequent recapture, just
      // as a committed sign-in is independent of capability publication.
      op.outcome ??= _outcome(error);
      if (op.fenced) await op.afterFailure(error);
    } finally {
      await op.finish();
    }
    return ChatGptResult(
      outcome: op.outcome ?? ChatGptOutcome.unavailable,
      publication: op.publication,
      status: _closed ? null : op.status,
    );
  }

  Future<void> close() async {
    _closed = true;
    final admitted = _active.toList();
    for (final op in admitted) {
      op.cancellation.cancel();
      if (op.owner case final owner?) unawaited(_release(owner.retire));
    }
    await Future.wait([for (final op in admitted) op.done.future]);
  }
}

// Bounded by the control owner's admission limit. Scoped to a single call;
// no operation handles, polling registry, or retained result history.
final class _Control {
  _Control(this.controls, this.id);
  final OpenAiAuthenticationControls controls;
  final String id;
  final cancellation = SiwcAuthorizationCancellation();
  final done = Completer<void>();
  OpenAiSiwcControlClaim? claim;
  OpenAiSiwcCapture? scope;
  SiwcManagedStore? store;
  SiwcAuth? owner;
  ChatGptStatus? status;
  ChatGptOutcome? outcome;
  ChatGptPublication publication = ChatGptPublication.notAttempted;
  bool fenced = false;
  String? hostId;

  void check({bool checkCancellation = true}) {
    if (controls._closed) throw SiwcFailure.generationRetired;
    claim?.checkLive();
    if (checkCancellation && cancellation.isCancelled) {
      throw SiwcFailure.cancelled;
    }
  }

  Future<void> open({bool recapture = false}) async {
    // Release obsolete authority *before* asking for another capture slot.
    if (recapture) await dropTarget();
    check(checkCancellation: !recapture);
    final manager = controls._providers();
    final client = manager.credentials, localState = manager.localState;
    if (client == null || localState == null) throw SiwcFailure.notAuthorized;
    final raw = await client.captureCurrentConfiguration();
    final capture = scope = OpenAiSiwcCapture(raw);
    check(checkCancellation: !recapture);
    final target = raw.records.where(
      (r) =>
          r['collection'] == OpenAiSiwcConfiguration.collection &&
          r['id'] == id,
    );
    if (target.isEmpty && !raw.isComplete) throw SiwcFailure.staleConfiguration;
    if (target.isEmpty ||
        target.single['type'] != OpenAiSiwcConfiguration.recordType) {
      throw ChatGptOutcome.recordUnavailable;
    }
    final config =
        claim?.select(capture, afterAssociationChange: recapture) ??
        manager.validateSiwcStatus(capture, id);
    final selected = capture.retain(config);
    try {
      if (claim == null) {
        final host = await readSiwcHostId(localState, checkLive: check);
        status = _project(await selected.observeLocal(host), controls.now());
      } else {
        final host = hostId ??= await resolveSiwcHostId(
          localState,
          checkLive: check,
        );
        check(checkCancellation: !recapture);
        store = selected.openStore(hostId: host);
      }
    } finally {
      await selected.release();
    }
  }

  Future<ChatGptStatus> observeStatus() async {
    final obs = await store!.observe();
    try {
      return _project(obs.state, controls.now());
    } finally {
      await obs.release();
    }
  }

  Future<void> fence() async {
    check();
    if (!fenced) {
      await claim!.fence();
      fenced = true;
    }
    check();
  }

  SiwcAuth selectOwner(SiwcObservation observed) =>
      owner = SiwcAuth.fromObservation(
        observed,
        http: controls.createHttp?.call(),
        now: controls.now,
      );

  Future<void> authorize(ChatGptAuthorizationIntent intent) async {
    SiwcObservation observed;
    try {
      observed = await store!.observe();
    } on SiwcFailure catch (failure) {
      if (intent != ChatGptAuthorizationIntent.initial ||
          (failure != SiwcFailure.notConfigured &&
              failure != SiwcFailure.missingLocally)) {
        rethrow;
      }
      await fence();
      final attach = failure == SiwcFailure.notConfigured;
      final established = attach
          ? await store!.attach(checkLive: check)
          : await store!.establish(checkLive: check);
      status = _status(
        ChatGptAuthState.unregistered,
        remote: ChatGptRemoteCleanup.noneKnown,
      );
      if (attach) await open(recapture: true);
      observed = await store!.observe();
      // Recapture after attachment is not permission to follow a concurrent
      // replacement, even another unregistered association for this record.
      if (observed.state?.status != SiwcStatus.unregistered ||
          observed.state?.lifecycle != established) {
        await observed.release();
        throw SiwcFailure.staleObservation;
      }
    }

    final before = observed.state;
    final auth = selectOwner(observed);
    status = _project(before, controls.now());
    final recovery = intent == ChatGptAuthorizationIntent.recover;
    if (recovery != observed.interrupted) {
      throw observed.interrupted
          ? SiwcFailure.recoveryRequired
          : ChatGptOutcome.wrongState;
    }
    if (before?.status == SiwcStatus.invalidClient) {
      throw SiwcFailure.invalidClient;
    }
    if (!recovery &&
        (intent == ChatGptAuthorizationIntent.initial) !=
            (before?.registration == null)) {
      throw ChatGptOutcome.wrongState;
    }
    await fence();
    final session = await auth.authorize(
      browser: controls.browser,
      recovery: recovery,
      requestPlanConsent: intent == ChatGptAuthorizationIntent.enablePlan,
      createHttp: controls.createHttp,
      cancellation: cancellation,
    );
    outcome = session.planAuthorized
        ? ChatGptOutcome.planAuthorized
        : ChatGptOutcome.identityOnly;
    status = _project(auth.selectedState, controls.now());
    await publish();
  }

  Future<void> change(ChatGptChangeIntent intent) async {
    switch (intent) {
      case ChatGptChangeIntent.reconcile:
        // Reconciliation can make an uncertain local write available. Fence
        // before invoking it, not after reading the verified replacement.
        try {
          status = await observeStatus();
          throw ChatGptOutcome.wrongState;
        } on SiwcFailure catch (failure) {
          if (failure != SiwcFailure.reconciliationRequired) rethrow;
        }
        await fence();
        check();
        try {
          final obs = await store!.observe(reconcile: true);
          selectOwner(obs);
          status = _project(obs.state, controls.now());
          outcome = ChatGptOutcome.reconciled;
          await publish(
            failure: obs.interrupted ? SiwcFailure.recoveryRequired : null,
          );
        } on SiwcFailure catch (failure) {
          if (failure != SiwcFailure.notConfigured &&
              failure != SiwcFailure.missingLocally) {
            rethrow;
          }
          status = _failureStatus(failure);
          outcome = ChatGptOutcome.reconciled;
          await publish(failure: failure);
        }
      case ChatGptChangeIntent.signOut || ChatGptChangeIntent.recoverSignOut:
        final obs = await store!.observe();
        final auth = selectOwner(obs);
        status = _project(obs.state, controls.now());
        final recovery = intent == ChatGptChangeIntent.recoverSignOut;
        if (recovery != obs.interrupted) {
          throw obs.interrupted
              ? SiwcFailure.recoveryRequired
              : ChatGptOutcome.wrongState;
        }
        await fence();
        outcome = switch (await auth.signOut(recovery: recovery)) {
          SiwcRevocation.confirmed => ChatGptOutcome.signedOutRevoked,
          SiwcRevocation.noRefreshToken =>
            ChatGptOutcome.signedOutNoRefreshToken,
          SiwcRevocation.unconfirmed => ChatGptOutcome.signedOutUnconfirmed,
        };
        status = _project(auth.selectedState, controls.now());
        await publish();
      case ChatGptChangeIntent.forget || ChatGptChangeIntent.forgetLocal:
        final localOnly = intent == ChatGptChangeIntent.forgetLocal;
        final evidence = await store!.observeForForget(localOnly: localOnly);
        try {
          await fence();
          check();
          await evidence.forget();
          outcome = localOnly
              ? ChatGptOutcome.forgottenLocally
              : ChatGptOutcome.forgotten;
          status = _failureStatus(SiwcFailure.notConfigured);
        } finally {
          await evidence.release();
        }
        await open(recapture: true);
        try {
          final obs = await store!.observe();
          await obs.release();
          throw SiwcFailure.staleObservation;
        } on SiwcFailure catch (failure) {
          if (failure != SiwcFailure.notConfigured) rethrow;
        }
        await publish(failure: SiwcFailure.notConfigured);
    }
  }

  Future<void> afterFailure(Object error) async {
    // Never reuse uncertain or stale authority for another mutation, or adopt
    // a peer's replacement to make publication appear successful.
    publication = ChatGptPublication.unavailable;
    if (error is AdeleCredentialFailure &&
        error.kind == AdeleCredentialFailureKind.captureCapacity) {
      publication = ChatGptPublication.capacity;
      return;
    }
    if (controls._closed ||
        store == null ||
        error == SiwcFailure.settlementUnconfirmed ||
        error == SiwcFailure.staleConfiguration ||
        error == SiwcFailure.staleObservation ||
        error == SiwcFailure.sessionChanged ||
        error == SiwcFailure.generationRetired) {
      status = null;
      return;
    }
    try {
      status = await observeStatus();
      if (status!.state == ChatGptAuthState.interrupted) {
        await publish(failure: SiwcFailure.recoveryRequired);
      } else if (owner != null) {
        await publish(); // still pinned to the originally admitted lifecycle
      }
    } catch (e) {
      status = _failureStatus(e);
    }
  }

  Future<void> publish({SiwcFailure? failure}) async {
    publication = ChatGptPublication.unavailable;
    if (controls._closed) return;
    try {
      late final Map<String, Object?> result;
      if (failure != null) {
        result = await claim!.publishFailure(failure);
      } else {
        final transferring = owner!;
        owner = null;
        store = null; // now owned exclusively by the published candidate
        result = await claim!.publish(transferring);
      }
      publication = switch (result['code']) {
        'added' || 'replaced' => ChatGptPublication.applied,
        'publication_capacity_exceeded' ||
        'refresh_capacity' => ChatGptPublication.capacity,
        'publication_outcome_unknown' => ChatGptPublication.unconfirmed,
        _ => ChatGptPublication.unavailable,
      };
    } catch (_) {
      // Publication and credential settlement are not one transaction.
    }
  }

  Future<void> dropTarget() async {
    try {
      if (owner case final auth?) {
        await auth.retire();
      } else {
        await store?.close();
      }
    } finally {
      owner = null;
      store = null;
      final capture = scope;
      scope = null;
      await capture?.release();
    }
  }

  Future<void> finish() async {
    try {
      await _release(dropTarget);
    } finally {
      claim?.release();
      controls._active.remove(this);
      done.complete();
    }
  }
}

Future<void> _release(Future<void> Function() release) async {
  try {
    await release();
  } catch (_) {
    // Generation retirement may have already released host authority. Cleanup
    // failure never rolls back a confirmed durable or publication outcome.
  }
}

ChatGptStatus _status(
  ChatGptAuthState state, {
  ChatGptRemoteCleanup remote = ChatGptRemoteCleanup.notObserved,
  ChatGptPlanAccess access = ChatGptPlanAccess.notApplicable,
  String? accountHint,
}) => ChatGptStatus(
  state: state,
  remoteCleanup: remote,
  planAccess: access,
  accountHint: accountHint,
);

ChatGptStatus _project(SiwcProtectedState? state, DateTime now) {
  if (state == null) return _status(ChatGptAuthState.interrupted);
  final remote = state.unknownRemote
      ? ChatGptRemoteCleanup.unconfirmed
      : state.priorRenewables.isNotEmpty
      ? ChatGptRemoteCleanup.pending
      : ChatGptRemoteCleanup.noneKnown;
  final s = state.session;
  if (s != null && s.planAuthorized) {
    final access = switch ((
      s.accessToken != null && s.expiresAt?.isAfter(now) == true,
      s.refreshToken != null,
    )) {
      (true, true) => ChatGptPlanAccess.eligibleRenewable,
      (true, false) => ChatGptPlanAccess.eligible,
      (false, true) => ChatGptPlanAccess.expiredRenewable,
      (false, false) => ChatGptPlanAccess.expired,
    };
    return _status(
      ChatGptAuthState.planAuthorized,
      remote: remote,
      access: access,
      accountHint: s.registration.email,
    );
  }
  return _status(
    switch (state.status) {
      SiwcStatus.active => ChatGptAuthState.identityOnly,
      SiwcStatus.unregistered => ChatGptAuthState.unregistered,
      SiwcStatus.signedOut => ChatGptAuthState.signedOut,
      SiwcStatus.reauthorizationRequired =>
        ChatGptAuthState.reauthorizationRequired,
      SiwcStatus.invalidClient => ChatGptAuthState.invalidClient,
    },
    remote: remote,
    accountHint: s?.registration.email,
  );
}

ChatGptOutcome _outcome(Object error) => switch (error) {
  final ChatGptOutcome result => result,
  AdeleCredentialFailure(kind: AdeleCredentialFailureKind.captureCapacity) =>
    ChatGptOutcome.captureCapacity,
  AdeleCredentialFailure(
    kind: AdeleCredentialFailureKind.staleConfiguration ||
        AdeleCredentialFailureKind.generationUnavailable,
  ) =>
    ChatGptOutcome.staleConfiguration,
  SiwcFailure.busy => ChatGptOutcome.busy,
  SiwcFailure.cancelled => ChatGptOutcome.cancelled,
  SiwcFailure.denied => ChatGptOutcome.denied,
  SiwcFailure.deadline => ChatGptOutcome.timedOut,
  SiwcFailure.browser ||
  SiwcFailure.listener => ChatGptOutcome.browserUnavailable,
  SiwcFailure.invalidClient => ChatGptOutcome.invalidClient,
  SiwcFailure.invalidStoredState => ChatGptOutcome.invalidStoredState,
  SiwcFailure.signOutRequired => ChatGptOutcome.signOutRequired,
  SiwcFailure.localOnlyRequired => ChatGptOutcome.localOnlyRequired,
  SiwcFailure.recoveryRequired => ChatGptOutcome.recoveryRequired,
  SiwcFailure.reconciliationRequired => ChatGptOutcome.reconciliationRequired,
  SiwcFailure.settlementUnconfirmed => ChatGptOutcome.settlementUnconfirmed,
  SiwcFailure.staleConfiguration ||
  SiwcFailure.staleObservation ||
  SiwcFailure.sessionChanged ||
  SiwcFailure.generationRetired => ChatGptOutcome.staleConfiguration,
  SiwcFailure.notConfigured => ChatGptOutcome.notConfigured,
  SiwcFailure.missingLocally => ChatGptOutcome.missingLocally,
  SiwcFailure.hostIdentity ||
  SiwcFailure.storageUnavailable ||
  SiwcFailure.notAuthorized => ChatGptOutcome.unavailable,
  SiwcFailure() => ChatGptOutcome.authorizationFailed,
  _ => ChatGptOutcome.unavailable,
};

ChatGptStatus _failureStatus(Object e) {
  // Storage access failed. This is not evidence of a lock or missing account.
  if (e == SiwcFailure.storageUnavailable ||
      e is AdeleCredentialFailure &&
          e.kind == AdeleCredentialFailureKind.storageUnavailable) {
    return _status(ChatGptAuthState.storageUnavailable);
  }
  return _status(switch (_outcome(e)) {
    ChatGptOutcome.captureCapacity => ChatGptAuthState.captureCapacity,
    ChatGptOutcome.recordUnavailable => ChatGptAuthState.recordUnavailable,
    ChatGptOutcome.busy => ChatGptAuthState.busy,
    ChatGptOutcome.invalidStoredState => ChatGptAuthState.invalidStoredState,
    ChatGptOutcome.recoveryRequired => ChatGptAuthState.interrupted,
    ChatGptOutcome.reconciliationRequired =>
      ChatGptAuthState.reconciliationRequired,
    ChatGptOutcome.staleConfiguration => ChatGptAuthState.staleConfiguration,
    ChatGptOutcome.notConfigured => ChatGptAuthState.notConfigured,
    ChatGptOutcome.missingLocally => ChatGptAuthState.missingLocally,
    _ => ChatGptAuthState.unavailable,
  });
}
