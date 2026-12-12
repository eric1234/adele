import 'dart:async';
import 'dart:io';

import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_plugin_backend_support/backend_local_state.dart';
import 'package:openai_model_provider_backend/src/openai_configured_siwc.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart';
import 'support/siwc_store_peer.dart';
import 'support/siwc_tokens.dart';

final class _LocalState implements BackendLocalStateService {
  _LocalState(this.path);
  String path;
  final entered = Completer<void>();
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<String> getLocalStateRoot() async {
    calls++;
    if (!entered.isCompleted) entered.complete();
    await gate?.future;
    return path;
  }
}

final _request = ModelProviderRequest(
  historicalReplay: const [],
  model: 'fixture-model',
  instructions: 'Say hello.',
  input: [],
  tools: [],
  toolChoice: ModelProviderToolChoice.none,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: {},
  nativeState: null,
  affinity: null,
);

void main() {
  final now = DateTime.utc(2026, 12);
  late SiwcProtectedState active, withheld;
  late SiwcStorePeer peer;
  late Directory root;
  late _LocalState location;
  late SiwcProviderHttp network;
  late OpenAiConfiguredSiwc instance;

  setUpAll(() async {
    final tokens = SiwcTestTokens();
    SiwcProtectedState state(SiwcSession session) => SiwcProtectedState(
      hostId: storeTestHost,
      registration: session.registration,
      session: session,
      status: SiwcStatus.active,
      lifecycle: 'af' * 16,
    );
    active = state(await tokens.session(now: now, hostId: storeTestHost));
    withheld = state(
      await tokens.session(
        now: now,
        hostId: storeTestHost,
        scope: 'openid profile',
        accessToken: null,
        refreshToken: null,
      ),
    );
  });

  setUp(() async {
    peer = SiwcStorePeer();
    root = await Directory.systemTemp.createTemp('siwc-configured-');
    location = _LocalState(root.path);
    network = SiwcProviderHttp([]);
    final capture = OpenAiSiwcCapture(
      await peer.client.captureCurrentConfiguration(),
    );
    instance = OpenAiConfiguredSiwc(
      capture: capture,
      recordId: 'work',
      localState: location,
      now: () => now,
      createInferenceClient: () => network,
      createHttp: SiwcProviderAuthHttp.new,
    );
    await capture.release();
    addTearDown(() async {
      try {
        await instance.close();
      } finally {
        peer.mux.close();
        await root.delete(recursive: true);
      }
    });
  });

  Future<void> seedIdentity() async {
    final dir = await Directory(
      '${root.path}/plugins/openai/siwc',
    ).create(recursive: true);
    await File('${dir.path}/host-id').writeAsString(storeTestHost);
  }

  Future<String?> failure() async =>
      (await instance.inference.invoke(_request).single)
          .terminal
          ?.failure
          ?.providerCode;
  Matcher catalogFailure(String code) =>
      throwsA(isA<ModelCatalogFailure>().having((e) => e.code, 'code', code));
  int count(String method) => peer.methods.where((m) => m == method).length;

  test(
    'cold construction, unlistened invocation and retirement do not open',
    () async {
      final cold = instance.inference.invoke(_request);
      expect(location.calls, 0);
      expect(root.listSync(), isEmpty);
      expect(peer.methods, ['captureCurrentConfiguration']);
      await instance.close();
      await instance.close();
      expect(
        (await cold.single).terminal?.failure?.kind,
        ModelProviderFailureKind.unavailable,
      );
      await expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      expect(peer.methods, ['captureCurrentConfiguration', 'releaseCapture']);
      expect(location.calls, 0);
      expect(network.closes, 1);
    },
  );

  test(
    'closing during location lookup fences establishment and consumers',
    () async {
      location.gate = Completer();
      final listing = expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      await location.entered.future;
      await instance.close();
      await listing;
      location.gate!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(root.listSync(), isEmpty);
      expect(peer.methods, ['captureCurrentConfiguration', 'releaseCapture']);
    },
  );

  for (final cancelInference in [true, false]) {
    test(
      'one opening survives ${cancelInference ? 'inference' : 'catalog'} cancellation',
      () async {
        await seedIdentity();
        location.gate = Completer();
        final events = <ModelProviderEvent>[];
        final finished = Completer<void>();
        final sub = instance.inference
            .invoke(_request)
            .listen(events.add, onDone: finished.complete);
        await location.entered.future;
        final listing = expectLater(
          instance.catalog.listModels(),
          catalogFailure(cancelInference ? 'authentication' : 'unavailable'),
        );
        if (cancelInference) {
          await sub.cancel();
        } else {
          instance.catalog.close();
          await listing;
        }
        location.gate!.complete();
        await listing;
        if (!cancelInference) await finished.future;
        expect(location.calls, 1);
        expect(
          count('managedRead'),
          2,
          reason: 'One open, one surviving acquisition',
        );
        expect(
          events.map((e) => e.terminal?.failure?.providerCode),
          cancelInference ? isEmpty : ['siwc_authenticationRequired'],
        );
        expect(network.urls, isEmpty);
      },
    );
  }

  test(
    'retirement fences pending managed opening without waiting for unlock',
    () async {
      final entered = Completer<void>(), reply = Completer<Object?>();
      peer.overrides['managedRead'] = () {
        entered.complete();
        return reply.future;
      };
      final listing = expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      await entered.future;
      await instance.close();
      await listing;
      reply.complete({'state': 'notConfigured', 'observation': 'a' * 32});
      await Future<void>.delayed(Duration.zero);
      expect(count('managedRead'), 1);
      expect(count('releaseCapture'), 1);
      expect(network.urls, isEmpty);
    },
  );

  test(
    'signed-out lifecycle is selected once, never upgraded to a later sign-in',
    () async {
      await seedIdentity();
      peer.payload = SiwcProtectedState(
        hostId: storeTestHost,
        status: SiwcStatus.signedOut,
        registration: active.registration,
      ).encode();
      expect(await failure(), 'siwc_authenticationRequired');
      peer.payload = active.encode();
      expect(await failure(), 'siwc_sessionChanged');
      await expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      expect(location.calls, 1);
      expect(network.urls, isEmpty);
    },
  );

  test(
    'a control-published signed-out owner cannot open a later sign-in on first demand',
    () async {
      await instance.close();
      peer.payload = SiwcProtectedState(
        hostId: storeTestHost,
        status: SiwcStatus.signedOut,
        registration: active.registration,
      ).encode();
      final scope = OpenAiSiwcCapture(
        await peer.client.captureCurrentConfiguration(),
      );
      final selection = scope.retain(scope.select('work'));
      final owner = await SiwcAuth.open(
        selection.openStore(hostId: storeTestHost),
        now: () => now,
      );
      await selection.release();
      instance = OpenAiConfiguredSiwc(
        capture: scope,
        recordId: 'work',
        localState: location,
        lifecycle: OpenAiSiwcLifecycle(owner),
        createInferenceClient: () => network,
        createHttp: SiwcProviderAuthHttp.new,
      );
      await scope.release();
      peer.payload = active.encode(); // Changed before either service ever ran.
      expect(await failure(), 'siwc_sessionChanged');
      await expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      expect(location.calls, 0);
      expect(network.urls, isEmpty);
      expect(count('managedBegin'), 0);
    },
  );

  test(
    'an admitted bearer cannot be submitted after the control fence',
    () async {
      await instance.close();
      await seedIdentity();
      final connection = Completer<void>();
      network = SiwcProviderHttp([
        SiwcProviderResponse(),
      ], acquisition: connection.future);
      peer.payload = active.encode();
      final scope = OpenAiSiwcCapture(
        await peer.client.captureCurrentConfiguration(),
      );
      instance = OpenAiConfiguredSiwc(
        capture: scope,
        recordId: 'work',
        localState: location,
        now: () => now,
        createInferenceClient: () => network,
        createHttp: SiwcProviderAuthHttp.new,
      );
      await scope.release();
      final result = failure();
      await network.acquiring.future;
      await instance.fenceDataPlane().timeout(const Duration(seconds: 2));
      expect(connection.isCompleted, isFalse);
      connection.complete();
      expect(await result, 'siwc_sessionChanged');
      expect(network.requests.single.submitted, isFalse);
      expect(network.requests.single.headers.value('authorization'), isNull);
      final reads = count('managedRead');
      expect(await failure(), 'siwc_sessionChanged');
      await expectLater(
        instance.catalog.listModels(),
        catalogFailure('unavailable'),
      );
      expect(count('managedRead'), reads);
    },
  );

  test('identity-only protected state never submits a request', () async {
    await seedIdentity();
    peer.payload = withheld.encode();
    expect(await failure(), 'siwc_permission');
    await expectLater(
      instance.catalog.listModels(),
      catalogFailure('authentication'),
    );
    expect(count('managedBegin'), 0);
    expect(network.urls, isEmpty);
  });

  test(
    'busy open can retry on explicit demand with the same authority',
    () async {
      await seedIdentity();
      peer.overrides['managedRead'] = () => {'failure': 'busy'};
      expect(await failure(), 'siwc_busy');
      expect(count('managedRead'), 1);
      peer.overrides.clear();
      expect(await failure(), 'siwc_authenticationRequired');
      expect(count('captureCurrentConfiguration'), 1);
      expect(network.urls, isEmpty);
    },
  );

  for (final (reason, code) in [
    ('notConfigured', 'notConfigured'),
    ('missingLocally', 'missingLocally'),
    ('invalid', 'invalidStoredState'),
    ('interrupted', 'recoveryRequired'),
    ('notAuthorized', 'notAuthorized'),
    ('reconciliationRequired', 'reconciliationRequired'),
    ('staleConfiguration', 'staleConfiguration'),
    ('generationUnavailable', 'generationRetired'),
    ('storageUnavailable', 'storageUnavailable'),
    ('badLocation', 'hostIdentity'),
  ]) {
    test(
      'both services normalize $reason without fallback or new authority',
      () async {
        switch (reason) {
          case 'notConfigured' || 'missingLocally' || 'interrupted':
            peer.state = reason;
          case 'badLocation':
            location.path = 'untrusted-relative-location';
          case 'invalid':
            peer.payload = 'non-public-invalid-payload';
          default:
            peer.overrides['managedRead'] = () => {'failure': reason};
        }
        expect(await failure(), 'siwc_$code');
        await expectLater(
          instance.catalog.listModels(),
          catalogFailure('unavailable'),
        );
        expect(count('captureCurrentConfiguration'), 1);
        expect(
          peer.methods.toSet().difference({
            'captureCurrentConfiguration',
            'releaseCapture',
            'managedRead',
            'managedReleaseObservation',
          }),
          isEmpty,
        );
        expect(network.urls, isEmpty);
      },
    );
  }

  test(
    'retirement stops admitted HTTP without clearing the selected state',
    () async {
      await seedIdentity();
      peer.payload = active.encode();
      final response = SiwcProviderResponse();
      network.responses.add(response);
      final invoking = instance.inference.invoke(_request).toList();
      await response.listening.future;
      expect(network.requests.single.submitted, true);
      await instance.close();
      await invoking;
      await response.disposed.future;
      expect(count('managedBegin'), 0);
      expect(count('releaseCapture'), 1);
    },
  );
}
