import 'dart:async';

import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_model_provider_backend/src/openai_siwc_configuration.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

const storeTestHost = 'urn:uuid:01234567-89ab-4def-8123-456789abcdef';
const storeTestRecord = {
  'id': 'work',
  'type': OpenAiSiwcConfiguration.recordType,
  'collection': OpenAiSiwcConfiguration.collection,
  'values': {OpenAiSiwcConfiguration.displayNameField: 'Work'},
};
final storeTestInitial = SiwcProtectedState(
  hostId: storeTestHost,
  status: SiwcStatus.unregistered,
);

// Script host replies at the public multiplexer boundary, not the client API.
final class SiwcStorePeer {
  late final mux = AdeleHostRequestMultiplexer(send: _send);
  late final client = AdeleCredentialClient(
    hostRequests: mux,
    hostInfrastructureContext: 'generation',
  );
  final calls = <Map<String, Object?>>[];
  final overrides = <String, FutureOr<Object?> Function()>{};
  var complete = true;
  var records = <Map<String, Object>>[storeTestRecord];
  var state = 'ready';
  var payload = storeTestInitial.encode();
  var _id = 0;
  Iterable<Object?> get methods => calls.map((c) => c['method']);
  String _handle() => (++_id).toRadixString(16).padLeft(32, '0');
  Future<SiwcManagedStore> open() =>
      SiwcManagedStore.capture(client, recordId: 'work', hostId: storeTestHost);

  void _send(Map<String, Object?> m) {
    calls.add(m);
    final method = m['method']! as String;
    Object? standard() => switch (method) {
      'captureCurrentConfiguration' => {
        'capture': '${_handle()}-0000000000000001',
        'records': records,
        'isComplete': complete,
      },
      'releaseCapture' => {'released': true},
      'managedRead' || 'managedReconcile' => {
        'observation': _handle(),
        'state': state,
        if (state == 'ready') 'payload': payload,
      },
      'managedBegin' || 'managedBeginRecovery' => {
        'reservation': _handle(),
        if (method == 'managedBeginRecovery') 'payload': payload,
      },
      'managedEstablish' ||
      'managedAttach' ||
      'managedCommit' ||
      'managedForget' ||
      'managedReleaseObservation' ||
      'managedAbandon' ||
      'managedConfirmNoEffect' => {'done': true},
      _ => fail('Unexpected credential request'),
    };
    final response = (overrides[method] ?? standard)();
    void reply(Object? payload) => mux.handleResponse({
      'kind': 'hostResponse',
      'requestId': m['requestId'],
      'ok': true,
      'payload': payload,
    });
    if (response is Future<Object?>) {
      unawaited(response.then(reply));
    } else {
      reply(response);
    }
  }
}
