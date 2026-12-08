import 'dart:async';

import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

const _access = 'fixture-replacement-access';
const _renewable = 'fixture-replacement-renewable';

void main() {
  final issued = DateTime.utc(2030);
  final tokens = SiwcTestTokens();
  late SiwcSession initial;
  late DateTime now;
  late SiwcMemoryStore host;
  late Map<String, dynamic> reply;
  late List<String> events;

  setUpAll(() async {
    initial = await tokens.session(now: issued);
    reply = tokens.response(
      clientId: initial.registration.clientId,
      nonce: 'nonce-example',
      now: issued.add(const Duration(minutes: 55)),
      accessToken: _access,
      refreshToken: _renewable,
    );
  });
  setUp(() {
    now = issued;
    events = [];
    host = SiwcMemoryStore(
      SiwcProtectedState(
        hostId: initial.registration.hostId,
        status: SiwcStatus.active,
        registration: initial.registration,
        session: initial,
        lifecycle: 'fedcba9876543210fedcba9876543210',
      ),
    );
    addTearDown(host.close);
  });

  Future<(SiwcAuth, _Capture)> open(
    String name, {
    bool reconcile = false,
  }) async {
    final capture = _Capture(host, (event) => events.add('$name.$event'));
    final owner = await SiwcAuth.open(
      capture,
      http: _OAuth(capture, initial, reply, SiwcTestJwksHttp(tokens.jwks)),
      now: () => now,
      reconcile: reconcile,
    );
    addTearDown(owner.retire);
    return (owner, capture);
  }

  Future<void> interrupt() async {
    final evidence = await host.observe();
    await (await evidence.reserve()).abandon();
    await evidence.release();
  }

  for (final recovery in [false, true]) {
    for (final signOut in [false, true]) {
      test('exact ${recovery ? 'interrupted' : 'ready'} observation cannot '
          '${signOut ? 'sign out' : 'authorize'} after ABA', () async {
        if (recovery) await interrupt();
        final capture = _Capture(host, events.add);
        final selected = SiwcAuth.fromObservation(
          await capture.observe(),
          http: _OAuth(capture, initial, reply, SiwcTestJwksHttp(tokens.jwks)),
        );
        addTearDown(selected.retire);
        final peer = await host.observe();
        final lease = recovery ? await peer.recover() : await peer.reserve();
        await peer.release();
        await lease.commit(lease.state); // Same contents, different authority.
        if (recovery) await interrupt();
        events.clear();
        for (var i = 0; i < 2; i++) {
          await expectLater(
            signOut
                ? selected.signOut(recovery: recovery)
                : selected.authorize(
                    browser: _NeverBrowser(),
                    recovery: recovery,
                  ),
            throwsA(SiwcFailure.staleObservation),
          );
        }
        expect(events, [recovery ? 'recover' : 'reserve', 'release']);
      });
    }

    test('cancellation after ${recovery ? 'recovery' : 'normal'} admission, '
        'before handoff', () async {
      if (recovery) await interrupt();
      final capture = _Capture(host, events.add);
      final selected = SiwcAuth.fromObservation(await capture.observe());
      addTearDown(selected.retire);
      final release = capture.releaseGate = _Gate();
      final cancellation = SiwcAuthorizationCancellation();
      final result = expectLater(
        selected.authorize(
          browser: _NeverBrowser(),
          cancellation: cancellation,
          recovery: recovery,
        ),
        throwsA(SiwcFailure.cancelled),
      );
      await release.entered.future;
      cancellation.cancel();
      release.resume.complete();
      await result;
      expect(events, [
        'observe',
        recovery ? 'recover' : 'reserve',
        'release',
        recovery ? 'abandon' : 'confirmNoEffect',
      ]);
      final finalState = await host.observe();
      expect(finalState.interrupted, recovery);
      expect(
        finalState.state?.session?.sameCredentials(initial),
        recovery ? null : true,
      );
      await finalState.release();
    });
  }

  test(
    'cancel before admission releases selected evidence without reserving',
    () async {
      final capture = _Capture(host, events.add);
      final selected = SiwcAuth.fromObservation(await capture.observe());
      addTearDown(selected.retire);
      final cancellation = SiwcAuthorizationCancellation()..cancel();
      await expectLater(
        selected.authorize(
          browser: _NeverBrowser(),
          cancellation: cancellation,
        ),
        throwsA(SiwcFailure.cancelled),
      );
      expect(events, ['observe', 'release']);
    },
  );

  test(
    'data-plane fence drains admitted rotation without admitting its result',
    () async {
      final (owner, store) = await open('a');
      final binding = owner.bind();
      final snapshot = await binding.acquire();
      now = owner.renewalAt!;
      final gate = store.refreshGate = _Gate();
      final late = expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
      await gate.entered.future;
      var drained = false;
      final fence = owner.fenceDataPlane().then((_) => drained = true);
      expect(
        () => binding.accessToken(snapshot),
        throwsA(SiwcFailure.sessionChanged),
      );
      await expectLater(
        binding.validate(snapshot),
        throwsA(SiwcFailure.sessionChanged),
      );
      await expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
      expect(drained, isFalse);
      gate.resume.complete();
      await Future.wait([late, fence]);
      final actual = await host.observe();
      expect(actual.state?.session?.refreshToken == _renewable, isTrue);
      await actual.release();
      expect(events.where((e) => e == 'a.commit.active'), hasLength(1));
      expect(events, isNot(contains('a.abandon')));
      expect(events, isNot(contains('a.close')));
    },
  );

  for (final signOut in [false, true]) {
    for (final fault in [_Fault.noWrite, _Fault.lostAck]) {
      test('${signOut ? 'sign-out' : 'refresh'} succeeds remotely, '
          '${fault.name} fences owner until fresh observation', () async {
        final (owner, store) = await open('a');
        final binding = owner.bind();
        final old = await binding.acquire();
        now = owner.renewalAt!;
        store.fault = fault;
        events.clear();

        await expectLater(
          signOut ? owner.signOut() : binding.acquire(),
          throwsA(SiwcFailure.settlementUnconfirmed),
        );
        // No cached bearer, replay of remote work, second settlement (including
        // confirm-no-effect or abandon), or sign-out confirmation on this owner.
        expect(() {
          binding.accessToken(old);
        }, throwsA(SiwcFailure.settlementUnconfirmed));
        await expectLater(
          binding.acquire(),
          throwsA(SiwcFailure.settlementUnconfirmed),
        );
        await expectLater(
          owner.signOut(),
          throwsA(SiwcFailure.settlementUnconfirmed),
        );
        expect(owner.revision, 0);
        expect(events, [
          'a.observe',
          'a.reserve',
          'a.release',
          signOut ? 'a.revoke' : 'a.refresh',
          signOut ? 'a.commit.signedOut' : 'a.commit.active',
          fault == _Fault.noWrite ? 'a.pending' : 'a.ready',
          'a.close',
        ]);

        events.clear();
        final (next, _) = await open('b', reconcile: true);
        final fresh = next.bind();
        if (fault == _Fault.noWrite) {
          expect(next.registration == null, isTrue);
          await expectLater(
            fresh.acquire(),
            throwsA(SiwcFailure.recoveryRequired),
          );
        } else if (signOut) {
          expect(next.registration?.sameAccount(initial.registration), isTrue);
          await expectLater(
            fresh.acquire(),
            throwsA(SiwcFailure.authenticationRequired),
          );
        } else {
          final adopted = await fresh.acquire();
          expect(
            adopted.refreshToken == _renewable &&
                fresh.accessToken(adopted) == _access,
            isTrue,
          );
        }
        expect(events, ['b.reconcile', 'b.release', 'b.observe', 'b.release']);
      });
    }
  }

  test(
    'busy owner makes no remote call; retries demand only after winner commits',
    () async {
      final (a, aStore) = await open('a');
      final (b, _) = await open('b');
      final binding = b.bind();
      final old = await binding.acquire();
      events.clear();
      now = a.renewalAt!;
      final gate = aStore.refreshGate = _Gate();
      final winner = a.bind().acquire();
      await gate.entered.future;
      await expectLater(binding.acquire(), throwsA(SiwcFailure.busy));
      await expectLater(binding.validate(old), throwsA(SiwcFailure.busy));
      gate.resume.complete();
      final rotated = await winner;
      final adopted = await binding.acquire();
      expect(adopted.sameCredentials(rotated), isTrue);
      expect(binding.accessToken(adopted) == _access, isTrue);
      expect(() {
        binding.accessToken(old);
      }, throwsA(SiwcFailure.sessionChanged));
      expect(events, [
        'a.observe',
        'a.reserve',
        'a.release',
        'a.refresh',
        'b.observe',
        'b.observe',
        'a.commit.active',
        'a.ready',
        'a.observe',
        'a.release',
        'b.observe',
        'b.release',
      ]);
    },
  );

  test(
    'stale reservation re-observes and adopts same-lifecycle winner without rotating',
    () async {
      final (a, aStore) = await open('a');
      final (b, _) = await open('b');
      final binding = a.bind();
      final old = await binding.acquire();
      now = a.renewalAt!;
      events.clear();
      final gate = aStore.reserveGate = _Gate();
      final demand = binding.acquire();
      await gate.entered.future;
      final rotated = await b.bind().acquire();
      gate.resume.complete();
      final adopted = await demand;
      expect(adopted.sameCredentials(rotated), isTrue);
      await binding.validate(adopted);
      expect(binding.accessToken(adopted) == _access, isTrue);
      expect(() {
        binding.accessToken(old);
      }, throwsA(SiwcFailure.sessionChanged));
      expect(events, [
        'a.observe',
        'a.reserve',
        'b.observe',
        'b.reserve',
        'b.release',
        'b.refresh',
        'b.commit.active',
        'b.ready',
        'b.observe',
        'b.release',
        'a.release',
        'a.observe',
        'a.release',
        'a.observe',
        'a.release',
      ]);
    },
  );

  test(
    'interruption before post-commit publication hides even the verified replacement',
    () async {
      final (owner, store) = await open('a');
      final binding = owner.bind();
      now = owner.renewalAt!;
      events.clear();
      final gate = store.ackGate = _Gate();
      final result = expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      await gate.entered.future;
      // Another generation started a mutation and disappeared after the host
      // wrote ready, but before our committed response reached the consumer.
      final evidence = await host.observe();
      final otherLease = await evidence.reserve();
      await evidence.release();
      await otherLease.abandon();
      gate.resume.complete();
      await result;
      await expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      expect(events, [
        'a.observe',
        'a.reserve',
        'a.release',
        'a.refresh',
        'a.commit.active',
        'a.ready',
        'a.observe',
        'a.release',
        'a.observe',
        'a.release',
      ]);
    },
  );

  test(
    'retirement drains invoked commit but does not publish its late acknowledgment',
    () async {
      final (owner, store) = await open('a');
      now = owner.renewalAt!;
      events.clear();
      final gate = store.ackGate = _Gate();
      final result = expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
      await gate.entered.future;
      var drained = false;
      final retiring = owner.retire().then((_) => drained = true);
      final (next, _) = await open('b');
      final fresh = next.bind();
      final restored = await fresh.acquire();
      expect(fresh.accessToken(restored) == _access, isTrue);
      expect(drained, isFalse);
      gate.resume.complete();
      await retiring;
      await result;
      expect(owner.revision, 0);
      expect(events, [
        'a.observe',
        'a.reserve',
        'a.release',
        'a.refresh',
        'a.commit.active',
        'a.ready',
        'a.close',
        'b.observe',
        'b.release',
        'b.observe',
        'b.release',
      ]);
    },
  );

  test(
    'capture retired during publication cannot validate an earlier ready read',
    () async {
      final (owner, store) = await open('a');
      final binding = owner.bind();
      final snapshot = await binding.acquire();
      events.clear();
      final gate = store.releaseGate = _Gate();
      final result = expectLater(
        binding.validate(snapshot),
        throwsA(SiwcFailure.generationRetired),
      );
      await gate.entered.future;
      await store.close(); // Host fences this capture, not the SiwcAuth object.
      gate.resume.complete();
      await result;
      expect(() {
        binding.accessToken(snapshot);
      }, throwsA(SiwcFailure.generationRetired));
      expect(events, ['a.observe', 'a.release', 'a.close']);
    },
  );
}

final class _NeverBrowser implements OpenAiBrowserLauncher {
  @override
  Future<void> open(Uri uri) => throw StateError('Unexpected browser handoff');
}

enum _Fault { noWrite, lostAck }

final class _Gate {
  _Gate() {
    addTearDown(() {
      if (!resume.isCompleted) resume.complete();
    });
  }

  final entered = Completer<void>(), resume = Completer<void>();

  Future<void> wait() {
    entered.complete();
    return resume.future;
  }
}

// Independent capture lifetimes over one association. The real memory store
// owns the revision, pending/ready state, contention, and one-use leases.
final class _Capture implements SiwcStore {
  _Capture(this.host, this.event);
  final SiwcMemoryStore host;
  final void Function(String) event;
  _Fault? fault;
  _Gate? reserveGate, refreshGate, ackGate, releaseGate;
  bool closed = false;

  @override
  String get hostId => host.hostId;

  @override
  void checkLive() {
    if (closed) throw SiwcFailure.generationRetired;
    host.checkLive();
  }

  @override
  Future<SiwcObservation> observe({bool reconcile = false}) async {
    event(reconcile ? 'reconcile' : 'observe');
    checkLive();
    return _Observation(this, await host.observe(reconcile: reconcile));
  }

  @override
  Future<void> close() async {
    if (!closed) event('close');
    closed = true;
    if (ackGate case final gate? when gate.entered.isCompleted) {
      await gate.resume.future;
    }
  }
}

final class _Observation implements SiwcObservation {
  _Observation(this.capture, this.inner);
  final _Capture capture;
  final SiwcObservation inner;
  @override
  SiwcStore get store => capture;
  @override
  SiwcProtectedState? get state => inner.state;
  @override
  bool get interrupted => inner.interrupted;

  @override
  Future<SiwcLease> reserve() async {
    capture.event('reserve');
    final gate = capture.reserveGate;
    capture.reserveGate = null;
    if (gate != null) await gate.wait();
    capture.checkLive();
    return _Lease(capture, await inner.reserve());
  }

  @override
  Future<SiwcLease> recover() async {
    capture.event('recover');
    return _Lease(capture, await inner.recover());
  }

  @override
  Future<void> release() async {
    capture.event('release');
    await inner.release();
    final gate = capture.releaseGate;
    capture.releaseGate = null;
    if (gate != null) await gate.wait();
  }
}

final class _Lease implements SiwcLease {
  _Lease(this.capture, this.inner);
  final _Capture capture;
  final SiwcLease inner;
  @override
  SiwcProtectedState get state => inner.state;
  @override
  bool get recovery => inner.recovery;

  @override
  Future<void> commit(SiwcProtectedState replacement) async {
    capture.event('commit.${replacement.status.name}');
    if (capture.fault == _Fault.noWrite) {
      // Simulate host releasing exclusion without ever making a ready write.
      await inner.abandon();
      capture.event('pending');
      throw SiwcFailure.storageUnavailable;
    }
    await inner.commit(replacement);
    capture.event('ready');
    if (capture.fault == _Fault.lostAck) throw SiwcFailure.storageUnavailable;
    await capture.ackGate?.wait();
  }

  @override
  Future<void> confirmNoEffect() {
    capture.event('confirmNoEffect');
    return inner.confirmNoEffect();
  }

  @override
  Future<void> abandon() {
    capture.event('abandon');
    return inner.abandon();
  }
}

final class _OAuth extends SiwcHttp {
  _OAuth(this.store, this.initial, this.reply, this.jwks);
  final _Capture store;
  final SiwcSession initial;
  final Map<String, dynamic> reply;
  final SiwcTestJwksHttp jwks;

  void _record(String action, String token, String clientId) {
    final correct =
        token == initial.refreshToken &&
        clientId == initial.registration.clientId;
    store.event(correct ? action : 'unexpected credentials');
    if (!correct) throw SiwcFailure.invalidClient;
  }

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) =>
      jwks.getJson(uri, bearer: bearer);

  @override
  Future<Map<String, dynamic>> refresh(
    String refreshToken,
    String clientId,
  ) async {
    _record('refresh', refreshToken, clientId);
    await store.refreshGate?.wait();
    return reply;
  }

  @override
  Future<void> revoke(String refreshToken, String clientId) async {
    _record('revoke', refreshToken, clientId);
  }
}
