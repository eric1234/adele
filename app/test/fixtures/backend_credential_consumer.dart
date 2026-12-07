import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart'
    show AdeleBackendRecords, AdeleBackendSettings, AdeleHostRequestMultiplexer;

// Test-only controller. Credentials are never read at readiness or advertised.
Future<void> main(List<String> arguments, Object? bootstrapMessage) async {
  final records = AdeleBackendRecords.fromBootstrap(bootstrapMessage).records;
  final settings = AdeleBackendSettings.fromBootstrap(bootstrapMessage).values;
  final bootstrap = bootstrapMessage! as Map;
  final responses = bootstrap['responsePort'] as SendPort;
  final context = bootstrap['hostInfrastructureContext'] as String?;
  var exactRequests = true;
  final hostRequests = AdeleHostRequestMultiplexer(
    send: (message) {
      final payload = message['payload'];
      exactRequests =
          exactRequests &&
          message['serviceId'] == backendCredentialServiceId &&
          payload is Map &&
          switch (message['method']) {
            'captureCurrentConfiguration' => payload.isEmpty,
            'releaseCapture' =>
              payload.length == 1 && _validCapture(payload['capture']),
            'readCredential' || 'readCapturedCredential' =>
              (message['method'] == 'readCredential'
                      ? payload.length == 4
                      : payload.length == 5 &&
                            _validCapture(payload['capture'])) &&
                  const [
                    'collection',
                    'recordType',
                    'recordId',
                    'slot',
                  ].every((key) => payload[key] is String),
            _ => false,
          };
      responses.send(message);
    },
  );
  final client = AdeleCredentialClient(
    hostRequests: hostRequests,
    hostInfrastructureContext: context ?? 'absent-test-context',
  );
  final captures = <AdeleCredentialCapture>[];
  var startupCapture = client.takeStartupManagedCapture(bootstrap);
  final managed = _ManagedProbe(captures);

  Map<String, Object?> captured(int index) => {
    'index': index,
    'records': captures[index].records,
    'isComplete': captures[index].isComplete,
  };

  Map<String, Object?> failure(AdeleCredentialFailure error) => {
    'failure': error.kind.name,
    'display': error.toString(),
  };

  Future<Map<String, Object?>> control(Map<Object?, Object?> command) async {
    try {
      final payload = Map<String, Object?>.from(command['payload'] as Map);
      switch (command['method']) {
        case 'takeStartup':
          final capture = startupCapture;
          if (capture == null) return {'available': false};
          startupCapture = null;
          captures.add(capture);
          return captured(captures.length - 1);
        case 'managed':
          return await managed.run(payload);
        case 'records':
          return {'records': records};
        case 'snapshot':
          return {
            'records': records,
            'settings': settings,
            'exactRequests': exactRequests,
          };
        case 'context':
          return {'context': context};
        case 'servicePresent':
          try {
            await hostRequests
                .bindInfrastructure(
                  hostInfrastructureContext: context ?? 'absent-test-context',
                  serviceId: backendCredentialServiceId,
                )
                .request('readCredential', const {});
            return {'servicePresent': true};
          } on AdeleRemoteFailure catch (error) {
            if (error.code != 'service_unavailable') rethrow;
            return {'servicePresent': false};
          }
        case 'read':
          // Only explicit read controls can return a successful secret.
          return {
            'secret': await client.readCredential(
              collection: payload['collection'] as String,
              recordType: payload['recordType'] as String,
              recordId: payload['recordId'] as String,
              slot: payload['slot'] as String,
            ),
          };
        case 'capture':
          final capture = await client.captureCurrentConfiguration();
          captures.add(capture);
          return captured(captures.length - 1);
        case 'readCaptured':
          return {
            'secret': await captures[payload['index'] as int].readCredential(
              collection: payload['collection'] as String,
              recordType: payload['recordType'] as String,
              recordId: payload['recordId'] as String,
              slot: payload['slot'] as String,
            ),
          };
        case 'release':
          await captures[payload['index'] as int].release();
          return {'released': true};
        case 'retained':
          return {
            'captures': [for (var i = 0; i < captures.length; i++) captured(i)],
            'immutable': captures.every((capture) {
              final records = capture.records;
              return _rejectsMutation(() => records.length = records.length) &&
                  records.every((record) {
                    final values = record['values']! as Map<String, Object>;
                    return _rejectsMutation(
                          () => record['id'] = record['id']!,
                        ) &&
                        _rejectsMutation(values.clear);
                  });
            }),
            'exactRequests': exactRequests,
          };
        case 'attack':
          // Negative-only bypass tests strict host parsing and stolen grants.
          // Even an unexpected successful attack returns no credential content.
          final result = await hostRequests
              .bindInfrastructure(
                hostInfrastructureContext:
                    payload['context'] as String? ??
                    context ??
                    'absent-test-context',
                serviceId: backendCredentialServiceId,
              )
              .request(
                payload['method'] as String? ?? 'readCredential',
                Map<String, Object?>.from(payload['arguments'] as Map),
              );
          if (result is Map && result.length == 1) {
            for (final kind in AdeleCredentialFailureKind.values) {
              if (result['failure'] == kind.name) {
                return failure(AdeleCredentialFailure(kind));
              }
            }
          }
          return {'authorized': result is Map && result['secret'] is String};
        default:
          return {'failure': 'unsupportedTestOperation'};
      }
    } on AdeleManagedCredentialFailure catch (error) {
      return {'failure': error.kind.name};
    } on AdeleCredentialFailure catch (error) {
      return failure(error);
    } on AdeleRemoteFailure catch (error) {
      return failure(
        AdeleCredentialFailure(switch (error.code) {
          'host_infrastructure_unavailable' || 'host_invocation_unavailable' =>
            AdeleCredentialFailureKind.generationUnavailable,
          'service_unavailable' => AdeleCredentialFailureKind.notAuthorized,
          _ => AdeleCredentialFailureKind.credentialAccessFailed,
        }),
      );
    } on Object {
      return failure(
        const AdeleCredentialFailure(
          AdeleCredentialFailureKind.credentialAccessFailed,
        ),
      );
    }
  }

  final commands = ReceivePort();
  (bootstrap['bootstrapPort'] as SendPort).send({
    'kind': 'ready',
    'commandPort': commands.sendPort,
    'pluginBackendProtocolVersion': arguments.contains('invalid-ready')
        ? -1
        : adelePluginBackendProtocolVersion,
    if (arguments.contains('reject-registration'))
      'extensionExposures': [
        {
          'extensionPointId': 'test.unsupported',
          'extensionId': 'test.credentials.unsupported',
          'configurationContext': 'default',
          'serviceId': 'test.unsupported',
          'metadata': <String, Object?>{},
        },
      ],
  });
  try {
    await for (final message in commands) {
      if (hostRequests.handleResponse(message)) continue;
      if (message is! Map || message['kind'] != 'request') continue;
      if (message['method'] == 'shutdown') {
        hostRequests.close();
        responses.send({
          'kind': 'response',
          'requestId': message['requestId'],
          'ok': true,
          'payload': {'stopping': true},
        });
        break;
      }
      // Receiving reverse replies must not wait for the forward controller call.
      unawaited(
        control(message).then((result) {
          responses.send({
            'kind': 'response',
            'requestId': message['requestId'],
            'ok': true,
            'payload': jsonDecode(jsonEncode(result)),
          });
        }),
      );
    }
  } finally {
    hostRequests.close();
    commands.close();
  }
}

bool _validCapture(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{32}-[0-9a-f]{16}$').hasMatch(value);

bool _rejectsMutation(void Function() mutate) {
  try {
    mutate();
    return false;
  } on UnsupportedError {
    return true;
  }
}

// Keep real typed observations and reservations inside this generation. The test
// controller exchanges only labels, not handles, protected values or revisions.
final class _ManagedProbe {
  _ManagedProbe(this.captures);
  final List<AdeleCredentialCapture> captures;
  final observations = <String, AdeleManagedObservation>{};
  AdeleManagedReservation? reservation;

  // Locally generated synthetic contents exceed the separate manual read limit.
  String contents(String label) => 'synthetic-managed:$label:${'ab' * 1500}';

  Future<Map<String, Object?>> run(Map<String, Object?> command) async {
    final key = command['observation'] as String;
    switch (command['op']) {
      case 'read':
        final value = await captures[command['index'] as int]
            .managedCredential(
              collection: command['collection'] as String,
              recordType: command['recordType'] as String,
              recordId: command['recordId'] as String,
              slot: command['slot'] as String,
            )
            .read();
        observations[key] = value;
        return switch (value) {
          AdeleManagedNotConfigured() => {'state': 'notConfigured'},
          AdeleManagedMissingLocally() => {'state': 'missingLocally'},
          AdeleManagedReady() => {
            'state': 'ready',
            'matches':
                value.payload.reveal() == contents(command['label'] as String),
          },
          AdeleManagedInterrupted() => {'state': 'interrupted'},
        };
      case 'attach':
        await (observations[key] as AdeleManagedNotConfigured).attach(
          contents('initial'),
        );
      case 'begin':
        reservation = await (observations[key] as AdeleManagedReady)
            .beginMutation();
      case 'recover':
        final res = await (observations[key] as AdeleManagedInterrupted)
            .beginRecovery();
        reservation = res;
        return {'matches': res.payload.reveal() == contents('replacement')};
      case 'commit':
        await reservation!.commit(contents(command['label'] as String));
      case 'forget':
        await (observations[key] as AdeleManagedReady).forget();
      default:
        throw StateError('Unknown managed fixture operation.');
    }
    return {'done': true};
  }
}
