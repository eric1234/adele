import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

void main() {
  test(
    'reverse dispatch and malformed diagnostics redact private contents',
    () async {
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  void send(Map<String, Object?> message) => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, ...message}));
  send({'kind': 'hostHello'});
  final decoder = BackendHostFrameDecoder();
  final generations = <String, String>{};
  final pending = <int, Map<String, Object?>>{};
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        generations[message['pluginId'] as String] = message['generation'] as String;
        send({'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
      } else if (message['kind'] == 'request') {
        pending[message['requestId'] as int] = message;
        send({'kind': 'response', 'payload': 'private-secret-or-native-error'});
        send({'kind': 'hostRequest', 'requestId': message['requestId'], 'pluginId': message['pluginId'],
          'generation': generations[message['pluginId']], 'hostContextKind': 'invocation',
          'hostContext': (message['payload'] as Map)['context'], 'serviceId': 'fixture', 'method': 'read', 'payload': {}});
      } else if (message['kind'] == 'hostResponse') {
        final original = pending.remove(message['requestId'])!;
        send({'kind': 'response', 'requestId': original['requestId'], 'pluginId': original['pluginId'], 'ok': true, 'payload': message});
      } else if (message['kind'] == 'shutdownHost') {
        send({'kind': 'hostStopped', 'requestId': message['requestId']});
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final diagnostics = <String>[];
      final host = await fake.start(onDiagnostic: diagnostics.add);
      addTearDown(host.close);
      final connection = await host.startPlugin(
        pluginId: 'redaction',
        artifactUri: Uri.file('/unused'),
      );
      const marker = 'private-secret-or-native-error';
      for (final fields in <Map<String, Object?>?>[
        null,
        {'ok': true, 'private': marker},
        {
          'ok': false,
          'error': {
            'code': marker,
            'message': marker,
            'details': [marker],
          },
        },
        {
          'ok': true,
          'payload': {'secret': marker, 'invalid': Object()},
        },
      ]) {
        final dispatcher = _PendingHostDispatcher();
        final invocation = connection.openHostInvocation({
          'fixture': dispatcher,
        });
        addTearDown(invocation.close);
        final pending = connection.request('reverse', {
          'context': invocation.id,
        });
        await dispatcher.entered.future;
        if (fields == null) {
          dispatcher.result.completeError(StateError(marker));
        } else {
          dispatcher.result.complete({
            'kind': 'response',
            'requestId': dispatcher.requestId,
            ...fields,
          });
        }
        final response = await pending as Map;
        expect(response['ok'], false);
        expect(response['payload'], isNull);
        expect(response.toString(), isNot(contains(marker)));
        expect(
          (response['error'] as Map)['code'],
          anyOf('internal_error', 'response_encoding_failed'),
        );
      }
      expect(diagnostics, isNotEmpty);
      expect(diagnostics.join(), isNot(contains(marker)));
      expect(
        const PluginRemoteFailure(code: marker, message: marker).toString(),
        'Plugin request failed.',
      );
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    'captures and validates settings and records before callbacks or awaits',
    () async {
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  void send(Map<String, Object?> message) => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, ...message}));
  final starts = <String, Map<String, Object?>>{};
  final decoder = BackendHostFrameDecoder();
  send({'kind': 'hostHello'});
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      final pluginId = message['pluginId'] as String?;
      if (message['kind'] == 'startPlugin') {
        starts[pluginId!] = message;
        send({'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': pluginId});
      } else if (message['kind'] == 'request') {
        send({'kind': 'response', 'requestId': message['requestId'], 'pluginId': pluginId, 'ok': true,
          'payload': {'starts': starts.length, 'settings': starts[pluginId]!['settings'], 'records': starts[pluginId]!['records']}});
      } else if (message['kind'] == 'shutdownHost') {
        send({'kind': 'hostStopped', 'requestId': message['requestId']});
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      addTearDown(host.close);
      var callbacks = 0;
      for (final invalid in <Object>[1.5, [], {}, Object()]) {
        await expectLater(
          host.startPlugin(
            pluginId: 'settings',
            artifactUri: Uri.file('/unused'),
            settings: {'count': invalid},
            createInfrastructureServices: (_) {
              callbacks++;
              return {};
            },
          ),
          throwsFormatException,
        );
      }
      expect(callbacks, 0);
      final recordValues = <String, Object?>{'label': 'original', 'count': 7};
      final record = <String, Object?>{
        'collection': 'providers',
        'type': 'dev.adele.fixture.provider',
        'id': 'work',
        'values': recordValues,
      };
      for (final invalid in <Object?>[null, 1.5, [], {}, Object()]) {
        await expectLater(
          host.startPlugin(
            pluginId: 'records',
            artifactUri: Uri.file('/unused'),
            records: [
              {
                ...record,
                'values': {'count': invalid},
              },
            ],
            createInfrastructureServices: (_) {
              callbacks++;
              return {};
            },
          ),
          throwsFormatException,
        );
      }
      expect(callbacks, 0);
      final records = [record];
      final source = <String, Object>{
        'count': 7,
        'enabled': true,
        'label': 'first',
      };
      final starting = host.startPlugin(
        pluginId: 'settings',
        artifactUri: Uri.file('/unused'),
        settings: source,
        records: records,
        createInfrastructureServices: (_) {
          callbacks++;
          source['count'] = 19;
          recordValues['count'] = 19;
          record['id'] = 'changed';
          records.clear();
          return {};
        },
      );
      source.clear();
      final connection = await starting;
      expect(callbacks, 1);
      expect(await connection.request('bootstrap', {}), {
        'starts': 1,
        'settings': {'count': 7, 'enabled': true, 'label': 'first'},
        'records': [
          {
            'collection': 'providers',
            'type': 'dev.adele.fixture.provider',
            'id': 'work',
            'values': {'label': 'original', 'count': 7},
          },
        ],
      });
      final empty = await host.startPlugin(
        pluginId: 'empty',
        artifactUri: Uri.file('/unused'),
      );
      expect(await empty.request('bootstrap', {}), {
        'starts': 2,
        'settings': <String, Object>{},
        'records': <Object?>[],
      });
    },
  );

  group('contextual unary channel', () {
    late _FakeHost fake;
    late PluginBackendHost host;
    late PluginBackendConnection connection;
    late AdeleStreamChannel configured;

    setUpAll(() async {
      fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  void send(Map<String, Object?> message) => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, ...message}));
  void respond(Map<String, Object?> request, Object? payload, {bool fail = false}) => send({
    'kind': 'response', 'requestId': request['requestId'], 'pluginId': request['pluginId'], 'ok': !fail,
    if (fail) 'error': {'code': 'fixture_failure', 'message': 'Declared failure', 'declaredFailureType': 'FixtureFailure', 'details': {'value': 7}}
    else 'payload': payload,
  });
  send({'kind': 'hostHello'});
  final decoder = BackendHostFrameDecoder();
  final counts = <String, int>{};
  final generations = <String, String>{};
  final reverse = <int, Map<String, Object?>>{};
  final terminalReverseIds = <int>{};
  Map<String, Object?>? terminalReverseResult;
  Map<String, Object?>? pending;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      final pluginId = message['pluginId'] as String?;
      if (message['kind'] == 'startPlugin') {
        counts[pluginId!] = 0;
        generations[pluginId] = message['generation'] as String;
        send({'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': pluginId});
      } else if (message['kind'] == 'stopPlugin') {
        send({'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': pluginId});
      } else if (message['kind'] == 'request') {
        if (message['method'] == 'count') {
          respond(message, counts[pluginId]);
        } else if (message['method'] == 'release') {
          final original = pending!;
          pending = null;
          respond(original, original, fail: (message['payload'] as Map)['fail'] == true);
          respond(message, null);
        } else if (message['method'] == 'reverse') {
          reverse[message['requestId'] as int] = message;
          send({'kind': 'hostRequest', 'requestId': message['requestId'], 'pluginId': pluginId,
            'generation': generations[pluginId], 'hostContextKind': 'invocation',
            'hostContext': (message['payload'] as Map)['context'], 'serviceId': 'fixture',
            'method': 'fixture.read', 'payload': {}});
        } else if (message['method'] == 'terminal-reverse-result') {
          respond(message, terminalReverseResult);
        } else if (message['method'] == 'terminal-and-termination') {
          stdout.add([
            ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion,
              'kind': 'response', 'requestId': message['requestId'], 'pluginId': pluginId,
              'ok': true, 'payload': 'terminal success'}),
            ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion,
              'kind': 'pluginFailed', 'pluginId': pluginId, 'requestIds': [],
              'error': {'code': 'plugin_exited', 'message': 'Terminated after response'}}),
          ]);
        } else if (message['method'] == 'terminal-and-reverse') {
          final fail = (message['payload'] as Map)['fail'] == true;
          terminalReverseIds.add(message['requestId'] as int);
          terminalReverseResult = null;
          stdout.add([
            ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion,
              'kind': 'response', 'requestId': message['requestId'], 'pluginId': pluginId, 'ok': !fail,
              if (fail) 'error': {'code': 'fixture_failure', 'message': 'Terminal failure'}
              else 'payload': 'terminal success'}),
            ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion,
              'kind': 'hostRequest', 'requestId': message['requestId'], 'pluginId': pluginId,
              'generation': generations[pluginId], 'hostContextKind': 'invocation',
              'hostContext': message['hostInvocationContext'], 'serviceId': 'fixture',
              'method': 'fixture.read', 'payload': {}}),
          ]);
        } else {
          counts[pluginId!] = counts[pluginId]! + 1;
          if (message['method'] == 'hold') {
            pending = message;
          } else {
            respond(message, message, fail: message['method'] == 'fail');
          }
        }
      } else if (message['kind'] == 'hostResponse') {
        if (terminalReverseIds.remove(message['requestId'])) {
          terminalReverseResult = message;
        } else {
          respond(reverse.remove(message['requestId'])!, message);
        }
      } else if (message['kind'] == 'shutdownHost') {
        send({'kind': 'hostStopped', 'requestId': message['requestId']});
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      host = await fake.start();
      addTearDown(host.close);
    });

    setUp(() async {
      connection = await host.startPlugin(
        pluginId: 'dev.adele.contextual-owner',
        artifactUri: Uri.file('/unused'),
      );
      addTearDown(connection.close);
      configured = connection.channelFor(
        connection.configurationContext('captured-context'),
        'captured-service',
      );
    });

    test(
      'preserves exact route and payload without changing ordinary calls',
      () async {
        final invocation = connection.openHostInvocation({});
        var validations = 0;
        final contextual = connection.bindHostInvocation(
          channel: configured,
          invocation: invocation,
          validate: () => validations++,
        );
        expect(contextual, isNot(isA<AdeleStreamChannel>()));
        expect(
          () => (contextual as dynamic).stream(
            'observe',
            const <String, Object?>{},
          ),
          throwsNoSuchMethodError,
        );
        final payload = <String, Object?>{
          'configurationContext': 'payload-context',
          'serviceId': 'payload-service',
          'hostInvocationContext': 'payload-token',
          'nested': {'value': 7},
        };
        final response =
            await contextual.request('fixture.read', payload) as Map;
        expect(response['pluginId'], 'dev.adele.contextual-owner');
        expect(response['configurationContext'], 'captured-context');
        expect(response['serviceId'], 'captured-service');
        expect(response['method'], 'fixture.read');
        expect(response['payload'], payload);
        expect(response['hostInvocationContext'], invocation.id);
        expect(validations, 3);
        expect(invocation.isClosed, isTrue);
        for (final ordinary in <AdeleRequestChannel>[configured, connection]) {
          final response =
              await ordinary.request('fixture.read', payload) as Map;
          expect(response.containsKey('hostInvocationContext'), isFalse);
          expect(response['payload'], payload);
        }
        expect(await connection.request('count', {}), 3);
      },
    );

    test(
      'record apply captures exact handlers and grants no frontend channel',
      () async {
        PreparedRecordApplyHandler declared() => PreparedRecordApplyHandler(
          recordType: RecordTypeId('dev.adele.owner.account'),
          serviceId: 'account.configuration',
          method: 'applyAccount',
        );
        final handler = declared();
        final input = [handler];
        final owner = await host.startPlugin(
          pluginId: 'dev.adele.owner',
          artifactUri: Uri.file('/unused'),
          recordApplyHandlers: input,
          createInfrastructureServices: (_) {
            input.clear();
            return {};
          },
        );
        addTearDown(owner.close);
        final id = ConfigurationRecordId('account-a');
        expect(
          () => OwningBackendChannel.credentialPresentation(
            connection: owner,
            descriptor: PreparedSettingsCredentialPresentation(
              extensionId: ExtensionId('dev.adele.owner.slot'),
              library: 'package:fixture/view.dart',
              entrypoint: 'buildView',
              service: handler.serviceId,
              unary: ['inspect'],
              stream: [],
            ),
            recordId: id,
            validateOwner: owner.validateInfrastructureContext,
            validatePresentation: () {},
            validateSavedRecord: () {},
            observeOwnerRetirement: owner.onInfrastructureRevoked,
          ),
          throwsStateError,
        );
        for (final context in [
          owner.defaultConfigurationContext,
          owner.configurationContext('other'),
        ]) {
          // Neither arbitrary-method channels (including streams and contextual
          // calls) nor presentation-local grants may use a reserved service.
          expect(
            () => owner.channelFor(context, handler.serviceId),
            throwsStateError,
          );
          expect(
            () => OwningBackendChannel(
              connection: owner,
              configurationContext: context,
              backendServices: [handler.serviceId],
              validateOwner: () {},
              validatePresentation: () {},
            ),
            throwsStateError,
          );
        }
        await expectLater(
          owner.requestRecordApply(declared(), id),
          throwsStateError,
        );
        await expectLater(
          connection.requestRecordApply(handler, id),
          throwsStateError,
        );
        expect(await owner.request('count', {}), 0);
        final response = await owner.requestRecordApply(handler, id) as Map;
        expect(response['serviceId'], handler.serviceId);
        expect(response['method'], handler.method);
        expect(response['configurationContext'], 'default');
        expect(response['pluginId'], 'dev.adele.owner');
        expect(response['payload'], {'recordId': 'account-a'});
        expect(response.containsKey('hostInvocationContext'), isFalse);
        owner.revokeInfrastructureContext();
        await expectLater(
          owner.requestRecordApply(handler, id),
          throwsA(isA<PluginConnectionClosed>()),
        );
        expect(await owner.request('count', {}), 1);
      },
    );

    test('startup managed handoff fences failed and retired issuers', () async {
      final artifact = Uri.file('/unused');
      const id = 'capture-start';
      var entered = false;
      await expectLater(
        host.startPlugin(
          pluginId: id,
          artifactUri: artifact,
          createStartupManagedCapture: (_) async {
            entered = true;
            return {};
          },
        ),
        throwsStateError,
      );
      expect(entered, isFalse);
      for (final failure in ['malformed', 'oversized-frame', 'revoked']) {
        final issue = Completer<Map<String, Object?>>();
        late PluginBackendConnection issuer;
        var revoked = 0;
        final start = host.startPlugin(
          pluginId: id,
          artifactUri: artifact,
          arguments: [
            if (failure == 'oversized-frame')
              'x' * maximumBackendHostFrameLength,
          ],
          createInfrastructureServices: (owner) {
            issuer = owner;
            owner.onInfrastructureRevoked(() => revoked++);
            return {backendCredentialServiceId: _PendingHostDispatcher()};
          },
          createStartupManagedCapture: (owner) {
            expect(owner, same(issuer));
            owner.validateInfrastructureContext();
            return issue.future;
          },
        );
        if (failure == 'revoked') issuer.revokeInfrastructureContext();
        issue.complete({
          'capture': '0123456789abcdef0123456789abcdef-0000000000000001',
          'isComplete': true,
          'records': [],
          if (failure == 'malformed')
            'unknown': 'rejected before frame delivery',
        });
        await expectLater(start, switch (failure) {
          'revoked' => throwsA(isA<PluginConnectionClosed>()),
          'oversized-frame' => throwsA(isA<BackendHostProtocolException>()),
          _ => throwsFormatException,
        });
        expect(revoked, 1);
        expect(issuer.isClosed, isTrue);
      }
      final retry = await host.startPlugin(pluginId: id, artifactUri: artifact);
      await retry.close();
    });

    test(
      'allows only one request including while its response is pending',
      () async {
        final invocation = connection.openHostInvocation({});
        var validations = 0;
        final contextual = connection.bindHostInvocation(
          channel: configured,
          invocation: invocation,
          validate: () => validations++,
        );
        final pending = contextual.request('hold', {});
        expect(await connection.request('count', {}), 1);
        expect(invocation.isClosed, isFalse);
        await expectLater(contextual.request('again', {}), throwsStateError);
        expect(invocation.isClosed, isFalse);
        expect(validations, 1);
        await connection.request('release', {});
        expect((await pending as Map)['hostInvocationContext'], invocation.id);
        expect(invocation.isClosed, isTrue);
        await expectLater(contextual.request('again', {}), throwsStateError);
        expect(validations, 3);
        expect(await connection.request('count', {}), 1);
      },
    );

    for (final fail in [false, true]) {
      test(
        'terminal receipt revokes before a batched reverse request, failure=$fail',
        () async {
          final dispatcher = _PendingHostDispatcher();
          final invocation = connection.openHostInvocation({
            'fixture': dispatcher,
          });
          final contextual = connection.bindHostInvocation(
            channel: configured,
            invocation: invocation,
            validate: () {},
          );
          final result = contextual.request('terminal-and-reverse', {
            'fail': fail,
          });
          if (fail) {
            await expectLater(
              result,
              throwsA(
                isA<PluginRemoteFailure>().having(
                  (error) => error.code,
                  'code',
                  'fixture_failure',
                ),
              ),
            );
          } else {
            expect(await result, 'terminal success');
          }
          final reverseResult =
              await connection.request('terminal-reverse-result', {}) as Map;
          dispatcher.result.complete({
            'kind': 'response',
            'requestId': dispatcher.requestId,
            'ok': true,
            'payload': 'late',
          });
          expect(
            dispatcher.calls,
            0,
            reason:
                'Even synchronous dispatcher entry must be fenced at terminal receipt.',
          );
          expect(
            (reverseResult['error'] as Map)['code'],
            'host_invocation_unavailable',
          );
          expect(invocation.isClosed, isTrue);
          final ordinary = await configured.request('fixture.read', {}) as Map;
          expect(ordinary.containsKey('hostInvocationContext'), isFalse);
        },
      );
    }

    test(
      'selection validation survives synchronous receipt revocation',
      () async {
        for (final rejectAtReceipt in [true, false]) {
          final invocation = connection.openHostInvocation({});
          final failure = StateError('Captured selection retired.');
          var valid = true;
          var validations = 0;
          final contextual = connection.bindHostInvocation(
            channel: configured,
            invocation: invocation,
            validate: () {
              validations++;
              if (!valid) throw failure;
              if (validations == 2) {
                if (rejectAtReceipt) throw failure;
                scheduleMicrotask(() => valid = false);
              }
            },
          );
          await expectLater(
            contextual.request('fixture.read', {}),
            throwsA(same(failure)),
          );
          expect(validations, 3);
          expect(invocation.isClosed, isTrue);
        }
      },
    );

    test('checks generation after synchronous receipt revocation', () async {
      final invocation = connection.openHostInvocation({});
      final contextual = connection.bindHostInvocation(
        channel: configured,
        invocation: invocation,
        validate: () {},
      );
      await expectLater(
        contextual.request('terminal-and-termination', {}),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(invocation.isClosed, isTrue);
      expect(connection.isClosed, isTrue);
    });

    test(
      'rejects foreign, unconfigured, rebound, and closed authority',
      () async {
        final foreign = await host.startPlugin(
          pluginId: 'foreign',
          artifactUri: Uri.file('/unused'),
        );
        addTearDown(foreign.close);
        final invocation = connection.openHostInvocation({});
        addTearDown(invocation.close);
        final foreignInvocation = foreign.openHostInvocation({});
        final foreignChannel = foreign.channelFor(
          foreign.configurationContext('captured-context'),
          'captured-service',
        );
        final contextual = connection.bindHostInvocation(
          channel: configured,
          invocation: invocation,
          validate: () {},
        );
        for (final channel in [connection, foreignChannel, contextual]) {
          expect(
            () => connection.bindHostInvocation(
              channel: channel,
              invocation: invocation,
              validate: () {},
            ),
            throwsArgumentError,
          );
        }
        expect(
          () => connection.bindHostInvocation(
            channel: configured,
            invocation: foreignInvocation,
            validate: () {},
          ),
          throwsArgumentError,
        );
        expect(invocation.isClosed, isFalse);
        expect(foreignInvocation.isClosed, isFalse);
        invocation.close();
        expect(
          () => connection.bindHostInvocation(
            channel: configured,
            invocation: invocation,
            validate: () {},
          ),
          throwsA(isA<PluginConnectionClosed>()),
        );
        expect(await connection.request('count', {}), 0);
      },
    );

    test(
      'validates before dispatch and consumes failed admission attempts',
      () async {
        for (final invalidation in [
          'binding',
          'invocation',
          'during-validation',
        ]) {
          final invocation = connection.openHostInvocation({});
          final failure = StateError('Captured binding retired.');
          var validations = 0;
          final contextual = connection.bindHostInvocation(
            channel: configured,
            invocation: invocation,
            validate: () {
              validations++;
              if (invalidation == 'binding') throw failure;
              if (invalidation == 'during-validation') invocation.close();
            },
          );
          if (invalidation == 'invocation') invocation.close();
          await expectLater(
            contextual.request('fixture.read', {}),
            throwsA(
              invalidation == 'binding'
                  ? same(failure)
                  : isA<PluginConnectionClosed>(),
            ),
          );
          expect(invocation.isClosed, isTrue);
          await expectLater(contextual.request('again', {}), throwsStateError);
          expect(validations, 1);
        }
        expect(await connection.request('count', {}), 0);
      },
    );

    test(
      'fences successful and failed settlement after authority retirement',
      () async {
        var calls = 0;
        for (final invalidation in ['binding', 'invocation']) {
          for (final fail in [false, true]) {
            final invocation = connection.openHostInvocation({});
            var valid = true;
            var validations = 0;
            final failure = StateError('Captured selection retired.');
            final contextual = connection.bindHostInvocation(
              channel: configured,
              invocation: invocation,
              validate: () {
                validations++;
                if (!valid) throw failure;
              },
            );
            final pending = contextual.request('hold', {});
            expect(await connection.request('count', {}), ++calls);
            if (invalidation == 'binding') {
              valid = false;
            } else {
              invocation.close();
            }
            final assertion = expectLater(
              pending,
              throwsA(
                invalidation == 'binding'
                    ? same(failure)
                    : isA<PluginConnectionClosed>(),
              ),
            );
            await connection.request('release', {'fail': fail});
            await assertion;
            expect(validations, 3);
            expect(invocation.isClosed, isTrue);
            await expectLater(
              contextual.request('again', {}),
              throwsStateError,
            );
          }
        }
        expect(await connection.request('count', {}), 4);
      },
    );

    test(
      'preserves remote failures and revokes after serialization failure',
      () async {
        final invocation = connection.openHostInvocation({});
        var validations = 0;
        final contextual = connection.bindHostInvocation(
          channel: configured,
          invocation: invocation,
          validate: () => validations++,
        );
        await expectLater(
          contextual.request('fail', {}),
          throwsA(
            isA<PluginRemoteFailure>()
                .having((error) => error.code, 'code', 'fixture_failure')
                .having(
                  (error) => error.declaredFailureType,
                  'type',
                  'FixtureFailure',
                )
                .having((error) => error.details, 'details', {'value': 7}),
          ),
        );
        expect(invocation.isClosed, isTrue);
        expect(validations, 3);
        final malformedInvocation = connection.openHostInvocation({});
        final malformed = connection.bindHostInvocation(
          channel: configured,
          invocation: malformedInvocation,
          validate: () => validations++,
        );
        await expectLater(
          malformed.request('bad', {'value': Object()}),
          throwsA(isA<BackendHostProtocolException>()),
        );
        expect(validations, 5);
        expect(malformedInvocation.isClosed, isTrue);
        await expectLater(malformed.request('again', {}), throwsStateError);
        expect(await connection.request('count', {}), 1);
      },
    );

    test(
      'either exact registration retirement revokes pending host calls without stopping the backend',
      () async {
        for (final retiredIndex in [0, 1]) {
          final registry = CapabilityRegistry();
          final providers = [
            for (final role in ['callable', 'environment'])
              ProviderDescriptor(
                id: ProviderId('dev.adele.fixture.$role.provider'),
                capability: CapabilityKey(
                  id: CapabilityId('dev.adele.fixture.$role'),
                  majorVersion: 1,
                ),
                pluginId: connection.pluginId,
                displayName: role,
                serviceId: 'captured-service',
              ),
          ];
          final endpoint = AdeleRequestChannelEndpoint(
            channel: configured,
            serviceId: 'captured-service',
            isAvailable: () => !connection.isClosed,
          );
          final registrations = [
            for (final provider in providers)
              registry.register(provider: provider, endpoint: endpoint),
          ];
          for (final registration in registrations) {
            addTearDown(registration.close);
          }
          final bindings = [
            for (final provider in providers)
              registry.resolve(provider.capability),
          ];
          final dispatcher = _PendingHostDispatcher();
          final invocation = connection.openHostInvocation({
            'fixture': dispatcher,
          });
          for (final binding in bindings) {
            addTearDown(binding.onRetire(invocation.close));
          }
          final contextual = connection.bindHostInvocation(
            channel: bindings.first.requestChannel,
            invocation: invocation,
            validate: () {
              for (final binding in bindings) {
                binding.endpointAs<AdeleRequestChannelEndpoint>();
              }
            },
          );
          final pending = contextual.request('hold', {});
          final assertion = expectLater(
            pending,
            throwsA(isA<ProviderUnavailable>()),
          );
          final reverse = connection.request('reverse', {
            'context': invocation.id,
          });
          await dispatcher.entered.future;
          final retiring = registrations[retiredIndex].close();
          expect(invocation.isClosed, isTrue);
          expect(connection.isClosed, isFalse);
          expect(registrations[1 - retiredIndex].isClosed, isFalse);
          await retiring;
          final revoked =
              await reverse.timeout(const Duration(seconds: 1)) as Map;
          expect(
            (revoked['error'] as Map)['code'],
            'host_invocation_unavailable',
          );
          dispatcher.result.complete({
            'kind': 'response',
            'requestId': dispatcher.requestId,
            'ok': true,
            'payload': 'late',
          });
          final replacement = registry.register(
            provider: providers[retiredIndex],
            endpoint: endpoint,
          );
          addTearDown(replacement.close);
          expect(replacement.owns(bindings[retiredIndex]), isFalse);
          await connection.request('release', {});
          await assertion;
          final replay =
              await connection.request('reverse', {'context': invocation.id})
                  as Map;
          expect(
            (replay['error'] as Map)['code'],
            'host_invocation_unavailable',
          );
          expect(dispatcher.calls, 1);
          final ordinary = await configured.request('fixture.read', {}) as Map;
          expect(ordinary.containsKey('hostInvocationContext'), isFalse);
          final freshBinding = registry.resolve(providers.first.capability);
          final freshInvocation = connection.openHostInvocation({});
          final fresh = connection.bindHostInvocation(
            channel: freshBinding.requestChannel,
            invocation: freshInvocation,
            validate: () {
              freshBinding.endpointAs<AdeleRequestChannelEndpoint>();
            },
          );
          expect(
            (await fresh.request('fixture.read', {})
                as Map)['hostInvocationContext'],
            freshInvocation.id,
          );
          for (final registration in registrations) {
            await registration.close();
          }
          await replacement.close();
        }
      },
    );

    test(
      'cannot migrate captured route or invocation to a same-ID replacement',
      () async {
        final invocation = connection.openHostInvocation({});
        final contextual = connection.bindHostInvocation(
          channel: configured,
          invocation: invocation,
          validate: () {},
        );
        await connection.close();
        final replacement = await host.startPlugin(
          pluginId: connection.pluginId,
          artifactUri: Uri.file('/unused'),
        );
        addTearDown(replacement.close);
        final replacementChannel = replacement.channelFor(
          replacement.configurationContext('captured-context'),
          'captured-service',
        );
        final replacementInvocation = replacement.openHostInvocation({});
        expect(invocation.isClosed, isTrue);
        await expectLater(
          contextual.request('fixture.read', {}),
          throwsA(isA<PluginConnectionClosed>()),
        );
        expect(
          () => replacement.bindHostInvocation(
            channel: configured,
            invocation: replacementInvocation,
            validate: () {},
          ),
          throwsArgumentError,
        );
        expect(
          () => replacement.bindHostInvocation(
            channel: replacementChannel,
            invocation: invocation,
            validate: () {},
          ),
          throwsArgumentError,
        );
        expect(await replacement.request('count', {}), 0);
        final fresh = replacement.bindHostInvocation(
          channel: replacementChannel,
          invocation: replacementInvocation,
          validate: () {},
        );
        expect(
          (await fresh.request('fixture.read', {})
              as Map)['hostInvocationContext'],
          replacementInvocation.id,
        );
        expect(replacementInvocation.isClosed, isTrue);
      },
    );
  }, timeout: const Timeout(Duration(minutes: 1)));

  test(
    'runtime rejects wrong stamped generation and settles revoked host requests once',
    () async {
      expect(backendHostProtocolVersion, 1);
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  void send(Map<String, Object?> message) => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, ...message}));
  send({'kind': 'hostHello'});
  final decoder = BackendHostFrameDecoder();
  final generations = <String, String>{};
  final pending = <int, Map<String, Object?>>{};
  var responses = 0;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      final kind = message['kind'];
      if (kind == 'startPlugin') {
        generations[message['pluginId'] as String] = message['generation'] as String;
        send({'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
      } else if (kind == 'stopPlugin') {
        send({'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
      } else if (kind == 'request') {
        if (message['method'] == 'count' || message['method'] == 'generation') {
          send({'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true,
            'payload': message['method'] == 'count' ? responses : generations[message['pluginId']]});
          continue;
        }
        final payload = message['payload'] as Map;
        pending[message['requestId'] as int] = message;
        send({'kind': message['method'] == 'reverseStream' ? 'hostStreamOpen' : 'hostRequest', 'requestId': message['requestId'], 'pluginId': message['pluginId'],
          'generation': payload['generation'] ?? generations[message['pluginId']],
          'hostContextKind': 'invocation', 'hostContext': payload['context'], 'serviceId': 'fixture', 'method': 'fixture.invoke', 'payload': {}});
      } else if (kind == 'hostResponse' || kind == 'hostStreamFailure') {
        responses++;
        final original = pending.remove(message['requestId']);
        if (original != null) send({'kind': 'response', 'requestId': original['requestId'], 'pluginId': original['pluginId'], 'ok': true, 'payload': message});
        if (kind == 'hostStreamFailure') send({'kind': 'hostStreamAck', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'generation': message['generation']});
      } else if (kind == 'shutdownHost') {
        send({'kind': 'hostStopped', 'requestId': message['requestId']});
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      addTearDown(host.close);
      final connection = await host.startPlugin(
        pluginId: 'owner',
        artifactUri: Uri.file('/unused'),
      );
      final oldGeneration = await connection.request('generation', const {});
      final dispatcher = _PendingHostDispatcher();
      final invocation = connection.openHostInvocation({'fixture': dispatcher});
      final wrong =
          await connection.request('reverse', {
                'context': invocation.id,
                'generation': 'wrong',
              })
              as Map;
      expect((wrong['error'] as Map)['code'], 'host_invocation_unavailable');
      expect(dispatcher.calls, 0);
      final pending = connection.request('reverse', {'context': invocation.id});
      await dispatcher.entered.future;
      invocation.close();
      final revoked = await pending.timeout(const Duration(seconds: 1)) as Map;
      expect((revoked['error'] as Map)['code'], 'host_invocation_unavailable');
      dispatcher.result.complete({
        'kind': 'response',
        'requestId': dispatcher.requestId,
        'ok': true,
        'payload': 'late',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await connection.request('count', const {}), 2);
      await connection.close();
      final replacement = await host.startPlugin(
        pluginId: 'owner',
        artifactUri: Uri.file('/unused'),
      );
      expect(
        await replacement.request('generation', const {}),
        isNot(oldGeneration),
      );
      final replacementInvocation = replacement.openHostInvocation({
        'fixture': dispatcher,
      });
      final stale =
          await replacement.request('reverse', {
                'context': replacementInvocation.id,
                'generation': oldGeneration,
              })
              as Map;
      expect((stale['error'] as Map)['code'], 'host_invocation_unavailable');
      final staleStream =
          await replacement.request('reverseStream', {
                'context': replacementInvocation.id,
                'generation': oldGeneration,
              })
              as Map;
      expect(staleStream['kind'], 'hostStreamFailure');
      expect(
        (staleStream['error'] as Map)['code'],
        'host_invocation_unavailable',
      );
      expect(dispatcher.calls, 1);
      await host.close();
      expect(replacementInvocation.isClosed, isTrue);
    },
    // Includes AOT fixture compilation; operation settlement remains bounded above.
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    'uncorrelatable reverse controls from shared host retire all connections',
    () async {
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  void send(Map<String, Object?> message) => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, ...message}));
  send({'kind': 'hostHello'});
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        send({'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
      } else if (message['kind'] == 'request') {
        send({'kind': 'hostStreamCredit', 'requestId': 999, 'pluginId': message['pluginId'], 'generation': 'unknown', 'credit': 1});
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      addTearDown(host.close);
      final first = await host.startPlugin(
        pluginId: 'first',
        artifactUri: Uri.file('/unused'),
      );
      final peer = await host.startPlugin(
        pluginId: 'peer',
        artifactUri: Uri.file('/unused'),
      );
      await expectLater(
        first.request('inject', {}),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(await peer.terminated, isA<PluginConnectionClosed>());
      expect(host.isClosed, isTrue);
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test(
    'host termination is observable without live plugin connections',
    () async {
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'capabilityExposures': []}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginFailed', 'pluginId': message['pluginId'], 'requestIds': [message['requestId']], 'error': {'code': 'plugin_exited', 'message': 'Plugin failed but host is alive'}}));
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      for (final mode in [
        'no plugins',
        'zero exposures',
        'all plugins failed',
      ]) {
        final host = await fake.start();
        addTearDown(host.close);
        bool signalled = false;
        unawaited(host.terminated.then((_) => signalled = true));
        if (mode != 'no plugins') {
          final connection = await host.startPlugin(
            pluginId: 'dev.adele.fixture',
            artifactUri: Uri.file('/unused.aot'),
          );
          expect(connection.capabilityExposures, isEmpty);
          if (mode == 'all plugins failed') {
            await expectLater(
              connection.request('crash', const {}),
              throwsA(isA<PluginRemoteFailure>()),
            );
            await connection.terminated;
          }
        }
        expect(host.isClosed, isFalse);
        expect(signalled, isFalse);
        expect(Process.killPid(host.processId), isTrue);
        final reason = await host.terminated.timeout(
          const Duration(seconds: 5),
        );
        expect(
          reason,
          isA<PluginConnectionClosed>().having(
            (value) => value.message,
            'message',
            startsWith('Backend host exited with code '),
          ),
        );
        expect(host.isClosed, isTrue);
        expect(signalled, isTrue);
        await host.close();
        expect(await host.terminated, same(reason));
      }
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  test('normal host close signals termination without an error future', () async {
    final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    await host.close();
    // Attach after closure to verify the reason is retained without an unhandled error.
    final reason = await host.terminated.timeout(const Duration(seconds: 1));
    expect(reason, isA<PluginConnectionClosed>());
    expect(host.isClosed, isTrue);
    await host.close();
    expect(await host.terminated, same(reason));
  });

  test(
    'invalid advertised readiness stops partial connection before replacement',
    () async {
      final fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  var running = false;
  var starts = 0;
  var stops = 0;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      final response = <String, Object?>{'protocolVersion': backendHostProtocolVersion, 'requestId': message['requestId'], 'pluginId': message['pluginId']};
      if (message['kind'] == 'startPlugin') {
        if (running) {
          response.addAll({'kind': 'error', 'error': {'code': 'still_running', 'message': 'Partial connection leaked'}});
        } else {
          running = true;
          starts++;
          response.addAll({'kind': 'pluginReady', 'capabilityExposures': starts == 1 ? null : []});
        }
      } else if (message['kind'] == 'stopPlugin') {
        running = false;
        stops++;
        response['kind'] = 'pluginStopped';
      } else if (message['kind'] == 'request') {
        response.addAll({'kind': 'response', 'ok': true, 'payload': stops});
      } else if (message['kind'] == 'shutdownHost') {
        response['kind'] = 'hostStopped';
        stdout.add(encodeBackendHostFrame(response));
        exit(0);
      }
      stdout.add(encodeBackendHostFrame(response));
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      addTearDown(host.close);
      await expectLater(
        host.startPlugin(
          pluginId: 'dev.adele.provider',
          artifactUri: Uri.file('/unused.aot'),
        ),
        throwsFormatException,
      );
      expect(host.isClosed, isFalse);
      final replacement = await host.startPlugin(
        pluginId: 'dev.adele.provider',
        artifactUri: Uri.file('/unused.aot'),
      );
      expect(await replacement.request('stops', const {}), 1);
      await replacement.close();
    },
  );

  test('rejects mismatched protocol before plugin activation', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion + 1, 'kind': 'hostHello'}));
  stdin.listen((_) {});
}
''');
    addTearDown(fake.dispose);
    await expectLater(
      fake.start(),
      throwsA(
        isA<BackendHostProtocolException>().having(
          (BackendHostProtocolException error) => error.message,
          'message',
          contains('host protocol'),
        ),
      ),
    );
  });

  test('times out startup and terminates the host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
void main() => stdin.listen((_) {});
''');
    addTearDown(fake.dispose);
    await expectLater(
      fake.start(startupTimeout: const Duration(milliseconds: 100)),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('forces termination after graceful shutdown timeout', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  stdin.listen((_) {});
}
''');
    addTearDown(fake.dispose);
    final List<String> diagnostics = <String>[];
    final PluginBackendHost host = await fake.start(
      onDiagnostic: diagnostics.add,
      shutdownTimeout: const Duration(milliseconds: 100),
    );
    await host.close();
    expect(host.isClosed, isTrue);
    expect(await host.terminated, isA<PluginConnectionClosed>());
    expect(
      diagnostics.any((String value) => value.contains('shutdown failed')),
      isTrue,
    );
  });

  test('reports structured plugin startup errors', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      stdout.add(encodeBackendHostFrame({
        'protocolVersion': backendHostProtocolVersion,
        'kind': 'error',
        'requestId': message['requestId'],
        'pluginId': message['pluginId'],
        'error': {'code': 'plugin_start_failed', 'message': 'bad artifact'},
      }));
    }
  });
}
''');
    addTearDown(fake.dispose);
    final PluginBackendHost host = await fake.start();
    await expectLater(
      host.startPlugin(
        pluginId: 'broken',
        artifactUri: Uri.file('/missing.aot'),
      ),
      throwsA(
        isA<PluginRemoteFailure>().having(
          (PluginRemoteFailure value) => value.code,
          'code',
          'plugin_start_failed',
        ),
      ),
    );
    await host.close(graceful: false);
  });

  test('parses optional declared failure type', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      stdout.add(encodeBackendHostFrame({
        'protocolVersion': backendHostProtocolVersion,
        'kind': 'error',
        'requestId': message['requestId'],
        'pluginId': message['pluginId'],
        'error': {
          'declaredFailureType': 'sample.failure',
          'code': 'declared',
          'message': 'Declared failure',
          'details': {'reason': 'test'},
        },
      }));
    }
  });
}
''');
    addTearDown(fake.dispose);
    final List<String> diagnostics = <String>[];
    final PluginBackendHost host = await fake.start(
      onDiagnostic: (String message) {
        diagnostics.add(message);
        stderr.writeln(message);
      },
    );
    await expectLater(
      host.startPlugin(pluginId: 'declared', artifactUri: Uri.file('/unused')),
      throwsA(
        isA<PluginRemoteFailure>()
            .having(
              (PluginRemoteFailure value) => value.declaredFailureType,
              'declaredFailureType',
              'sample.failure',
            )
            .having(
              (PluginRemoteFailure value) => value.details['reason'],
              'details',
              'test',
            ),
      ),
    );
    await host.close(graceful: false);
  });

  for (final entry in <String, String>{
    'missing details': '',
    'non-map details': "'details': 'invalid',",
  }.entries) {
    test('rejects declared failure with ${entry.key}', () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      stdout.add(encodeBackendHostFrame({
        'protocolVersion': backendHostProtocolVersion,
        'kind': 'error',
        'requestId': message['requestId'],
        'pluginId': message['pluginId'],
        'error': {
          'declaredFailureType': 'sample.failure',
          'code': 'declared',
          'message': 'Declared failure',
          ${entry.value}
        },
      }));
    }
  });
}
''');
      addTearDown(fake.dispose);
      final PluginBackendHost host = await fake.start();
      await expectLater(
        host.startPlugin(
          pluginId: 'malformed-declared',
          artifactUri: Uri.file('/unused'),
        ),
        throwsA(
          isA<PluginRemoteFailure>()
              .having(
                (PluginRemoteFailure value) => value.code,
                'code',
                'invalid_response',
              )
              .having(
                (PluginRemoteFailure value) => value.declaredFailureType,
                'declaredFailureType',
                isNull,
              ),
        ),
      );
      await host.close(graceful: false);
    });
  }

  test(
    'does not return a stale connection when plugin fails during startup',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  var starts = 0;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        starts++;
        stdout.add([
          ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}),
          if (starts == 1) ...encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginFailed', 'pluginId': message['pluginId'], 'requestIds': [], 'error': {'code': 'plugin_exited', 'message': 'exited during startup'}}),
        ]);
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final PluginBackendHost host = await fake.start();
      await expectLater(
        host.startPlugin(
          pluginId: 'racy',
          artifactUri: Uri.file('/unused.aot'),
        ),
        throwsA(isA<PluginRemoteFailure>()),
      );
      final PluginBackendConnection restarted = await host.startPlugin(
        pluginId: 'racy',
        artifactUri: Uri.file('/unused.aot'),
      );
      expect(restarted.isClosed, isFalse);
      await restarted.close();
      await host.close();
    },
  );

  test(
    'reports structured connection termination when the host exits',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  var started = false;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (!started) {
        started = true;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else {
        exit(7);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final PluginBackendHost host = await fake.start();
      final PluginBackendConnection connection = await host.startPlugin(
        pluginId: 'test',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.request('pending', const <String, Object?>{}),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(await connection.terminated, isA<PluginConnectionClosed>());
      expect(await host.terminated, same(await connection.terminated));
      expect(host.isClosed, isTrue);
    },
  );

  test('fails plugin stop when the host exits during stop', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        exit(9);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final PluginBackendHost host = await fake.start();
    final PluginBackendConnection connection = await host.startPlugin(
      pluginId: 'stop-exit',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.close().timeout(const Duration(seconds: 5)),
      throwsA(isA<PluginConnectionClosed>()),
    );
    expect(connection.isClosed, isTrue);
    expect(host.isClosed, isTrue);
    await host.close();
  });

  test('diagnoses unknown response IDs', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': 999, 'ok': true}));
  stdin.listen((_) {});
}
''');
    addTearDown(fake.dispose);
    final List<String> diagnostics = <String>[];
    final PluginBackendHost host = await fake.start(
      onDiagnostic: diagnostics.add,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(diagnostics, contains('Unknown or duplicate host response ID 999.'));
    await host.close(graceful: false);
  });

  for (final wrongPlugin in <bool>[true, false]) {
    test(
      'kills host after ${wrongPlugin ? 'cross-plugin frame' : 'item without credit'}',
      () async {
        final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': message['requestId'], 'pluginId': ${wrongPlugin ? "'wrong-plugin'" : "message['pluginId']"}, 'payload': 1}));
        ${wrongPlugin ? '' : "Future<void>.delayed(Duration.zero, () => stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'payload': 2})));"}
      }
    }
  });
  await Completer<void>().future;
}
''');
        addTearDown(fake.dispose);
        final host = await fake.start();
        final int pid = host.processId;
        final connection = await host.startPlugin(
          pluginId: 'corrupt-host',
          artifactUri: Uri.file('/unused.aot'),
        );
        if (wrongPlugin) {
          await expectLater(
            connection.stream('events', const {}),
            emitsError(isA<PluginConnectionClosed>()),
          );
        } else {
          late final StreamSubscription<Object?> subscription;
          subscription = connection.stream('events', const {}).listen((_) {
            subscription.pause();
          });
          while (!host.isClosed) {
            await Future<void>.delayed(Duration.zero);
          }
        }
        expect(host.isClosed, isTrue);
        expect(connection.isClosed, isTrue);
        await host.close().timeout(const Duration(seconds: 2));
        final ProcessResult alive = await Process.run('kill', <String>[
          '-0',
          '$pid',
        ]);
        expect(alive.exitCode, isNot(0));
      },
    );
  }

  for (final extraField in <bool>[false, true]) {
    test(
      'kills host after stream item with ${extraField ? 'extra field' : 'missing payload'}',
      () async {
        final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': message['requestId'], 'pluginId': message['pluginId'], ${extraField ? "'payload': null, 'extra': true" : ''}}));
      }
    }
  });
  await Completer<void>().future;
}
''');
        addTearDown(fake.dispose);
        final host = await fake.start();
        final int pid = host.processId;
        final connection = await host.startPlugin(
          pluginId: 'malformed-item',
          artifactUri: Uri.file('/unused.aot'),
        );
        final values = <Object?>[];
        final errors = <Object>[];
        final terminal = Completer<void>();
        connection
            .stream('events', const {})
            .listen(
              values.add,
              onError: (Object error) {
                errors.add(error);
                terminal.complete();
              },
            );
        await terminal.future;
        expect(values, isEmpty);
        expect(errors.single, isA<PluginConnectionClosed>());
        await host.close().timeout(const Duration(seconds: 2));
        final ProcessResult alive = await Process.run('kill', <String>[
          '-0',
          '$pid',
        ]);
        expect(alive.exitCode, isNot(0));
      },
    );
  }

  test('accepts explicit null stream item payload', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'payload': null}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelled', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': 'alive'}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'null-item',
      artifactUri: Uri.file('/unused.aot'),
    );
    final value = Completer<Object?>();
    late final StreamSubscription<Object?> subscription;
    subscription = connection.stream('events', const {}).listen((item) {
      subscription.pause();
      value.complete(item);
    });
    expect(await value.future, isNull);
    await subscription.cancel();
    expect(await connection.request('ping', const {}), 'alive');
    await connection.close();
    await host.close();
  });

  test(
    'removes pending requests after synchronous serialization failure',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final List<String> diagnostics = <String>[];
      final PluginBackendHost host = await fake.start(
        onDiagnostic: diagnostics.add,
      );
      final PluginBackendConnection connection = await host.startPlugin(
        pluginId: 'serialize',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.request('bad', <String, Object?>{'value': Object()}),
        throwsA(isA<BackendHostProtocolException>()),
      );
      await connection.close();
      await host.close();
      expect(
        diagnostics.where((String value) => value.contains('response ID')),
        isEmpty,
      );
    },
  );

  test('kills and reaps host after malformed stdout', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  await stdout.flush();
  final decoder = BackendHostFrameDecoder();
  var started = false;
  stdin.listen((bytes) async {
    for (final message in decoder.add(bytes)) {
      if (!started) {
        started = true;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
        await stdout.flush();
      } else {
        stdout.add([0, 0, 0, 1, 255]);
        await stdout.flush();
      }
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final PluginBackendHost host = await fake.start();
    final int pid = host.processId;
    final PluginBackendConnection connection = await host.startPlugin(
      pluginId: 'malformed',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.request('pending', const <String, Object?>{}),
      throwsA(
        isA<PluginConnectionClosed>().having(
          (PluginConnectionClosed value) => value.message,
          'message',
          contains('Malformed host output'),
        ),
      ),
    );
    expect(host.isClosed, isTrue);
    expect(connection.isClosed, isTrue);
    final reason = await host.terminated;
    expect(
      reason,
      isA<PluginConnectionClosed>().having(
        (value) => value.message,
        'message',
        contains('Malformed host output'),
      ),
    );
    expect(await connection.terminated, same(reason));
    await host.close().timeout(const Duration(seconds: 2));
    expect(await host.terminated, same(reason));
    final ProcessResult alive = await Process.run('kill', <String>[
      '-0',
      '$pid',
    ]);
    expect(alive.exitCode, isNot(0));
    await expectLater(
      host.startPlugin(pluginId: 'late', artifactUri: Uri.file('/unused.aot')),
      throwsA(isA<PluginConnectionClosed>()),
    );
  });

  test(
    'does not retain pending state after synchronous encoding failure',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      final kind = switch (message['kind']) {
        'startPlugin' => 'pluginReady',
        'stopPlugin' => 'pluginStopped',
        'shutdownHost' => 'hostStopped',
        _ => 'response',
      };
      stdout.add(encodeBackendHostFrame({
        'protocolVersion': backendHostProtocolVersion,
        'kind': kind,
        'requestId': message['requestId'],
        'pluginId': message['pluginId'],
      }));
      if (message['kind'] == 'shutdownHost') exit(0);
    }
  });
}
''');
      addTearDown(fake.dispose);
      final PluginBackendHost host = await fake.start();
      final PluginBackendConnection connection = await host.startPlugin(
        pluginId: 'retryable',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.request('bad', <String, Object?>{'value': double.nan}),
        throwsA(isA<BackendHostProtocolException>()),
      );
      await connection.close();
      final PluginBackendConnection retried = await host.startPlugin(
        pluginId: 'retryable',
        artifactUri: Uri.file('/unused.aot'),
      );
      expect(retried.isClosed, isFalse);
      await host.close();
      expect(host.isClosed, isTrue);
    },
  );

  test('streams ordered items with pause, resume, and cancellation', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  final sequences = <int, int>{};
  final pendingCredits = <int>{};
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        final id = message['requestId'] as int;
        sequences[id] = 0;
        if (pendingCredits.remove(id)) {
          sequences[id] = 1;
          stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': id, 'pluginId': message['pluginId'], 'payload': 0}));
        }
      } else if (message['kind'] == 'streamCredit') {
        final id = message['requestId'] as int;
        final sequence = sequences[id];
        if (sequence == null) {
          pendingCredits.add(id);
          continue;
        }
        sequences[id] = sequence + 1;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamItem', 'requestId': id, 'pluginId': message['pluginId'], 'payload': sequence}));
      } else if (message['kind'] == 'streamCancel') {
        final id = message['requestId'] as int;
        sequences.remove(id);
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelled', 'requestId': id, 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final List<String> diagnostics = <String>[];
    final PluginBackendHost host = await fake.start(
      onDiagnostic: diagnostics.add,
    );
    final PluginBackendConnection connection = await host.startPlugin(
      pluginId: 'streaming',
      artifactUri: Uri.file('/unused.aot'),
    );
    final List<int> items = <int>[];
    late final StreamSubscription<Object?> subscription;
    final Completer<void> first = Completer<void>();
    subscription = connection.stream('events', const {}).listen((event) {
      items.add(event! as int);
      if (items.length == 1) {
        subscription.pause();
        first.complete();
      }
    });
    await first.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        fail('No first stream item. Diagnostics: $diagnostics');
      },
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(items, <int>[0]);
    subscription.resume();
    while (items.length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    await subscription.cancel().timeout(const Duration(seconds: 2));
    expect(items, <int>[0, 1]);
    await connection.close();
    await host.close();
  });

  test('host disappearance errors an active stream', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        exit(7);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final PluginBackendHost host = await fake.start();
    final PluginBackendConnection connection = await host.startPlugin(
      pluginId: 'vanishing',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const <String, Object?>{}),
      emitsError(isA<PluginConnectionClosed>()),
    );
  });

  test('pause before first item does not grant duplicate credit', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  var credits = 0;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCredit') {
        credits++;
        if (credits > 1) stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'diagnostic', 'stage': 'test', 'message': 'duplicate-credit'}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelled', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final diagnostics = <String>[];
    final PluginBackendHost host = await fake.start(
      onDiagnostic: (message) {
        diagnostics.add(message);
      },
    );
    final connection = await host.startPlugin(
      pluginId: 'paused',
      artifactUri: Uri.file('/unused.aot'),
    );
    final subscription = connection.stream('events', const {}).listen((_) {});
    subscription.pause();
    subscription.resume();
    subscription.pause();
    subscription.resume();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(diagnostics, isNot(contains(contains('duplicate-credit'))));
    await subscription.cancel();
    await host.close(graceful: false);
  });

  test('cancellation timeout retires its plugin generation', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final PluginBackendHost host = await fake.start(
      shutdownTimeout: const Duration(milliseconds: 50),
    );
    final connection = await host.startPlugin(
      pluginId: 'stuck',
      artifactUri: Uri.file('/unused.aot'),
    );
    final subscription = connection.stream('events', const {}).listen((_) {});
    await subscription.cancel().timeout(const Duration(seconds: 1));
    expect(connection.isClosed, isTrue);
    await connection.terminated.timeout(const Duration(seconds: 1));
    final replacement = await host.startPlugin(
      pluginId: 'stuck',
      artifactUri: Uri.file('/unused.aot'),
    );
    expect(replacement.isClosed, isFalse);
    await replacement.close();
    await host.close();
  });

  test('cancellation timeout starts only after host forwarding', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  Map<String, Object?>? pendingCancel;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCancel') {
        pendingCancel = message;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'diagnostic', 'stage': 'test', 'message': 'cancel-queued'}));
      } else if (message['kind'] == 'request' && message['method'] == 'forward-cancel') {
        final cancel = pendingCancel!;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': cancel['requestId'], 'pluginId': cancel['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelled', 'requestId': cancel['requestId'], 'pluginId': cancel['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': true}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': 'alive'}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final queued = Completer<void>();
    final host = await fake.start(
      shutdownTimeout: const Duration(milliseconds: 50),
      onDiagnostic: (message) {
        if (message.contains('cancel-queued') && !queued.isCompleted) {
          queued.complete();
        }
      },
    );
    final connection = await host.startPlugin(
      pluginId: 'forwarding-delay',
      artifactUri: Uri.file('/unused.aot'),
    );
    final helper = await host.startPlugin(
      pluginId: 'forwarding-helper',
      artifactUri: Uri.file('/unused.aot'),
    );
    final subscription = connection.stream('events', const {}).listen((_) {});
    bool cancelled = false;
    final cancelling = subscription.cancel().then((_) => cancelled = true);
    await queued.future;
    await Future<void>.delayed(const Duration(milliseconds: 75));
    expect(cancelled, isFalse);
    expect(connection.isClosed, isFalse);
    await helper.request('forward-cancel', const {});
    await cancelling;
    expect(await connection.request('ping', const {}), 'alive');
    await connection.close();
    await helper.close();
    await host.close();
  });

  test(
    'lazy streams reject stale owner generations before remote open',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  var opens = 0;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        opens++;
      } else if (message['kind'] == 'streamCredit') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamDone', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': opens}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final PluginBackendHost host = await fake.start();
      final generationA = await host.startPlugin(
        pluginId: 'same-id',
        artifactUri: Uri.file('/unused.aot'),
      );
      final staleWithoutReplacement = generationA.stream('events', const {});
      final staleWithReplacement = generationA.stream('events', const {});
      await generationA.close();
      await expectLater(
        staleWithoutReplacement,
        emitsError(isA<PluginConnectionClosed>()),
      );
      final generationB = await host.startPlugin(
        pluginId: 'same-id',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        staleWithReplacement,
        emitsError(isA<PluginConnectionClosed>()),
      );
      expect(await generationB.request('open-count', const {}), 0);
      await expectLater(generationB.stream('events', const {}), emitsDone);
      expect(await generationB.request('open-count', const {}), 1);
      await generationB.close();
      await host.close();
    },
  );

  test('generic host errors terminate correlated streams', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'error', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': {'code': 'invalid_command', 'message': 'Method is empty.'}}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': 'alive'}));
      } else if (message['kind'] == 'stopPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'stream-error',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('', const {}),
      emitsError(
        isA<PluginRemoteFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_command',
        ),
      ),
    );
    expect(await connection.request('ping', const {}), 'alive');
    await connection.close();
    await host.close();
  });

  for (final error in <Map<String, Object?>>[
    <String, Object?>{
      'code': 'with_details',
      'message': 'details',
      'details': <String, Object?>{'value': 1},
    },
    <String, Object?>{
      'code': 'declared',
      'message': 'declared',
      'declaredFailureType': 'fixture.failure',
      'details': <String, Object?>{},
    },
  ]) {
    test('accepts valid stream error shape ${error['code']}', () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'error', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': ${jsonEncode(error)}}));
      if (message['kind'] == 'stopPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'shutdownHost') { stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']})); exit(0); }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      final connection = await host.startPlugin(
        pluginId: 'valid-error',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.stream('events', const {}),
        emitsError(
          isA<PluginRemoteFailure>().having(
            (failure) => failure.code,
            'code',
            error['code'],
          ),
        ),
      );
      expect(host.isClosed, isFalse);
      await connection.close();
      await host.close();
    });
  }

  test('rejects stream error with non-map details', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'error', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': {'code': 'bad', 'message': 'bad', 'details': []}}));
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'bad-details',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const {}),
      emitsError(isA<PluginConnectionClosed>()),
    );
    await host.close();
  });

  for (final error in <Map<String, Object?>>[
    <String, Object?>{'code': 'compact_failure', 'message': 'compact'},
    <String, Object?>{
      'code': 'structured_failure',
      'message': 'structured',
      'details': <String, Object?>{'value': 1},
    },
    <String, Object?>{
      'code': 'declared_failure',
      'message': 'declared',
      'declaredFailureType': 'fixture.failure',
      'details': <String, Object?>{},
    },
  ]) {
    test('accepts valid streamFailure shape ${error['code']}', () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamFailure', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': ${jsonEncode(error)}}));
      if (message['kind'] == 'stopPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'shutdownHost') { stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']})); exit(0); }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      final connection = await host.startPlugin(
        pluginId: 'valid-stream-failure',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.stream('events', const {}),
        emitsError(
          isA<PluginRemoteFailure>().having(
            (failure) => failure.code,
            'code',
            error['code'],
          ),
        ),
      );
      expect(host.isClosed, isFalse);
      await connection.close();
      await host.close();
    });
  }

  for (final entry in <Object?>[
    <String, Object?>{},
    <String, Object?>{'code': 'bad', 'message': 'bad', 'details': <Object?>[]},
    <String, Object?>{
      'code': 'bad',
      'message': 'bad',
      'declaredFailureType': 'fixture.failure',
    },
  ].asMap().entries) {
    final int index = entry.key;
    final Object? error = entry.value;
    test('rejects malformed streamFailure payload $index', () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamFailure', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': ${jsonEncode(error)}}));
    }
  });
  await Completer<void>().future;
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      final int pid = host.processId;
      final connection = await host.startPlugin(
        pluginId: 'invalid-stream-failure',
        artifactUri: Uri.file('/unused.aot'),
      );
      final errors = <Object>[];
      final terminal = Completer<void>();
      connection
          .stream('events', const {})
          .listen(
            (_) {},
            onError: (Object error) {
              errors.add(error);
              terminal.complete();
            },
          );
      await terminal.future;
      expect(errors.single, isA<PluginConnectionClosed>());
      expect(errors.single, isNot(isA<PluginRemoteFailure>()));
      await host.close().timeout(const Duration(seconds: 2));
      final ProcessResult alive = await Process.run('kill', <String>[
        '-0',
        '$pid',
      ]);
      expect(alive.exitCode, isNot(0));
    });
  }

  for (final owner in <String?>['wrong-owner', null]) {
    test(
      'generic stream error with ${owner == null ? 'missing' : 'wrong'} owner kills host',
      () async {
        final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'error', 'requestId': message['requestId'], ${owner == null ? '' : "'pluginId': '$owner',"} 'error': {'code': 'supplied_failure', 'message': 'must not escape'}}));
      }
    }
  });
  await Completer<void>().future;
}
''');
        addTearDown(fake.dispose);
        final host = await fake.start();
        final int pid = host.processId;
        final connection = await host.startPlugin(
          pluginId: 'owned-stream',
          artifactUri: Uri.file('/unused.aot'),
        );
        final errors = <Object>[];
        final terminal = Completer<void>();
        connection
            .stream('events', const {})
            .listen(
              (_) {},
              onError: (Object error) {
                errors.add(error);
                terminal.complete();
              },
            );
        await terminal.future;
        expect(errors.single, isA<PluginConnectionClosed>());
        expect(errors.single, isNot(isA<PluginRemoteFailure>()));
        await host.close().timeout(const Duration(seconds: 2));
        final ProcessResult alive = await Process.run('kill', <String>[
          '-0',
          '$pid',
        ]);
        expect(alive.exitCode, isNot(0));
      },
    );
  }

  test('pluginFailed with cross-owner request ID kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  int? pluginBStream;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen' && message['pluginId'] == 'plugin-b') {
        pluginBStream = message['requestId'] as int;
      } else if (message['kind'] == 'request' && message['pluginId'] == 'plugin-a') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginFailed', 'pluginId': 'plugin-a', 'requestIds': [pluginBStream], 'error': {'code': 'plugin_failed', 'message': 'A failed'}}));
      }
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final int pid = host.processId;
    final pluginA = await host.startPlugin(
      pluginId: 'plugin-a',
      artifactUri: Uri.file('/unused.aot'),
    );
    final pluginB = await host.startPlugin(
      pluginId: 'plugin-b',
      artifactUri: Uri.file('/unused.aot'),
    );
    final errors = <Object>[];
    final terminal = Completer<void>();
    pluginB
        .stream('events', const {})
        .listen(
          (_) {},
          onError: (Object error) {
            errors.add(error);
            terminal.complete();
          },
        );
    try {
      await pluginA.request('trigger', const {});
    } on PluginConnectionClosed {
      // Expected after the malformed cross-plugin failure frame.
    }
    await terminal.future;
    expect(errors.single, isA<PluginConnectionClosed>());
    expect(errors.single, isNot(isA<PluginRemoteFailure>()));
    await host.close().timeout(const Duration(seconds: 2));
    final ProcessResult alive = await Process.run('kill', <String>[
      '-0',
      '$pid',
    ]);
    expect(alive.exitCode, isNot(0));
  });

  test('unsolicited streamCancelled kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelled', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      }
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final int pid = host.processId;
    final connection = await host.startPlugin(
      pluginId: 'unsolicited-cancel',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const {}),
      emitsError(isA<PluginConnectionClosed>()),
    );
    await host.close().timeout(const Duration(seconds: 2));
    final ProcessResult alive = await Process.run('kill', <String>[
      '-0',
      '$pid',
    ]);
    expect(alive.exitCode, isNot(0));
  });

  test('non-stream response for active stream kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': 'wrong-kind'}));
      }
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final int pid = host.processId;
    final connection = await host.startPlugin(
      pluginId: 'wrong-kind',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const {}),
      emitsError(isA<PluginConnectionClosed>()),
    );
    await host.close().timeout(const Duration(seconds: 2));
    final ProcessResult alive = await Process.run('kill', <String>[
      '-0',
      '$pid',
    ]);
    expect(alive.exitCode, isNot(0));
  });

  test('streamCancelForwarded without request ID kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamCancel') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'pluginId': message['pluginId']}));
      }
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final int pid = host.processId;
    final connection = await host.startPlugin(
      pluginId: 'missing-forward-id',
      artifactUri: Uri.file('/unused.aot'),
    );
    final subscription = connection.stream('events', const {}).listen((_) {});
    await subscription.cancel().timeout(const Duration(seconds: 2));
    expect(host.isClosed, isTrue);
    expect(connection.isClosed, isTrue);
    await host.close().timeout(const Duration(seconds: 2));
    final ProcessResult alive = await Process.run('kill', <String>[
      '-0',
      '$pid',
    ]);
    expect(alive.exitCode, isNot(0));
  });

  for (final kind in <String>['streamDone', 'streamFailure']) {
    test('malformed $kind envelope kills host', () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'streamOpen') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': ${kind == 'streamDone' ? 'backendHostProtocolVersion + 1' : 'backendHostProtocolVersion'}, 'kind': '$kind', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      }
    }
  });
  await Completer<void>().future;
}
''');
      addTearDown(fake.dispose);
      final host = await fake.start();
      final int pid = host.processId;
      final connection = await host.startPlugin(
        pluginId: 'malformed-terminal',
        artifactUri: Uri.file('/unused.aot'),
      );
      await expectLater(
        connection.stream('events', const {}),
        emitsError(isA<PluginConnectionClosed>()),
      );
      await host.close().timeout(const Duration(seconds: 2));
      final ProcessResult alive = await Process.run('kill', <String>[
        '-0',
        '$pid',
      ]);
      expect(alive.exitCode, isNot(0));
    });
  }

  test('malformed generic error for active stream kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion + 1, 'kind': 'error', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'error': {'code': 'bad', 'message': 'bad', 'details': {}}}));
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'malformed-error',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const {}),
      emitsError(isA<PluginConnectionClosed>()),
    );
    await host.close().timeout(const Duration(seconds: 2));
  });

  test('stream frame colliding with live unary request kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'request') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamDone', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'cross-kind',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.request('ping', const {}),
      throwsA(isA<PluginConnectionClosed>()),
    );
    await host.close().timeout(const Duration(seconds: 2));
  });

  test('unsolicited streamCancelForwarded kills host', () async {
    final _FakeHost fake = _FakeHost.create('''
import 'dart:async';
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
Future<void> main() async {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      if (message['kind'] == 'streamOpen') stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
    }
  });
  await Completer<void>().future;
}
''');
    addTearDown(fake.dispose);
    final host = await fake.start();
    final connection = await host.startPlugin(
      pluginId: 'unsolicited-forward',
      artifactUri: Uri.file('/unused.aot'),
    );
    await expectLater(
      connection.stream('events', const {}),
      emitsError(isA<PluginConnectionClosed>()),
    );
    await host.close().timeout(const Duration(seconds: 2));
  });

  test(
    'in-flight plugin stop reserves identity and joins cancellation',
    () async {
      final _FakeHost fake = _FakeHost.create('''
import 'dart:io';
import 'package:plugin_runtime/plugin_runtime.dart';
void main() {
  stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostHello'}));
  final decoder = BackendHostFrameDecoder();
  Map<String, Object?>? pendingStop;
  var gatedStopUsed = false;
  stdin.listen((bytes) {
    for (final message in decoder.add(bytes)) {
      if (message['kind'] == 'startPlugin') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginReady', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
      } else if (message['kind'] == 'stopPlugin') {
        if (message['pluginId'] == 'joining-stop' && !gatedStopUsed) {
          gatedStopUsed = true;
          pendingStop = message;
          stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'diagnostic', 'stage': 'test', 'message': 'stop-started'}));
        } else {
          stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': message['requestId'], 'pluginId': message['pluginId']}));
        }
      } else if (message['kind'] == 'request' && message['method'] == 'release-stop') {
        final stop = pendingStop!;
        pendingStop = null;
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'pluginStopped', 'requestId': stop['requestId'], 'pluginId': stop['pluginId']}));
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': true}));
      } else if (message['kind'] == 'request') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'response', 'requestId': message['requestId'], 'pluginId': message['pluginId'], 'ok': true, 'payload': 'alive'}));
      } else if (message['kind'] == 'shutdownHost') {
        stdout.add(encodeBackendHostFrame({'protocolVersion': backendHostProtocolVersion, 'kind': 'hostStopped', 'requestId': message['requestId']}));
        exit(0);
      }
    }
  });
}
''');
      addTearDown(fake.dispose);
      final stopStarted = Completer<void>();
      final host = await fake.start(
        shutdownTimeout: const Duration(milliseconds: 50),
        onDiagnostic: (message) {
          if (message.contains('stop-started') && !stopStarted.isCompleted) {
            stopStarted.complete();
          }
        },
      );
      final generationA = await host.startPlugin(
        pluginId: 'joining-stop',
        artifactUri: Uri.file('/unused.aot'),
      );
      final release = await host.startPlugin(
        pluginId: 'release',
        artifactUri: Uri.file('/unused.aot'),
      );
      final subscription = generationA
          .stream('events', const {})
          .listen((_) {});
      bool cancellationDone = false;
      final cancelling = subscription.cancel().then(
        (_) => cancellationDone = true,
      );
      final stopping = host.stopPlugin('joining-stop', expected: generationA);
      await stopStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 75));
      expect(cancellationDone, isFalse);
      await expectLater(
        host
            .startPlugin(
              pluginId: 'joining-stop',
              artifactUri: Uri.file('/unused.aot'),
            )
            .timeout(const Duration(seconds: 1)),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('still stopping'),
          ),
        ),
      );
      await release.request('release-stop', const {});
      await Future.wait<void>(<Future<void>>[cancelling, stopping]);
      final generationB = await host.startPlugin(
        pluginId: 'joining-stop',
        artifactUri: Uri.file('/unused.aot'),
      );
      await generationA.close();
      expect(await generationB.request('ping', const {}), 'alive');
      await generationB.close();
      await release.close();
      await host.close();
    },
  );
}

final class _PendingHostDispatcher implements AdeleBackendDispatcher {
  final entered = Completer<void>();
  final result = Completer<Map<String, Object?>>();
  Object? requestId;
  int calls = 0;
  @override
  Future<Map<String, Object?>> dispatch(Map<Object?, Object?> request) {
    calls++;
    requestId = request['requestId'];
    entered.complete();
    return result.future;
  }

  @override
  Future<void> handle(
    Map<Object?, Object?> command,
    void Function(Map<String, Object?>) send,
  ) => throw UnimplementedError();
  @override
  Future<void> close() async {}
}

final class _FakeHost {
  _FakeHost._(this.directory, this.script);

  final Directory directory;
  final File script;

  static _FakeHost create(String source) {
    final Directory directory = Directory(
      '${Directory.current.path}/.dart_tool/test-hosts/${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    final File script = File('${directory.path}/host.dart')
      ..writeAsStringSync(source);
    return _FakeHost._(directory, script);
  }

  Future<PluginBackendHost> start({
    PluginDiagnosticSink? onDiagnostic,
    Duration startupTimeout = const Duration(seconds: 5),
    Duration shutdownTimeout = const Duration(seconds: 2),
  }) {
    return _start(onDiagnostic, startupTimeout, shutdownTimeout);
  }

  Future<PluginBackendHost> _start(
    PluginDiagnosticSink? onDiagnostic,
    Duration startupTimeout,
    Duration shutdownTimeout,
  ) async {
    final File artifact = File('${directory.path}/host.aot');
    final ProcessResult compilation = await Process.run(
      Platform.resolvedExecutable,
      <String>['compile', 'aot-snapshot', script.path, '-o', artifact.path],
      workingDirectory: Directory.current.path,
    );
    if (compilation.exitCode != 0) {
      throw StateError('Fake host compilation failed: ${compilation.stderr}');
    }
    return PluginBackendHost.start(
      dartaotruntimeExecutable:
          '${File(Platform.resolvedExecutable).parent.path}/dartaotruntime',
      hostArtifactPath: artifact.path,
      onDiagnostic: onDiagnostic,
      startupTimeout: startupTimeout,
      shutdownTimeout: shutdownTimeout,
    );
  }

  void dispose() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  }
}
