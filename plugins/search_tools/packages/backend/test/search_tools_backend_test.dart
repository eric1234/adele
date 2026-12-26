import 'dart:convert';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:search_tools_backend/search_tools_backend.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:test/test.dart';

void main() {
  final profile = EnvironmentSearchProfile(
    profileId: 'install:one',
    engine: 'fixture',
    version: '1.2+3',
  );
  late SearchToolsBackend backend;
  late RemoteModelToolServiceDispatcher forward;
  late _Channel channel;
  late RemoteModelToolServiceClient client;
  setUp(() {
    final requests = <Map<String, Object?>>[];
    final host = AdeleHostRequestMultiplexer(send: requests.add);
    backend = SearchToolsBackend(host);
    forward = RemoteModelToolServiceDispatcher(backend);
    channel = _Channel(forward);
    client = RemoteModelToolServiceClient(channel);
    addTearDown(() async {
      host.close();
      await forward.close();
      expect(requests, isEmpty);
    });
  });

  Future<List<RemoteToolDescriptor>> materialize(
    EnvironmentSearchProfile? observed,
  ) => client.materialize(
    RemoteModelToolMaterialization(
      sessionId: 'session',
      environmentId: 'environment',
      shellProfile: null,
      searchProfile: observed == null
          ? null
          : RemoteEnvironmentSearchProfile.fromLocal(observed),
    ),
  );

  test(
    'only a profile publishes both descriptors, each with its own single search',
    () async {
      expect(await materialize(null), isEmpty);
      final descriptors = await materialize(profile);
      expect(descriptors.map((d) => d.modelAlias), ['search', 'glob']);
      expect(descriptors.map((d) => d.toolId), [
        'dev.adele.plugin.search-tools.search',
        'dev.adele.plugin.search-tools.glob',
      ]);
      final local = [
        SearchExecutable.unbound(profile).registration,
        GlobExecutable.unbound(profile).registration,
      ];
      for (final (i, descriptor) in descriptors.indexed) {
        expect(descriptor.toolId, local[i].definition.id.value);
        expect(descriptor.toolDescription, local[i].definition.description);
        expect(
          descriptor.modelDescription,
          local[i].modelDefinition.description,
        );
        expect(
          descriptor.argumentsSchema,
          local[i].modelDefinition.argumentsSchema,
        );
        expect(descriptor.executionHostServices, [
          descriptor.modelAlias == 'search'
              ? authorizedEnvironmentSingleContentSearchServiceId
              : authorizedEnvironmentSingleFileDiscoveryServiceId,
        ]);
      }
      expect(await materialize(null), isEmpty);
      final other = await materialize(
        EnvironmentSearchProfile(
          profileId: 'install:two',
          engine: profile.engine,
          version: profile.version,
        ),
      );
      expect(
        [...descriptors, ...other].map((d) => d.routeId).toSet(),
        hasLength(4),
      );
    },
  );

  test('only semantic rejection uses the declared argument failure', () async {
    final descriptors = await materialize(profile);
    for (final descriptor in descriptors) {
      final route = descriptor.routeId;
      for (final proposed in <Map<String, Object?>>[
        {'pattern': 1},
        {'pattern': 'needle', 'includeIgnored': null},
        {'pattern': 'needle', 'expectedProfileId': 'install:two'},
        {'pattern': 'needle', 'path': '/src/../outside'},
        {'pattern': 'needle', 'path': null},
        {'pattern': 'needle', 'path': '~/${'x' * 4097}'},
        {'pattern': 'needle', 'path': 'a\u0000b'},
        for (final limit in [0, 101, 1.0])
          {'pattern': 'needle', 'limit': limit},
        for (final radius in [
          null,
          0.0,
          -1,
          6,
          if (descriptor.modelAlias == 'glob') 0,
        ])
          {'pattern': 'needle', 'context': radius},
      ]) {
        await expectLater(
          client.validateAndNormalize(route, proposed),
          throwsA(
            isA<RemoteToolArgumentValidationFailure>().having(
              (error) => error.code,
              'code',
              'invalid_arguments',
            ),
          ),
        );
        expect(channel.response!['error'], {
          'code': 'invalid_arguments',
          'message': isNotEmpty,
          'details': <String, Object?>{},
          'declaredFailureType': remoteToolArgumentValidationFailureTypeId,
        });
      }
      final content = descriptor.toolId == searchToolId.value;
      final arguments = await client.validateAndNormalize(route, {
        'pattern': ' [ ',
        'path': './~/src//./',
      });
      expect(arguments.snapshot, {
        'pattern': ' [ ',
        'path': './~/src',
        'includeIgnored': false,
      });
      final effects = await client.describe(
        route,
        arguments,
        'session',
        'run',
        'invocation',
        'captured',
      );
      expect(effects.effects, [RemoteToolEffect.fileRead]);
      expect(effects.uncertainty, RemoteEffectUncertainty.none);
      expect(effects.targets.single.scope, 'workspace');
      expect(
        effects.targets.single.uri.toString(),
        'adele-search:/environment:captured/${content ? 'content' : 'discovery'}/workspace/~/src',
      );
    }
    for (final payload in <Map<String, Object?>>[
      {'routeId': descriptors.first.routeId, 'proposedArguments': 'not a map'},
      {
        'routeId': descriptors.first.routeId,
        'proposedArguments': {},
        'hostInvocationContext': 'forbidden',
      },
      {'proposedArguments': {}},
    ]) {
      final response = await forward.dispatch({
        'kind': 'request',
        'requestId': 42,
        'method': remoteModelToolServiceValidateAndNormalizeId,
        'payload': payload,
      });
      final error = response['error']! as Map;
      expect(error['code'], 'invalid_request');
      expect(error.containsKey('declaredFailureType'), isFalse);
    }
  });

  test(
    'unknown, malformed and noncanonical routes fail all operations before a grant is used',
    () async {
      for (final descriptor in await materialize(profile)) {
        final valid = descriptor.routeId;
        final arguments = await client.validateAndNormalize(valid, {
          'pattern': 'needle',
        });
        final prefix = '${descriptor.toolId}/search-v1:';
        String routeFor(String json) =>
            '$prefix${base64Url.encode(utf8.encode(json))}';
        for (final route in [
          '',
          descriptor.modelAlias,
          descriptor.toolId,
          valid.replaceFirst(descriptor.toolId, 'unknown'),
          '$prefix%',
          '$valid${'a' * 1024}',
          routeFor('bad json'),
          routeFor('["install:one","fixture"]'),
          routeFor('["install:one","fixture",1]'),
          routeFor('["bad id","fixture","1.2+3"]'),
          // Same observation, alternate JSON encoding.
          routeFor('["install:one", "fixture","1.2+3"]'),
        ]) {
          final rejected = throwsA(
            isA<AdeleRemoteFailure>()
                .having((error) => error.declaredFailureType, 'type', isNull)
                .having((error) => error.code, 'code', 'internal_error'),
          );
          await expectLater(
            client.validateAndNormalize(route, {}),
            rejected,
            reason: route,
          );
          await expectLater(
            client.describe(
              route,
              arguments,
              'session',
              'run',
              'invocation',
              'environment',
            ),
            rejected,
          );
          await expectLater(
            backend.execute(
              route,
              arguments,
              'session',
              'run',
              'invocation',
              'environment',
              'token',
            ),
            emitsError(isFormatException),
          );
        }
      }
    },
  );

  test(
    'a valid route does not supply an Environment or operation token',
    () async {
      for (final descriptor in await materialize(profile)) {
        final route = descriptor.routeId;
        final arguments = await client.validateAndNormalize(route, {
          'pattern': 'needle',
        });
        for (final environmentId in <String?>[null, '', ' leading']) {
          await expectLater(
            client.describe(
              route,
              arguments,
              'session',
              'run',
              'invocation',
              environmentId,
            ),
            throwsA(isA<AdeleRemoteFailure>()),
          );
          await expectLater(
            backend.execute(
              route,
              arguments,
              'session',
              'run',
              'invocation',
              environmentId,
              'token',
            ),
            emitsError(isNot(isA<RemoteToolArgumentValidationFailure>())),
          );
        }
        for (final token in <String?>[null, '']) {
          await expectLater(
            backend.execute(
              route,
              arguments,
              'session',
              'run',
              'invocation',
              'environment',
              token,
            ),
            emitsError(isNot(isA<RemoteToolArgumentValidationFailure>())),
          );
        }
      }
    },
  );
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  Map<String, Object?>? response;
  int requestId = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    final response = await dispatcher.dispatch({
      'kind': 'request',
      'requestId': requestId++,
      'method': method,
      'payload': payload,
    });
    this.response = response;
    if (response['ok'] != true) throw _RemoteFailure(response['error']! as Map);
    return response['payload'];
  }
}

final class _RemoteFailure implements AdeleRemoteFailure {
  const _RemoteFailure(this.error);
  final Map<Object?, Object?> error;

  @override
  String? get declaredFailureType => error['declaredFailureType'] as String?;
  @override
  String get code => error['code']! as String;
  @override
  String get message => error['message']! as String;
  @override
  Map<String, Object?> get details =>
      Map<String, Object?>.from(error['details']! as Map);
}
