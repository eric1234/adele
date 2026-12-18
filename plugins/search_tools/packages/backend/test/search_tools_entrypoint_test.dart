import 'dart:async';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:test/test.dart';

import '../bin/search_tools_backend.dart' as entrypoint;

const _discovery = authorizedEnvironmentSingleFileDiscoveryServiceId;
const _content = authorizedEnvironmentSingleContentSearchServiceId;

void main() {
  late _RunningBackend backend;
  setUp(() async {
    backend = await _RunningBackend.start();
    addTearDown(backend.close);
  });

  test(
    'ready advertises one search-only model-tools extension and no capabilities',
    () async {
      expect(
        backend.ready['pluginBackendProtocolVersion'],
        adelePluginBackendProtocolVersion,
      );
      expect(AdeleCapabilityExposure.fromReady(backend.ready), isEmpty);
      expect(backend.ready['extensionExposures'], [
        {
          'extensionPointId': 'dev.adele.extension.model-tools',
          'extensionId': 'dev.adele.plugin.search-tools.model-tools',
          'serviceId': remoteModelToolServiceId,
          'configurationContext': 'configured-default',
          'metadata': {
            'hostServices': [_discovery, _content],
          },
        },
      ]);
      expect(await backend.materialize(available: false), isEmpty);
      final descriptors = await backend.materialize();
      expect(descriptors.map((d) => d['modelAlias']), ['search', 'glob']);
      for (final descriptor in descriptors) {
        expect(descriptor['executionHostServices'], [
          descriptor['modelAlias'] == 'search' ? _content : _discovery,
        ]);
        expect(descriptor.keys.toSet(), {
          'toolId',
          'toolDescription',
          'modelAlias',
          'modelDescription',
          'argumentsSchema',
          'routeId',
          'executionHostServices',
        });
      }
      await backend.shutdown();
    },
  );

  for (final alias in ['search', 'glob']) {
    final content = alias == 'search';
    final pattern = content ? 'needle' : '*.txt';
    final result = {
      if (content)
        'matches': [
          {'path': 'build/file.txt', 'lineNumber': 2, 'snippet': 'needle'},
        ]
      else
        'paths': ['build/file.txt'],
      'coverage': 'complete',
      'limit': 100,
    };

    Future<int> open({int credit = 2, bool root = false}) async {
      final operation = await backend.operation(alias, pattern, root: root);
      backend.execute(operation, credit: credit);
      final request = await backend.next();
      expect(request, {
        'kind': 'hostStreamOpen',
        'requestId': isA<int>(),
        'hostContextKind': 'invocation',
        'hostContext': 'opaque-operation-token',
        'serviceId': content ? _content : _discovery,
        'method': content
            ? authorizedEnvironmentSingleContentSearchServiceSearchAuthorizedContentId
            : authorizedEnvironmentSingleFileDiscoveryServiceDiscoverAuthorizedFilesId,
        'payload': <String, Object?>{},
      });
      final id = request['requestId']! as int;
      await backend.expectCredit(id);
      return id;
    }

    test(
      '$alias requires a single reverse result and clean EOF before terminal delivery',
      () async {
        final id = await open(credit: content ? 2 : 1);
        backend.commands.send({
          'kind': 'hostStreamItem',
          'requestId': id,
          'payload': result,
        });
        await backend.expectCredit(id);
        backend.commands.send({'kind': 'hostStreamDone', 'requestId': id});
        expect(await backend.next(), {
          'kind': 'hostStreamAck',
          'requestId': id,
        });
        final outcome = await backend.terminal();
        expect(outcome['disposition'], 'success');
        expect(outcome['failureKind'], isNull);
        expect(outcome['effectCertainty'], 'knownOccurred');
        final data = outcome['hostData']! as Map;
        expect(data['environmentId'], 'captured-environment');
        expect(data['path'], '~/build');
        expect(data, isNot(contains('limit')));
        expect(data['matches'], [
          {
            'path': '~/build/file.txt',
            if (content) ...{
              'lineNumber': 2,
              'snippet': 'needle',
            } else
              'kind': 'file',
          },
        ]);
        if (!content) {
          backend.commands.send({'kind': 'streamCancel', 'requestId': 7});
        }
        expect(await backend.next(), {
          'kind': content ? 'streamDone' : 'streamCancelled',
          'requestId': 7,
        });
        await backend.shutdown();
      },
    );

    for (final (reason, invalid) in [
      ('limit', {...result, 'limit': 1}),
      (
        'scope',
        {
          ...result,
          if (content)
            'matches': [
              {'path': 'build2/file.txt', 'lineNumber': 2, 'snippet': 'needle'},
            ]
          else
            'paths': ['build2/file.txt'],
        },
      ),
    ]) {
      test('$alias rejects a reverse result for another $reason', () async {
        final id = await open();
        backend.commands.send({
          'kind': 'hostStreamItem',
          'requestId': id,
          'payload': invalid,
        });
        final outcome = await backend.terminal();
        expect(outcome['disposition'], 'failure');
        expect(outcome['failureKind'], 'infrastructure');
        final data = outcome['hostData']! as Map;
        expect(data, isNot(contains('matches')));
        expect(data, isNot(contains('coverage')));
        expect(await backend.next(), {
          'kind': 'hostStreamCancel',
          'requestId': id,
        });
        backend.commands.send({'kind': 'hostStreamCancelled', 'requestId': id});
        expect(await backend.next(), {
          'kind': 'hostStreamAck',
          'requestId': id,
        });
        expect(await backend.next(), {'kind': 'streamDone', 'requestId': 7});
        await backend.shutdown();
      });
    }

    test(
      '$alias cannot publish a provisional item when the reverse stream fails',
      () async {
        final id = await open();
        backend.commands.send({
          'kind': 'hostStreamItem',
          'requestId': id,
          'payload': result,
        });
        await backend.expectCredit(id);
        backend.commands.send({
          'kind': 'hostStreamFailure',
          'requestId': id,
          'error': {
            'code': 'search_traversal_failed',
            'message': 'Traversal failed.',
            'declaredFailureType': environmentFailureTypeId,
            'details': {'scope': 'build'},
          },
        });
        expect(await backend.next(), {
          'kind': 'hostStreamAck',
          'requestId': id,
        });
        final outcome = await backend.terminal();
        expect(outcome['disposition'], 'failure');
        expect(outcome['failureKind'], 'domain');
        expect(outcome['effectCertainty'], 'uncertain');
        final data = outcome['hostData']! as Map;
        expect(data['code'], 'search_traversal_failed');
        expect(data['details'], {'scope': 'build'});
        expect(data, isNot(contains('limit')));
        expect(data, isNot(contains('matches')));
        expect(data, isNot(contains('coverage')));
        expect(await backend.next(), {'kind': 'streamDone', 'requestId': 7});
        await backend.shutdown();
      },
    );

    test(
      'cancelling workspace root $alias directly cancels the idle reverse stream',
      () async {
        final id = await open(root: true);
        // No host-side grant revocation, provider item or EOF to unblock it.
        backend.commands.send({'kind': 'streamCancel', 'requestId': 7});
        expect(await backend.next(), {
          'kind': 'hostStreamCancel',
          'requestId': id,
        });
        backend.commands.send({'kind': 'hostStreamCancelled', 'requestId': id});
        expect(await backend.next(), {
          'kind': 'hostStreamAck',
          'requestId': id,
        });
        expect(await backend.next(), {
          'kind': 'streamCancelled',
          'requestId': 7,
        });
        await backend.shutdown();
      },
    );

    if (content) {
      test(
        'shutdown cancels blocked search before draining execution',
        () async {
          final id = await open();
          await backend.shutdown(pendingSearch: id);
        },
      );
    }
  }

  test(
    'execute protocol and authority errors remain stream failures',
    () async {
      final operation = await backend.operation('search', 'needle');
      for (final token in <String?>[null, '']) {
        backend.execute({...operation, 'hostInvocationContext': token});
        final response = await backend.next();
        expect(response['kind'], 'streamFailure');
        final error = response['error']! as Map;
        expect(error['code'], 'internal_error');
        expect(error.containsKey('declaredFailureType'), isFalse);
      }
      backend.execute({
        ...operation,
        'arguments': {'snapshot': 'bad'},
      });
      final response = await backend.next();
      expect(response['kind'], 'streamFailure');
      expect((response['error']! as Map)['code'], 'invalid_request');
      await backend.shutdown();
    },
  );
}

final class _RunningBackend {
  _RunningBackend(this.isolate, this.responses, this.messages, this.ready)
    : commands = ready['commandPort']! as SendPort;

  final Isolate isolate;
  final ReceivePort responses;
  final StreamIterator<Object?> messages;
  final Map<String, Object?> ready;
  final SendPort commands;

  static Future<_RunningBackend> start() async {
    final bootstrap = ReceivePort();
    final responses = ReceivePort();
    final messages = StreamIterator<Object?>(responses);
    final isolate = await Isolate.spawn(_runBackend, [
      bootstrap.sendPort,
      responses.sendPort,
    ]);
    try {
      final ready = await bootstrap.first.timeout(const Duration(seconds: 5));
      return _RunningBackend(
        isolate,
        responses,
        messages,
        Map<String, Object?>.from(ready! as Map),
      );
    } on Object {
      isolate.kill(priority: Isolate.immediate);
      responses.close();
      await messages.cancel();
      rethrow;
    } finally {
      bootstrap.close();
    }
  }

  Future<Object?> request(String method, Map<String, Object?> payload) async {
    commands.send({
      'kind': 'request',
      'requestId': 1,
      'configurationContext': 'configured-default',
      'serviceId': remoteModelToolServiceId,
      'method': method,
      'payload': payload,
    });
    final response = await next();
    expect(response['kind'], 'response');
    expect(response['ok'], isTrue);
    return response['payload'];
  }

  Future<List<Map<Object?, Object?>>> materialize({
    bool available = true,
  }) async {
    final result = await request(remoteModelToolServiceMaterializeId, {
      'materialization': {
        'sessionId': 'session',
        'environmentId': 'captured-environment',
        'shellProfile': null,
        'searchProfile': available
            ? {
                'profileId': 'opaque:installation',
                'engine': 'fixture',
                'version': '1',
              }
            : null,
      },
    });
    return (result! as List).cast<Map<Object?, Object?>>();
  }

  Future<Map<String, Object?>> operation(
    String alias,
    String pattern, {
    bool root = false,
  }) async {
    final content = alias == 'search';
    final descriptor = (await materialize()).singleWhere(
      (d) => d['modelAlias'] == alias,
    );
    final route = descriptor['routeId'];
    final arguments = await request(
      remoteModelToolServiceValidateAndNormalizeId,
      {
        'routeId': route,
        'proposedArguments': {
          'pattern': pattern,
          if (!root) 'path': '~/./build//.',
        },
      },
    );
    expect(arguments, {
      'snapshot': {
        'pattern': pattern,
        'path': root ? '' : '~/build',
        'includeIgnored': false,
      },
    });
    final operation = {
      'routeId': route,
      'arguments': arguments,
      'sessionId': 'session',
      'runId': 'semantic-run-only',
      'toolInvocationId': 'semantic-tool-invocation-only',
      'environmentId': 'captured-environment',
    };
    final effects =
        await request(remoteModelToolServiceDescribeId, operation) as Map;
    expect(effects, {
      'effects': ['fileRead'],
      'targets': [
        {
          'uri':
              'adele-search:/environment:captured-environment/'
              '${content ? 'content' : 'discovery'}/'
              '${root ? 'workspace/' : 'home/build'}',
          'scope': root ? 'workspace' : 'external',
        },
      ],
      'summary': isNotEmpty,
      'uncertainty': 'none',
    });
    return {...operation, 'hostInvocationContext': 'opaque-operation-token'};
  }

  void execute(Map<String, Object?> payload, {int credit = 2}) {
    commands.send({
      'kind': 'streamOpen',
      'requestId': 7,
      'configurationContext': 'configured-default',
      'serviceId': remoteModelToolServiceId,
      'method': remoteModelToolServiceExecuteId,
      'payload': payload,
    });
    commands.send({'kind': 'streamCredit', 'requestId': 7, 'credit': credit});
  }

  Future<void> expectCredit(int id) async {
    expect(await next(), {
      'kind': 'hostStreamCredit',
      'requestId': id,
      'credit': 1,
    });
  }

  Future<Map<Object?, Object?>> terminal() async {
    final event = await next();
    expect(event['kind'], 'streamItem');
    expect(event['requestId'], 7);
    final payload = event['payload']! as Map;
    expect(payload['kind'], 'terminal');
    expect(payload['progress'], isNull);
    final outcome = payload['outcome']! as Map;
    expect(outcome.containsKey('cause'), isFalse);
    return outcome;
  }

  Future<Map<String, Object?>> next() async {
    expect(
      await messages.moveNext().timeout(const Duration(seconds: 5)),
      isTrue,
    );
    return Map<String, Object?>.from(messages.current! as Map);
  }

  Future<void> shutdown({int? pendingSearch}) async {
    commands.send({
      'kind': 'request',
      'requestId': 99,
      'method': 'shutdown',
      'payload': <String, Object?>{},
    });
    if (pendingSearch != null) {
      expect(await next(), {
        'kind': 'hostStreamCancel',
        'requestId': pendingSearch,
      });
    }
    expect(await next(), {
      'kind': 'response',
      'requestId': 99,
      'ok': true,
      'payload': {'stopping': true},
    });
  }

  Future<void> close() async {
    isolate.kill(priority: Isolate.immediate);
    responses.close();
    await messages.cancel();
  }
}

Future<void> _runBackend(List<SendPort> ports) => entrypoint.main([], {
  'bootstrapPort': ports[0],
  'responsePort': ports[1],
  'defaultConfigurationContext': 'configured-default',
});
