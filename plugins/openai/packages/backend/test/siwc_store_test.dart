import 'dart:async';

import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_store_peer.dart';

const _host = storeTestHost;
const _otherHost = 'urn:uuid:11234567-89ab-4def-8123-456789abcdef';
const _record = storeTestRecord;
final _initial = storeTestInitial;
const _marker = 'sensitive-private-marker';

void main() {
  late SiwcStorePeer peer;
  setUp(() => peer = SiwcStorePeer());
  tearDown(() => peer.mux.close());

  test(
    'exact selected record in a complete current capture, no startup or fallback',
    () async {
      for (final changed in [
        {'type': 'dev.adele.openai.api-key'},
        {'collection': 'other'},
        {'id': 'other'},
      ]) {
        peer.records = [
          {..._record, ...changed},
        ];
        await expectLater(peer.open(), throwsA(SiwcFailure.notConfigured));
      }
      peer.records = [];
      peer.complete = false;
      await expectLater(peer.open(), throwsA(SiwcFailure.staleConfiguration));
      expect(peer.methods, [
        for (var i = 0; i < 4; i++) ...[
          'captureCurrentConfiguration',
          'releaseCapture',
        ],
      ]);
      peer.complete = true;
      peer.records = [_record];
      final store = await peer.open();
      final observation = await store.observe();
      final request = peer.calls.last;
      expect(request['hostContextKind'], 'infrastructure');
      expect(request['serviceId'], 'adele.credentials');
      expect(request['payload'], {
        'capture': isA<String>(),
        'collection': 'providers',
        'recordType': 'dev.adele.openai.siwc',
        'recordId': 'work',
        'slot': 'session',
      });
      expect(observation.state!.hostId, _host);
      await observation.release();
      await store.close();
    },
  );

  test(
    'attach and forget fence configuration; establish requires confirmed missing',
    () async {
      final first = await peer.open();
      peer.state = 'notConfigured';
      await expectLater(first.establish(), throwsA(SiwcFailure.notConfigured));
      await expectLater(first.observe(), throwsA(SiwcFailure.notConfigured));
      final attachedId = await first.attach();
      final attached = peer.calls.singleWhere(
        (m) => m['method'] == 'managedAttach',
      );
      final fields = attached['payload']! as Map<String, Object?>;
      expect(
        fields['payload'] ==
            SiwcProtectedState(
              hostId: _host,
              status: SiwcStatus.unregistered,
              lifecycle: attachedId,
            ).encode(),
        isTrue,
      );
      await expectLater(
        first.observe(),
        throwsA(SiwcFailure.staleConfiguration),
      );
      await first.close();

      final second = await peer.open();
      peer.state = 'missingLocally';
      await expectLater(second.attach(), throwsA(SiwcFailure.missingLocally));
      await expectLater(
        second.observe(reconcile: true),
        throwsA(SiwcFailure.missingLocally),
      );
      expect(await second.establish() != attachedId, isTrue);
      peer.state = 'ready';
      await expectLater(
        second.establish(),
        throwsA(SiwcFailure.staleObservation),
      );
      final selected = await second.observeForForget();
      await selected.forget();
      await selected.release();
      await expectLater(
        second.observe(),
        throwsA(SiwcFailure.staleConfiguration),
      );
      await second.close();
      expect(
        peer.methods.where((m) => m == 'captureCurrentConfiguration'),
        hasLength(2),
      );
      expect(peer.methods.where((m) => m == 'managedRead'), hasLength(7));
      expect(peer.methods.where((m) => m == 'managedReconcile'), hasLength(1));
      expect(
        peer.methods.where((m) => m == 'managedReleaseObservation'),
        hasLength(8),
      );
    },
  );

  test(
    'reconciliation is explicit; interrupted cannot expose retained state until recovery',
    () async {
      final store = await peer.open();
      peer.overrides['managedRead'] = () => {
        'failure': 'reconciliationRequired',
      };
      await expectLater(
        store.observe(),
        throwsA(SiwcFailure.reconciliationRequired),
      );
      expect(peer.methods, isNot(contains('managedReconcile')));
      peer.state = 'interrupted';
      final evidence = await store.observe(reconcile: true);
      expect(evidence.interrupted, isTrue);
      expect(evidence.state, isNull);
      await expectLater(
        evidence.reserve(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      final lease = await evidence.recover();
      expect(lease.recovery, isTrue);
      expect(lease.state.status, SiwcStatus.unregistered);
      await evidence.release();
      await expectLater(
        lease.confirmNoEffect(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      await lease.abandon();
      await expectLater(
        lease.commit(_initial),
        throwsA(SiwcFailure.staleObservation),
      );
      expect(peer.methods, isNot(contains('managedConfirmNoEffect')));
      expect(peer.methods, isNot(contains('managedCommit')));
      await store.close();
    },
  );

  for (final attach in [true, false]) {
    test(
      'cancel during ${attach ? 'attach' : 'establish'} read cannot write',
      () async {
        final store = await peer.open();
        addTearDown(store.close);
        final read = Completer<Object?>();
        peer.overrides['managedRead'] = () => read.future;
        var live = true;
        void check() {
          if (!live) throw SiwcFailure.cancelled;
        }

        final result = expectLater(
          attach
              ? store.attach(checkLive: check)
              : store.establish(checkLive: check),
          throwsA(SiwcFailure.cancelled),
        );
        expect(peer.methods.last, 'managedRead');
        live = false;
        read.complete({
          'state': attach ? 'notConfigured' : 'missingLocally',
          'observation': 'c' * 32,
        });
        await result;
        expect(peer.methods, [
          'captureCurrentConfiguration',
          'managedRead',
          'managedReleaseObservation',
        ]);
      },
    );
  }

  test(
    'exceptional Forget is one-use, conditional, and never bypasses host validation',
    () async {
      final store = await peer.open();
      addTearDown(store.close);
      peer.payload = _marker;
      await expectLater(
        store.observeForForget(),
        throwsA(SiwcFailure.invalidStoredState),
      );
      final selected = await store.observeForForget(localOnly: true);
      final reply = Completer<Object?>();
      peer.overrides['managedForget'] = () => reply.future;
      final pending = expectLater(
        selected.forget(),
        throwsA(SiwcFailure.staleObservation),
      );
      final release = selected.release();
      await expectLater(
        selected.forget(),
        throwsA(SiwcFailure.staleObservation),
      );
      expect(peer.methods.last, 'managedForget');
      reply.complete({'failure': 'staleObservation'});
      await Future.wait([pending, release]);
      expect(peer.methods.last, 'managedReleaseObservation');
      peer.overrides['managedRead'] = () => {
        'failure': 'invalidCredentialBinding',
      };
      await expectLater(
        store.observeForForget(localOnly: true),
        throwsA(SiwcFailure.invalidStoredState),
      );
      expect(peer.methods.where((m) => m == 'managedForget'), hasLength(1));
      expect(peer.methods.where((m) => m == 'managedRead'), hasLength(3));
    },
  );

  test(
    'unconfirmed attach or post-attach release never retries or recaptures',
    () async {
      peer.state = 'notConfigured';
      peer.overrides['managedAttach'] = () => {'done': true, 'extra': _marker};
      final first = await peer.open();
      await expectLater(
        first.attach(),
        throwsA(SiwcFailure.settlementUnconfirmed),
      );
      await expectLater(
        first.attach(),
        throwsA(SiwcFailure.staleConfiguration),
      );
      await first.close();

      peer.overrides.remove('managedAttach');
      peer.overrides['managedReleaseObservation'] = () => {
        'failure': 'credentialAccessFailed',
      };
      final second = await peer.open();
      await expectLater(
        second.attach(),
        throwsA(SiwcFailure.storageUnavailable),
      );
      await expectLater(
        second.observe(),
        throwsA(SiwcFailure.staleConfiguration),
      );
      await second.close();
      expect(
        peer.methods.where((m) => m == 'captureCurrentConfiguration'),
        hasLength(2),
      );
      expect(peer.methods.where((m) => m == 'managedAttach'), hasLength(2));
      expect(peer.methods.where((m) => m == 'releaseCapture'), hasLength(2));
    },
  );

  test(
    'release cannot spend in-flight admission tickets; each handle cleans up once',
    () async {
      final store = await peer.open();
      final o = await store.observe();
      final denied = Completer<Object?>(), released = Completer<Object?>();
      peer.overrides['managedBegin'] = () => denied.future;
      peer.overrides['managedReleaseObservation'] = () => released.future;
      const bound = AdeleManagedCredential.maxConcurrentRequestsPerCapture;
      final begins = [
        for (var i = 0; i < bound - 1; i++)
          expectLater(o.reserve(), throwsA(SiwcFailure.busy)),
      ];
      final release = o.release();
      await expectLater(o.reserve(), throwsA(SiwcFailure.staleObservation));
      await expectLater(store.observe(), throwsA(SiwcFailure.busy));
      expect(
        peer.methods.where((m) => m == 'managedBegin'),
        hasLength(bound - 1),
      );
      expect(peer.methods.last, 'managedReleaseObservation');
      released.complete({'done': true});
      await release;
      final fresh = await store.observe();
      await expectLater(fresh.reserve(), throwsA(SiwcFailure.busy));
      denied.complete({'failure': 'busy'});
      await Future.wait(begins);
      await fresh.release();
      await store.close();
    },
  );

  test(
    'invalid ready and retained recovery state clean up without disclosing or confirming',
    () async {
      final store = await peer.open();
      peer.payload = _marker;
      await expectLater(
        store.observe(),
        throwsA(SiwcFailure.invalidStoredState),
      );
      expect(peer.methods.last, 'managedReleaseObservation');
      peer.state = 'interrupted';
      final obs = await store.observe();
      await expectLater(obs.recover(), throwsA(SiwcFailure.invalidStoredState));
      expect(peer.methods.last, 'managedAbandon');
      await obs.release();

      peer.state = 'ready';
      peer.payload = _initial.encode();
      final ready = await store.observe();
      final lease = await ready.reserve();
      await ready.release();
      await expectLater(
        lease.commit(SiwcProtectedState.unregistered(_otherHost)),
        throwsA(SiwcFailure.invalidStoredState),
      );
      expect(peer.methods.last, 'managedAbandon');
      expect(peer.methods, isNot(contains('managedConfirmNoEffect')));
      expect(peer.methods, isNot(contains('managedCommit')));
      for (final safe in [obs, lease, ready, store]) {
        expect(safe.toString(), isNot(contains(_marker)));
      }
      await store.close();
    },
  );

  test(
    'concurrent evidence has reserved cleanup capacity; admission refusals do not leak tickets',
    () async {
      final store = await peer.open();
      const bound = AdeleManagedCredential.maxConcurrentRequestsPerCapture;
      final many = await Future.wait([
        for (var i = 0; i < bound; i++) store.observe(),
      ]);
      await expectLater(store.observe(), throwsA(SiwcFailure.busy));
      await expectLater(many.first.reserve(), throwsA(SiwcFailure.busy));
      await Future.wait(many.skip(1).map((o) => o.release()));
      peer.overrides['managedBegin'] = () => {'failure': 'staleObservation'};
      for (var i = 0; i < bound + 2; i++) {
        await expectLater(
          many.first.reserve(),
          throwsA(SiwcFailure.staleObservation),
        );
      }
      peer.overrides.remove('managedBegin');
      final lease = await many.first.reserve();
      await Future.wait([many.first.release(), many.first.release()]);
      await lease.confirmNoEffect();
      await expectLater(
        many.first.reserve(),
        throwsA(SiwcFailure.staleObservation),
      );
      expect(
        peer.methods.where((m) => m == 'managedReleaseObservation'),
        hasLength(bound),
      );
      expect(
        peer.methods.where((m) => m == 'managedConfirmNoEffect'),
        hasLength(1),
      );
      await store.close();
    },
  );

  test(
    'lost commit acknowledgement: release the known capture, no replay, no no-effect',
    () async {
      final store = await peer.open();
      final observation = await store.observe();
      final lease = await observation.reserve();
      await observation.release();
      peer.overrides['managedCommit'] = () => {'done': true, 'extra': _marker};
      await expectLater(
        lease.commit(_initial),
        throwsA(SiwcFailure.settlementUnconfirmed),
      );
      expect(store.checkLive, throwsA(SiwcFailure.staleConfiguration));
      await store.close();
      expect(peer.methods, [
        'captureCurrentConfiguration',
        'managedRead',
        'managedBegin',
        'managedReleaseObservation',
        'managedCommit',
        'releaseCapture',
      ]);
    },
  );

  for (final recovery in [false, true]) {
    test(
      'close fences in-flight ${recovery ? 'recovery' : 'mutation'} admission and releases capture',
      () async {
        final store = await peer.open();
        peer.state = recovery ? 'interrupted' : 'ready';
        final observation = await store.observe();
        final gate = Completer<Object?>();
        peer.overrides[recovery
            ? 'managedBeginRecovery'
            : 'managedBegin'] = () =>
            gate.future;
        final pending = recovery
            ? observation.recover()
            : observation.reserve();
        expect(
          peer.methods.last,
          recovery ? 'managedBeginRecovery' : 'managedBegin',
        );
        final closed = store.close();
        expect(store.checkLive, throwsA(SiwcFailure.generationRetired));
        expect(peer.methods.last, 'releaseCapture');
        final check = expectLater(
          pending,
          throwsA(
            anyOf(
              SiwcFailure.generationRetired,
              SiwcFailure.staleConfiguration,
            ),
          ),
        );
        gate.complete({
          'reservation': 'b' * 32,
          if (recovery) 'payload': _initial.encode(),
        });
        await Future.wait([closed, check]);
        await observation.release();
        expect(peer.methods, isNot(contains('managedCommit')));
        expect(peer.methods, isNot(contains('managedConfirmNoEffect')));
      },
    );
  }

  test(
    'close drains invoked settlement before releasing capture; fences other operations now',
    () async {
      final store = await peer.open();
      final obs = await store.observe();
      final lease = await obs.reserve();
      await obs.release();
      final gate = Completer<Object?>();
      peer.overrides['managedCommit'] = () => gate.future;
      final committing = lease.commit(_initial);
      final closing = store.close();
      expect(identical(closing, store.close()), isTrue);
      expect(peer.methods.last, 'managedCommit');
      await expectLater(
        store.observe(),
        throwsA(SiwcFailure.generationRetired),
      );
      expect(peer.methods, isNot(contains('releaseCapture')));
      gate.complete({'done': true});
      await Future.wait([committing, closing]);
      expect(peer.methods.last, 'releaseCapture');
      expect(peer.methods, isNot(contains('managedAbandon')));
    },
  );

  test(
    'failure classifications never initialize over locked, corrupt or interrupted storage',
    () async {
      const failures = {
        'notAuthorized': SiwcFailure.notAuthorized,
        'invalidCredentialBinding': SiwcFailure.invalidStoredState,
        'storageUnavailable': SiwcFailure.storageUnavailable,
        'reconciliationRequired': SiwcFailure.reconciliationRequired,
        'recoveryRequired': SiwcFailure.recoveryRequired,
        'busy': SiwcFailure.busy,
        'staleObservation': SiwcFailure.staleObservation,
        'staleConfiguration': SiwcFailure.staleConfiguration,
        'generationUnavailable': SiwcFailure.generationRetired,
      };
      for (final entry in failures.entries) {
        final store = await peer.open();
        peer.overrides['managedRead'] = () => {'failure': entry.key};
        await expectLater(store.establish(), throwsA(entry.value));
        await store.close();
      }
      expect(peer.methods.toSet(), {
        'captureCurrentConfiguration',
        'managedRead',
        'releaseCapture',
      });
    },
  );

  test(
    'memory seam provides stale/ABA protection, one-use settlement, and pending recovery',
    () async {
      final store = SiwcMemoryStore(_initial);
      final first = await store.observe();
      final old = await store.observe();
      final lease = await first.reserve();
      await first.release();
      await expectLater(store.observe(), throwsA(SiwcFailure.busy));
      await lease.confirmNoEffect();
      await expectLater(old.reserve(), throwsA(SiwcFailure.staleObservation));
      await expectLater(lease.abandon(), throwsA(SiwcFailure.staleObservation));
      await old.release();
      final fresh = await store.observe();
      await (await fresh.reserve()).abandon();
      await fresh.release();
      final interrupted = await store.observe(reconcile: true);
      expect(interrupted.state, isNull);
      final recovery = await interrupted.recover();
      await interrupted.release();
      await expectLater(
        recovery.confirmNoEffect(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      await recovery.commit(_initial);
      final last = await store.observe();
      final active = await last.reserve();
      await store.close();
      await expectLater(
        active.commit(_initial),
        throwsA(SiwcFailure.generationRetired),
      );
      await expectLater(
        store.observe(),
        throwsA(SiwcFailure.generationRetired),
      );
      await last.release();
    },
  );
}
