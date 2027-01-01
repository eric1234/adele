import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_tool_authorization.dart';
import 'package:conservative_tool_policy_backend/conservative_tool_policy_backend.dart';
import 'package:test/test.dart';

import '../bin/conservative_tool_policy_backend.dart' as entrypoint;

void main() {
  const backend = ConservativeToolPolicyBackend();
  late _RecordingService service;
  late RemoteToolAuthorizationPolicyServiceDispatcher dispatcher;
  late _Channel channel;
  late RemoteToolAuthorizationPolicyServiceClient client;

  setUp(() {
    service = _RecordingService();
    dispatcher = RemoteToolAuthorizationPolicyServiceDispatcher(service);
    channel = _Channel(dispatcher);
    client = RemoteToolAuthorizationPolicyServiceClient(channel);
  });
  tearDown(() => dispatcher.close());

  Future<void> checkDecision(
    ToolAuthorizationRequest local,
    RemoteToolAuthorizationDecision expected,
  ) async {
    final request = RemoteToolAuthorizationRequest.fromLocal(local);
    expect(
      await backend.evaluate(conservativeToolPolicyRouteId, request),
      expected,
    );
    expect(
      await client.evaluate(conservativeToolPolicyRouteId, request),
      expected,
    );
    expect(channel.response, {
      'kind': 'response',
      'requestId': 1,
      'ok': true,
      'payload': expected.name,
    });
    final received = service.request!.toLocal().effects;
    expect(received.effects, unorderedEquals(local.effects.effects));
    expect(received.uncertainty, local.effects.uncertainty);
    expect(received.summary, local.effects.summary);
    expect(
      received.targets.map((t) => (t.uri, t.scope)),
      local.effects.targets.map((t) => (t.uri, t.scope)),
    );
  }

  const effects = [
    ToolEffect.resourceInspection,
    ToolEffect.fileRead,
    ToolEffect.fileMutation,
    ToolEffect.processExecution,
    ToolEffect.externalServiceInvocation,
  ];
  test('decision matrix covers the complete public effect vocabulary', () {
    expect(effects, ToolEffect.values);
    expect(EffectUncertainty.values, [
      EffectUncertainty.none,
      EffectUncertainty.uncertain,
    ]);
  });

  for (var mask = 0; mask < 1 << effects.length; mask++) {
    for (final uncertainty in EffectUncertainty.values) {
      test('effect subset $mask with ${uncertainty.name}', () async {
        final selected = [
          for (var index = 0; index < effects.length; index++)
            if (mask & (1 << index) != 0) effects[index],
        ];
        final local = _localRequest(
          selected,
          uncertainty,
          targets: [
            for (final effect in selected)
              EffectTarget(
                uri: Uri.parse(_fileUri),
                scope: switch (effect) {
                  ToolEffect.fileRead => FileSystemScope.workspace,
                  ToolEffect.fileMutation => FileSystemScope.external,
                  _ => null,
                },
              ),
          ],
        );
        final expected = switch ((mask, uncertainty)) {
          (1 || 2, EffectUncertainty.none) =>
            RemoteToolAuthorizationDecision.allow,
          (4, EffectUncertainty.none) ||
          (8 || 16, _) => RemoteToolAuthorizationDecision.ask,
          _ => RemoteToolAuthorizationDecision.deny,
        };
        await checkDecision(local, expected);
      });
    }
  }

  test(
    'file opinions use every scope, even for identical URIs and summaries',
    () async {
      const workspace = FileSystemScope.workspace;
      const external = FileSystemScope.external;
      const allow = RemoteToolAuthorizationDecision.allow;
      const ask = RemoteToolAuthorizationDecision.ask;
      const deny = RemoteToolAuthorizationDecision.deny;
      for (final (scopes, readDecision) in [
        ([workspace, workspace], allow),
        ([workspace, external], ask),
        ([external, workspace], ask),
        ([workspace, external, workspace], ask),
        ([external, external], ask),
      ]) {
        for (final (effect, uncertainty, expected) in [
          (ToolEffect.fileRead, EffectUncertainty.none, readDecision),
          (ToolEffect.fileMutation, EffectUncertainty.none, ask),
          (ToolEffect.fileRead, EffectUncertainty.uncertain, deny),
          (ToolEffect.fileMutation, EffectUncertainty.uncertain, deny),
        ]) {
          final local = _localRequest(
            [effect],
            uncertainty,
            targets: [
              for (final scope in scopes)
                EffectTarget(uri: Uri.parse(_fileUri), scope: scope),
            ],
          );
          await checkDecision(local, expected);
        }
      }
    },
  );

  test(
    'generated dispatch and conversion retain exact canonical data',
    () async {
      final local = _localRequest(
        [ToolEffect.fileRead],
        EffectUncertainty.none,
        targets: _workspaceTargets,
      );
      final request = RemoteToolAuthorizationRequest.fromLocal(local);
      expect(
        await client.evaluate(conservativeToolPolicyRouteId, request),
        RemoteToolAuthorizationDecision.allow,
      );
      expect(channel.method, remoteToolAuthorizationPolicyServiceEvaluateId);
      expect(channel.payload, {
        'routeId': 'conservative',
        'request': _wireRequest,
      });
      expect(service.routeId, 'conservative');
      expect(service.request, isNot(same(request)));
      for (final snapshot in [request, service.request!]) {
        final reconstructed = snapshot.toLocal();
        expect(reconstructed.toolId, local.toolId);
        expect(reconstructed.runId, local.runId);
        expect(reconstructed.sessionId, local.sessionId);
        expect(reconstructed.projectId, local.projectId);
        expect(reconstructed.toolInvocationId, local.toolInvocationId);
        expect(reconstructed.canonicalArguments, _arguments);
        final numbers = reconstructed.canonicalArguments['numbers']! as List;
        expect(numbers.take(3), everyElement(isA<int>()));
        expect(numbers.skip(3), everyElement(isA<double>()));
        expect((numbers.last as double).isNegative, isTrue);
        expect(reconstructed.effects.summary, _effects['summary']);
        expect(
          reconstructed.effects.targets.map((t) => (t.uri, t.scope)),
          local.effects.targets.map((t) => (t.uri, t.scope)),
        );
        expect(
          () => snapshot.canonicalArguments.clear(),
          throwsUnsupportedError,
        );
        expect(
          () => (snapshot.canonicalArguments['numbers']! as List).clear(),
          throwsUnsupportedError,
        );
        expect(() => snapshot.effects.clear(), throwsUnsupportedError);
        expect(
          () => reconstructed.effects.effects.clear(),
          throwsUnsupportedError,
        );
      }
    },
  );

  for (final route in ['', 'Conservative', 'conservative ', 'other']) {
    test('unknown route "$route" is a failure, not a decision', () async {
      final request = RemoteToolAuthorizationRequest.fromLocal(
        _localRequest(
          [ToolEffect.fileRead],
          EffectUncertainty.none,
          targets: _workspaceTargets,
        ),
      );
      await expectLater(
        backend.evaluate(route, request),
        throwsA(
          isA<ArgumentError>()
              .having((error) => error.name, 'name', 'routeId')
              .having(
                (error) => error.message,
                'message',
                'Unknown policy route.',
              ),
        ),
      );
      final response = await dispatcher.dispatch(
        _envelope({'routeId': route, 'request': _wireRequest}),
      );
      expect(response['ok'], isFalse);
      expect(response.containsKey('payload'), isFalse);
      expect((response['error']! as Map)['code'], 'internal_error');
      expect(
        (response['error']! as Map)['message'],
        'The backend request failed unexpectedly.',
      );
    });
  }

  test(
    'malformed request shapes and identities fail before evaluation',
    () async {
      for (final payload in <Object?>[
        null,
        [],
        {},
        {'request': _wireRequest},
        {'routeId': 'conservative'},
        {'routeId': 1, 'request': _wireRequest},
        {'routeId': 'conservative', 'request': null},
        {
          'routeId': 'conservative',
          'request': _wireRequest,
          'hostInvocationContext': 'forged',
        },
        for (final key in _wireRequest.keys)
          {
            'routeId': 'conservative',
            'request': {..._wireRequest}..remove(key),
          },
        for (final key in _wireRequest.keys)
          {
            'routeId': 'conservative',
            'request': {..._wireRequest, key: 1},
          },
        for (final key in [
          'toolId',
          'runId',
          'sessionId',
          'projectId',
          'toolInvocationId',
        ])
          {
            'routeId': 'conservative',
            'request': {..._wireRequest, key: ' \t'},
          },
        {
          'routeId': 'conservative',
          'request': {..._wireRequest, 'authority': 'forged'},
        },
        for (final value in [Object(), double.nan, double.infinity])
          {
            'routeId': 'conservative',
            'request': {
              ..._wireRequest,
              'canonicalArguments': {'invalid': value},
            },
          },
      ]) {
        final response = await dispatcher.dispatch(_envelope(payload));
        expect(response['ok'], isFalse, reason: '$payload');
        expect((response['error']! as Map)['code'], 'invalid_request');
        expect(response.containsKey('payload'), isFalse);
      }
      expect(service.calls, 0);
    },
  );

  test(
    'shared effect validation rejects malformed effects, not Deny',
    () async {
      for (final effects in <Map<String, Object?>>[
        for (final key in _effects.keys) {..._effects}..remove(key),
        {..._effects, 'extra': true},
        {..._effects, 'effects': 'fileRead'},
        {
          ..._effects,
          'effects': ['fileRead', 'fileRead'],
        },
        for (final effect in <Object?>['unknown', 'FileRead', null, 1])
          {
            ..._effects,
            'effects': [effect],
          },
        {..._effects, 'targets': []},
        for (final target in <Object?>[
          _fileUri,
          {'uri': _fileUri},
          {'uri': _fileUri, 'scope': 'workspace', 'extra': true},
          for (final scope in <Object?>[null, 'unknown', 'Workspace', 1])
            {'uri': _fileUri, 'scope': scope},
          for (final uri in <Object?>['relative/path', '', 'http://[', null, 1])
            {'uri': uri, 'scope': 'workspace'},
        ])
          {
            ..._effects,
            'targets': [
              {'uri': _fileUri, 'scope': 'workspace'},
              target,
            ],
          },
        {
          ..._effects,
          'effects': ['resourceInspection'],
        },
        {
          ..._effects,
          'effects': ['processExecution'],
        },
        {
          ..._effects,
          'effects': ['externalServiceInvocation'],
        },
        {..._effects, 'summary': ' \n'},
        {..._effects, 'summary': null},
        for (final value in <Object?>['unknown', 'None', null, 1])
          {..._effects, 'uncertainty': value},
      ]) {
        final response = await dispatcher.dispatch(
          _envelope({
            'routeId': 'conservative',
            'request': {..._wireRequest, 'effects': effects},
          }),
        );
        expect(response['ok'], isFalse, reason: '$effects');
        expect((response['error']! as Map)['code'], 'invalid_request');
        expect(response.containsKey('payload'), isFalse);
      }
      expect(service.calls, 0);
    },
  );

  test(
    'enabled entrypoint is ready with one extension and no host services',
    () async {
      final running = await _RunningBackend.start();
      addTearDown(running.close);
      expect(running.ready, {
        'kind': 'ready',
        'commandPort': isA<SendPort>(),
        'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
        'extensionExposures': [
          {
            'extensionPointId': toolAuthorizationPolicies.value,
            'extensionId':
                'dev.adele.plugin.conservative-tool-policy.authorization',
            'serviceId': remoteToolAuthorizationPolicyServiceId,
            'configurationContext': 'configured-default',
            'metadata': {'routeId': 'conservative'},
          },
        ],
      });
      expect(AdeleCapabilityExposure.fromReady(running.ready), isEmpty);
      expect(AdeleExtensionExposure.fromReady(running.ready), hasLength(1));

      for (final (effect, scope, uncertainty, decision) in [
        ('fileRead', 'workspace', 'none', 'allow'),
        ('fileRead', 'external', 'none', 'ask'),
        ('fileMutation', 'workspace', 'none', 'ask'),
        ('processExecution', null, 'uncertain', 'ask'),
        ('fileMutation', 'external', 'uncertain', 'deny'),
      ]) {
        final response = await running.request({
          'payload': {
            'routeId': 'conservative',
            'request': {
              ..._wireRequest,
              'effects': {
                ..._effects,
                'effects': [effect],
                'targets': [
                  {'uri': _fileUri, 'scope': scope},
                ],
                'uncertainty': uncertainty,
              },
            },
          },
        });
        // The first event must be the result, never a reverse host request.
        expect(response, {
          'kind': 'response',
          'requestId': 1,
          'ok': true,
          'payload': decision,
        });
      }
      await running.shutdown();
    },
  );

  test(
    'disabled entrypoint is ready without an exposure or callable policy',
    () async {
      final running = await _RunningBackend.start(enabled: false);
      addTearDown(running.close);
      expect(running.ready, {
        'kind': 'ready',
        'commandPort': isA<SendPort>(),
        'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
        'extensionExposures': <Object?>[],
      });
      expect(AdeleExtensionExposure.fromReady(running.ready), isEmpty);
      expect(AdeleCapabilityExposure.fromReady(running.ready), isEmpty);
      final response = await running.request();
      expect(response['ok'], isFalse);
      expect(
        (response['error']! as Map)['code'],
        'configuration_context_unavailable',
      );
      await running.shutdown();
    },
  );

  for (final (label, bootstrap, failure) in [
    ('missing settings map', <String, Object?>{}, throwsFormatException),
    ('non-map settings', {'settings': <Object?>[]}, throwsFormatException),
    ('missing setting', {'settings': <String, Object?>{}}, throwsStateError),
    for (final value in [1, 'true', 'false', null])
      (
        'non-boolean $value',
        {
          'settings': {conservativeToolPolicyEnabledSettingId: value},
        },
        value == null ? throwsFormatException : throwsStateError,
      ),
  ]) {
    test('entrypoint fails startup with $label', () async {
      final port = ReceivePort();
      addTearDown(port.close);
      await expectLater(
        entrypoint
            .main([], {
              'bootstrapPort': port.sendPort,
              'responsePort': port.sendPort,
              'defaultConfigurationContext': 'configured-default',
              ...bootstrap,
            })
            .timeout(const Duration(seconds: 5)),
        failure,
      );
    });
  }

  test(
    'entrypoint rejects wrong routing and malformed calls explicitly',
    () async {
      final running = await _RunningBackend.start();
      addTearDown(running.close);
      for (final (override, code) in <(Map<String, Object?>, String)>[
        ({'configurationContext': null}, 'invalid_configuration_context'),
        (
          {'configurationContext': 'other'},
          'configuration_context_unavailable',
        ),
        ({'serviceId': 'other'}, 'service_unavailable'),
        (
          {'hostInvocationContext': 'forged'},
          'host_invocation_context_unsupported',
        ),
        (
          {
            'payload': {'routeId': 'other', 'request': _wireRequest},
          },
          'internal_error',
        ),
        (
          {
            'payload': {'routeId': 'conservative'},
          },
          'invalid_request',
        ),
      ]) {
        final response = await running.request(override);
        expect(response['kind'], 'response');
        expect(response['requestId'], 1);
        expect(response['ok'], isFalse);
        expect((response['error']! as Map)['code'], code);
        expect(response.containsKey('payload'), isFalse);
      }
      expect((await running.request())['payload'], 'allow');
      await running.shutdown();
    },
  );
}

const _arguments = <String, Object?>{
  'structured': {
    'values': [
      null,
      true,
      false,
      ' exact\r\ntext ',
      {'path': 'lib/a b.dart'},
    ],
  },
  'numbers': [
    9007199254740993,
    9223372036854775807,
    -9223372036854775808,
    1.0,
    1.25,
    -0.0,
  ],
};

const _resourceUri = 'environment://captured/lib/a%20b.dart?rev=1#part';
const _fileUri = 'file:///workspace/lib';
final _workspaceTargets = [
  for (final uri in [_resourceUri, _fileUri, _fileUri])
    EffectTarget(uri: Uri.parse(uri), scope: FileSystemScope.workspace),
];

const _effects = <String, Object?>{
  'effects': ['fileRead'],
  'targets': [
    {'uri': _resourceUri, 'scope': 'workspace'},
    {'uri': _fileUri, 'scope': 'workspace'},
    {'uri': _fileUri, 'scope': 'workspace'},
  ],
  'summary': '  Exact effect summary\n',
  'uncertainty': 'none',
};

const _wireRequest = <String, Object?>{
  'toolId': ' exact tool ID ',
  'canonicalArguments': _arguments,
  'effects': _effects,
  'runId': 'run:captured/1',
  'sessionId': 'session:captured/2',
  'projectId': 'project:captured/3',
  'toolInvocationId': 'tool-invocation:captured/4',
};

ToolAuthorizationRequest _localRequest(
  Iterable<ToolEffect> effects,
  EffectUncertainty uncertainty, {
  required Iterable<EffectTarget> targets,
}) => ToolAuthorizationRequest(
  toolId: ToolId(' exact tool ID '),
  canonicalArguments: _arguments,
  effects: EffectDescription(
    effects: effects,
    targets: targets,
    summary: '  Exact effect summary\n',
    uncertainty: uncertainty,
  ),
  runId: RunId('run:captured/1'),
  sessionId: SessionId('session:captured/2'),
  projectId: ProjectId('project:captured/3'),
  toolInvocationId: ToolInvocationId('tool-invocation:captured/4'),
);

Map<String, Object?> _envelope(Object? payload) => {
  'kind': 'request',
  'requestId': 1,
  'method': remoteToolAuthorizationPolicyServiceEvaluateId,
  'payload': payload,
};

final class _RecordingService implements RemoteToolAuthorizationPolicyService {
  int calls = 0;
  String? routeId;
  RemoteToolAuthorizationRequest? request;

  @override
  Future<RemoteToolAuthorizationDecision> evaluate(
    String routeId,
    RemoteToolAuthorizationRequest request,
  ) {
    calls++;
    this.routeId = routeId;
    this.request = request;
    return const ConservativeToolPolicyBackend().evaluate(routeId, request);
  }
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);

  final AdeleBackendDispatcher dispatcher;
  String? method;
  Map<String, Object?>? payload;
  Map<String, Object?>? response;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    this.method = method;
    this.payload = payload;
    final wire =
        jsonDecode(jsonEncode({..._envelope(payload), 'method': method}))
            as Map<String, Object?>;
    final response =
        jsonDecode(jsonEncode(await dispatcher.dispatch(wire)))
            as Map<String, Object?>;
    this.response = response;
    expect(response['ok'], isTrue);
    return response['payload'];
  }
}

final class _RunningBackend {
  _RunningBackend(this.isolate, this.responses, this.messages, this.ready)
    : commands = ready['commandPort']! as SendPort;

  final Isolate isolate;
  final ReceivePort responses;
  final StreamIterator<Object?> messages;
  final Map<String, Object?> ready;
  final SendPort commands;

  static Future<_RunningBackend> start({bool enabled = true}) async {
    final bootstrap = ReceivePort();
    final responses = ReceivePort();
    final messages = StreamIterator<Object?>(responses);
    final isolate = await Isolate.spawn(_runBackend, <String, Object?>{
      'bootstrapPort': bootstrap.sendPort,
      'responsePort': responses.sendPort,
      'defaultConfigurationContext': 'configured-default',
      'settings': {conservativeToolPolicyEnabledSettingId: enabled},
    });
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

  Future<Map<String, Object?>> request([
    Map<String, Object?> overrides = const {},
  ]) {
    commands.send({
      ..._envelope({'routeId': 'conservative', 'request': _wireRequest}),
      'configurationContext': 'configured-default',
      'serviceId': remoteToolAuthorizationPolicyServiceId,
      ...overrides,
    });
    return next();
  }

  Future<Map<String, Object?>> next() async {
    expect(
      await messages.moveNext().timeout(const Duration(seconds: 5)),
      isTrue,
    );
    return Map<String, Object?>.from(messages.current! as Map);
  }

  Future<void> shutdown() async {
    commands.send({
      'kind': 'request',
      'requestId': 99,
      'method': 'shutdown',
      'payload': <String, Object?>{},
    });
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

Future<void> _runBackend(Map<String, Object?> bootstrap) =>
    entrypoint.main([], bootstrap);
