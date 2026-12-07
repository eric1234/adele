import 'dart:async';

import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/openai_siwc_configuration.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_store_peer.dart';

const _marker = 'private-field-marker';

Map<String, Object> _record(String id, {Map<String, Object>? values}) => {
  'collection': 'providers',
  'type': 'dev.adele.openai.siwc',
  'id': id,
  'values': values ?? {'display-name': 'ChatGPT'},
};

void main() {
  late SiwcStorePeer peer;
  setUp(
    () => peer = SiwcStorePeer()..records = [_record('work'), _record('home')],
  );
  tearDown(() => peer.mux.close());

  Future<OpenAiSiwcCapture> capture() async =>
      OpenAiSiwcCapture(await peer.client.captureCurrentConfiguration());

  Future<SiwcManagedStore> store(OpenAiSiwcCapture scope, String id) async {
    final selection = scope.retain(scope.select(id));
    try {
      return selection.openStore(hostId: storeTestHost);
    } finally {
      await selection.release();
    }
  }

  test('exact schema, sorted immutable projection, fixed rejection codes', () {
    final values = <Map<String, Object>>[
      {},
      {'display-name': 42},
      {'display-name': '  '},
      {'display-name': '$_marker\x00'},
      {'display-name': '$_marker\x7f'},
      {'display-name': '$_marker\n'},
      {'display-name': 'Name', 'endpoint': _marker},
      {'display-name': 'Name', 'other': _marker},
    ];
    final rejected = <String, String>{};
    final configs = OpenAiSiwcConfiguration.fromRecords(
      AdeleBackendRecords([
        _record('z'),
        _record('a', values: {'display-name': ' Exact '}),
        {..._record('other'), 'collection': 'unrelated'},
        {..._record('api-key'), 'type': 'dev.adele.openai.api-key'},
        for (var i = 0; i < values.length; i++)
          _record('bad-$i', values: values[i]),
      ]),
      onRejected: (id, code) => rejected[id] = code,
    );
    expect(configs.map((c) => c.recordId), ['a', 'z']);
    expect(configs.first.displayName, ' Exact ');
    expect(configs.first.providerId.value, 'dev.adele.openai.siwc.a');
    expect(
      configs.first.catalogProviderId.value,
      'dev.adele.openai.siwc.model-catalog.a',
    );
    expect(configs.clear, throwsUnsupportedError);
    expect(rejected, {
      for (var i = 0; i < values.length; i++)
        'bad-$i': 'openai_siwc_record_invalid_values',
    });
  });

  test(
    'selection is nonsecret, exact even with omissions, and original to one capture',
    () async {
      peer.records.add(_record('invalid', values: {'extra': _marker}));
      final raw = await peer.client.captureCurrentConfiguration();
      final scope = OpenAiSiwcCapture(raw);
      expect(
        () => OpenAiSiwcCapture(raw),
        throwsA(SiwcFailure.staleConfiguration),
      );
      final work = scope.select('work');
      expect(
        () => scope.select('invalid'),
        throwsA(SiwcFailure.invalidStoredState),
      );
      expect(() => scope.select('absent'), throwsA(SiwcFailure.notConfigured));
      final other = await capture();
      expect(() => other.retain(work), throwsA(SiwcFailure.staleConfiguration));
      final copy = OpenAiSiwcConfiguration.fromRecords(
        AdeleBackendRecords([_record('work')]),
      ).single;
      expect(() => scope.retain(copy), throwsA(SiwcFailure.staleConfiguration));
      peer.complete = false;
      final incomplete = await capture();
      expect(incomplete.select('work').providerId, work.providerId);
      expect(
        () => incomplete.select('absent'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(peer.methods.toSet(), {'captureCurrentConfiguration'});
      await Future.wait([
        scope.release(),
        other.release(),
        incomplete.release(),
      ]);
      expect(
        () => scope.select('work'),
        throwsA(SiwcFailure.generationRetired),
      );
      expect(peer.methods.where((m) => m == 'releaseCapture'), hasLength(3));
    },
  );

  test(
    'renaming preserves semantic IDs outside all other provider namespaces',
    () {
      AdeleBackendRecords records(String name, String type) =>
          AdeleBackendRecords([
            {
              ..._record('work', values: {'display-name': name}),
              'type': type,
            },
          ]);
      final config = OpenAiSiwcConfiguration.fromRecords(
        records('Work', OpenAiSiwcConfiguration.recordType),
      ).single;
      final renamed = OpenAiSiwcConfiguration.fromRecords(
        records('Renamed', OpenAiSiwcConfiguration.recordType),
      ).single;
      expect(renamed.providerId, config.providerId);
      expect(renamed.catalogProviderId, config.catalogProviderId);
      final api = OpenAiApiKeyConfiguration.fromRecords(
        records('Work', openAiApiKeyProviderId),
      ).single;
      expect({
        config.providerId.value,
        config.catalogProviderId.value,
        api.providerId.value,
        api.catalogProviderId.value,
        openAiChatGptProviderId,
      }, hasLength(5));
      expect(peer.calls, isEmpty);
    },
  );

  test(
    'retained instance can retry with a nested store after creator release',
    () async {
      final scope = await capture();
      final selection = scope.retain(scope.select('work'));
      final creator = scope.release();
      expect(identical(creator, scope.release()), isTrue);
      await creator;
      expect(
        () => scope.retain(selection.configuration),
        throwsA(SiwcFailure.generationRetired),
      );
      peer.overrides['managedRead'] = () => {'failure': 'storageUnavailable'};
      final first = selection.openStore(hostId: storeTestHost);
      await expectLater(
        first.observe(),
        throwsA(SiwcFailure.storageUnavailable),
      );
      await first.close();
      peer.overrides.clear();
      final second = selection.openStore(hostId: storeTestHost);
      await selection.release();
      expect(selection.checkLive, throwsA(SiwcFailure.generationRetired));
      await (await second.observe()).release();
      await second.close();
      expect(peer.methods, [
        'captureCurrentConfiguration',
        'managedRead',
        'managedRead',
        'managedReleaseObservation',
        'releaseCapture',
      ]);
    },
  );

  test('one ticket budget reserves cleanup capacity across stores', () async {
    final scope = await capture();
    final a = await store(scope, 'work'), b = await store(scope, 'home');
    await scope.release();
    final observation = await a.observe();
    final active = await observation.reserve();
    const bound = AdeleManagedCredential.maxConcurrentRequestsPerCapture;
    final siblings = await Future.wait([
      for (var i = 2; i < bound; i++) b.observe(),
    ]);
    await expectLater(b.observe(), throwsA(SiwcFailure.busy));
    expect(peer.methods.where((m) => m == 'managedRead'), hasLength(bound - 1));
    final gate = Completer<Object?>();
    peer.overrides['managedAbandon'] = () => gate.future;
    peer.overrides['managedReleaseObservation'] = () => gate.future;
    final closing = a.close();
    expect(identical(closing, a.close()), isTrue);
    expect(peer.methods.where((m) => m == 'managedAbandon'), hasLength(1));
    expect(
      peer.methods.where((m) => m == 'managedReleaseObservation'),
      hasLength(1),
    );
    await expectLater(b.observe(), throwsA(SiwcFailure.busy));
    gate.complete({'done': true});
    await closing;
    await observation.release();
    await expectLater(
      active.confirmNoEffect(),
      throwsA(SiwcFailure.staleObservation),
    );
    final admitted = await b.observe();
    final lease = await admitted.reserve();
    await lease.confirmNoEffect();
    await Future.wait([
      for (final o in [admitted, ...siblings]) o.release(),
    ]);
    expect(peer.methods, isNot(contains('releaseCapture')));
    await b.close();
    expect(peer.methods.where((m) => m == 'releaseCapture'), hasLength(1));
  });

  for (final recovery in [false, true]) {
    test(
      'nonfinal close drains late read and ${recovery ? 'recovery' : 'mutation'} admission',
      () async {
        final scope = await capture();
        final a = await store(scope, 'work'), b = await store(scope, 'home');
        await scope.release();
        peer.state = recovery ? 'interrupted' : 'ready';
        final evidence = await a.observe();
        final read = Completer<Object?>(), begin = Completer<Object?>();
        peer.overrides['managedRead'] = () => read.future;
        peer.overrides[recovery
            ? 'managedBeginRecovery'
            : 'managedBegin'] = () =>
            begin.future;
        final pendingRead = expectLater(
          a.observe(),
          throwsA(SiwcFailure.generationRetired),
        );
        final pendingBegin = expectLater(
          recovery ? evidence.recover() : evidence.reserve(),
          throwsA(SiwcFailure.generationRetired),
        );
        var closed = false;
        final close = a.close().then((_) => closed = true);
        read.complete({'state': 'interrupted', 'observation': 'c' * 32});
        await pendingRead;
        expect(closed, isFalse);
        begin.complete({
          'reservation': 'a' * 32,
          if (recovery) 'payload': peer.payload,
        });
        await Future.wait([close, pendingBegin]);
        expect(
          peer.methods.where((m) => m == 'managedReleaseObservation'),
          hasLength(2),
        );
        expect(peer.methods.where((m) => m == 'managedAbandon'), hasLength(1));
        expect(peer.methods, isNot(contains('managedConfirmNoEffect')));
        expect(peer.methods, isNot(contains('managedCommit')));
        expect(peer.methods, isNot(contains('releaseCapture')));
        peer.overrides.clear();
        await (await b.observe()).release();
        await b.close();
        expect(peer.methods.last, 'releaseCapture');
      },
    );
  }

  test(
    'same-record fence spares siblings; uncertain allocation fences the capture',
    () async {
      final scope = await capture();
      final a = await store(scope, 'work'),
          a2 = await store(scope, 'work'),
          b = await store(scope, 'home');
      final evidence = await a.observeForForget();
      await evidence.forget();
      await evidence.release();
      expect(a2.checkLive, throwsA(SiwcFailure.staleConfiguration));
      expect(
        () => scope.select('work'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      await (await b.observe()).release();
      peer.overrides['managedRead'] = () => {'observation': _marker};
      await expectLater(b.observe(), throwsA(SiwcFailure.storageUnavailable));
      expect(
        () => scope.select('home'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(peer.methods.last, 'releaseCapture');
      await Future.wait([a.close(), a2.close(), b.close(), scope.release()]);
      expect(peer.methods.where((m) => m == 'releaseCapture'), hasLength(1));
    },
  );
}
