import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:adele_product/adele_product.dart' show EnvironmentId;
import 'package:search_tools_plugin/workspace_glob.dart';

const _countServices = [authorizedEnvironmentProcessServiceId];
const _programServices = [authorizedEnvironmentSystemProgramServiceId];
const _globServices = [
  ..._programServices,
  authorizedEnvironmentPathInspectionServiceId,
];
final _version = EnvironmentSystemProgramRequest(
  program: 'rg',
  arguments: const ['--no-config', '--version'],
);

Future<void> main(List<String> arguments, Object? bootstrapMessage) async {
  final bootstrap = bootstrapMessage! as Map;
  final responses = bootstrap['responsePort'] as SendPort;
  final configuration = bootstrap['defaultConfigurationContext'] as String;
  final options = Map<String, Object?>.from(jsonDecode(arguments[1]) as Map);
  final probe = _Probe(responses, options);
  final router = AdeleConfigurationContextRouter.single(
    configurationContext: configuration,
    serviceId: remoteModelToolServiceId,
    dispatcher: RemoteModelToolServiceDispatcher(
      probe,
      concurrent: probe.program,
    ),
  );
  final commands = ReceivePort();
  (bootstrap['bootstrapPort'] as SendPort).send({
    'kind': 'ready',
    'commandPort': commands.sendPort,
    'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
    'extensionExposures': [
      AdeleExtensionExposure(
        extensionPointId: modelToolContributions.value,
        extensionId: arguments.first,
        serviceId: options['serviceId'] as String? ?? remoteModelToolServiceId,
        configurationContext: configuration,
        metadata: probe.program
            ? {
                'hostServices': probe.workspaceGlob
                    ? _globServices
                    : _programServices,
              }
            : probe.countFile
            ? const {'hostServices': _countServices}
            : options.containsKey('metadata')
            ? Map<String, Object?>.from(options['metadata'] as Map)
            : {
                'hostServices': [
                  if (options['read'] != false)
                    authorizedEnvironmentReadServiceId,
                  if (options['external'] == true)
                    authorizedEnvironmentExternalFileReadServiceId,
                  if (options['mutation'] == true)
                    authorizedEnvironmentMutationServiceId,
                  if (options['shell'] == true)
                    authorizedEnvironmentShellServiceId,
                  if (options['search'] == true)
                    authorizedEnvironmentSearchServiceId,
                ],
              },
      ).toMap(),
    ],
  });
  try {
    await for (final Object? message in commands) {
      if (message is! Map) continue;
      if (probe.hostRequests.handleResponse(message)) continue;
      if (message['kind'] == 'request' && message['method'] == 'shutdown') {
        probe.close();
        await router.close();
        responses.send({
          'kind': 'response',
          'requestId': message['requestId'],
          'ok': true,
          'payload': {'stopping': true},
        });
        break;
      }
      // Independent controls remain callable while a generated operation is held.
      if (message['kind'] == 'request' && message['serviceId'] == 'probe') {
        if (message['method'] == 'terminate') Isolate.exit();
        unawaited(probe.control(message));
        continue;
      }
      if (message['kind'] == 'streamCancel' &&
          options['cancellableHold'] == true) {
        for (final operation in [
          'execute',
          'paused',
          'cancel',
          'searched',
          'done',
        ]) {
          final hold = probe.releases[operation];
          if (hold != null && !hold.isCompleted) hold.complete();
        }
      }
      unawaited(
        router.handle(message, (response) {
          // Corrupt only generated payloads, preserving the real transport envelope.
          // Stream credits omit the method; execute is this probe's sole stream.
          final operation = response['kind'] == 'streamItem'
              ? 'execute'
              : switch (message['method']) {
                  remoteModelToolServiceMaterializeId => 'materialize',
                  remoteModelToolServiceValidateAndNormalizeId => 'validate',
                  remoteModelToolServiceDescribeId => 'describe',
                  remoteModelToolServiceExecuteId => 'execute',
                  _ => null,
                };
          if (operation == 'materialize' && response['ok'] == true) {
            if (options.containsKey('wireServices') ||
                options['omitExecutionServices'] == true) {
              response['payload'] = [
                for (final descriptor in response['payload']! as List)
                  {
                    for (final entry in (descriptor as Map).entries)
                      if (entry.key != 'executionHostServices')
                        entry.key: entry.value,
                    if (options['omitExecutionServices'] != true)
                      'executionHostServices': options['wireServices'],
                  },
              ];
            }
          }
          if (operation != null &&
              operation == probe.malformed &&
              (response['ok'] == true || response['kind'] == 'streamItem')) {
            final payload = response['payload'];
            response['payload'] = switch (operation) {
              'materialize' => [
                {
                  ...Map<String, Object?>.from((payload! as List).first as Map),
                  'routeId': '',
                },
              ],
              'validate' => {'snapshot': <Object?>[]},
              'describe' => {
                ...Map<String, Object?>.from(payload! as Map),
                'uncertainty': 'invented',
              },
              _ => {
                ...Map<String, Object?>.from(payload! as Map),
                'kind': 'terminal',
              },
            };
          }
          responses.send(response);
        }),
      );
    }
  } finally {
    probe.close();
    commands.close();
    await router.close();
  }
}

final class _Probe implements RemoteModelToolService {
  _Probe(this.responses, this.options);

  final SendPort responses;
  final Map<String, Object?> options;
  final records = <Map<String, Object?>>[];
  late final hostRequests = AdeleHostRequestMultiplexer(
    send: (message) {
      if (workspaceGlob && message['method'] != null) {
        records.add({
          'service': message['serviceId'],
          'method': message['method'],
        });
      }
      responses.send(message);
    },
  );
  final ready = <String, Completer<void>>{};
  final releases = <String, Completer<void>>{};
  final routes = <String, List<String>>{};
  final singleSearches =
      <String, (ToolSearchOperation, EnvironmentSearchProfile)>{};
  int nextMaterialization = 0;
  String? malformed;
  String? lastExecutionToken;
  Stream<Object>? delayedSearch;
  AuthorizedEnvironmentProcessServiceClient? retainedProcess;
  AuthorizedEnvironmentSystemProgramServiceClient? retainedProgram;
  EnvironmentSystemProgramExecutionRequest? retainedLaunch;

  bool get countFile => options['countFile'] == true;
  bool get workspaceGlob => options['workspaceGlob'] == true;
  bool get program => workspaceGlob || options['systemProgram'] == true;

  bool singleFile(String routeId) =>
      routes[routeId]!.contains(authorizedEnvironmentExternalFileReadServiceId);

  Future<Map<String, Object?>> call(
    String token, {
    String service = authorizedEnvironmentReadServiceId,
    String method = authorizedEnvironmentReadServiceReadFileId,
    Map<String, Object?> payload = const {'relativePath': 'probe.txt'},
  }) async {
    try {
      final result = await hostRequests
          .bind(hostInvocationContext: token, serviceId: service)
          .request(method, payload);
      return {'ok': true, 'payload': result};
    } on AdeleRemoteFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code, 'message': error.message},
      };
    }
  }

  Future<void> control(Map<Object?, Object?> request) async {
    final payload = Map<String, Object?>.from(request['payload'] as Map);
    final Object? result = switch (request['method']) {
      'records' => records,
      'ready' =>
        await (ready[payload['operation']! as String] ??= Completer<void>())
            .future
            .then((_) => true),
      'release' => (() {
        final release = releases[payload['operation']! as String] ??=
            Completer<void>();
        if (!release.isCompleted) release.complete();
        return true;
      })(),
      'malform' => (() {
        malformed = payload['operation'] as String?;
        return true;
      })(),
      'replay' => await call(
        payload['token'] as String? ?? 'invented-pre-policy',
        service:
            payload['service'] as String? ?? authorizedEnvironmentReadServiceId,
        method:
            payload['method'] as String? ??
            authorizedEnvironmentReadServiceReadFileId,
        payload: payload.containsKey('payload')
            ? Map<String, Object?>.from(payload['payload'] as Map)
            : const {'relativePath': 'probe.txt'},
      ),
      'shellReplay' => await shellReplay(payload),
      'processReplay' => await processReplay(payload),
      'programReplay' => await programReplay(payload),
      'inspectionReplay' => await inspectionReplay(payload),
      'searchReplay' => await searchReplay(payload),
      'listenLate' => await listenLate(),
      _ => throw StateError('Unknown probe command ${request['method']}'),
    };
    responses.send({
      'kind': 'response',
      'requestId': request['requestId'],
      'ok': true,
      // Contract snapshots may contain views that spawnUri ports cannot send.
      'payload': jsonDecode(jsonEncode(result)),
    });
  }

  Future<String> listenLate() async {
    try {
      await delayedSearch!.single;
      return 'unexpected success';
    } on AdeleRemoteFailure catch (error) {
      return error.code;
    }
  }

  AuthorizedEnvironmentPathInspectionServiceClient inspectionClient(
    String token,
  ) => AuthorizedEnvironmentPathInspectionServiceClient(
    hostRequests.bind(
      hostInvocationContext: token,
      serviceId: authorizedEnvironmentPathInspectionServiceId,
    ),
  );

  Future<String> inspectionReplay(Map<String, Object?> payload) async {
    final request = EnvironmentPathInspectionRequest(
      origin: EnvironmentFileOrigin.values.byName(
        payload['origin'] as String? ?? 'workspace',
      ),
      paths: const ['~/literal', ''],
      excludedComponent: 'private',
    );
    try {
      final client = inspectionClient(
        payload['token'] as String? ?? 'invented-pre-policy',
      );
      await client.inspectPaths(request);
      return 'inspected';
    } on AdeleRemoteFailure catch (error) {
      return error.code;
    } on EnvironmentFailure catch (error) {
      return error.code;
    }
  }

  AuthorizedEnvironmentSystemProgramServiceClient programClient(String token) =>
      AuthorizedEnvironmentSystemProgramServiceClient(
        hostRequests.bind(
          hostInvocationContext: token,
          serviceId: authorizedEnvironmentSystemProgramServiceId,
        ),
      );

  Future<String> programReplay(Map<String, Object?> payload) async {
    final client = payload['token'] is String
        ? programClient(payload['token'] as String)
        : retainedProgram!;
    try {
      if (payload['handle'] case final String handle) {
        return (await client.stopSystemProgram(handle)).name;
      }
      if (payload['launch'] == true) {
        await client.streamSystemProgram(retainedLaunch!).drain<void>();
      } else {
        await client.observeSystemProgram(_version);
      }
      return 'unexpected success';
    } on AdeleRemoteFailure catch (error) {
      return error.code;
    } on EnvironmentFailure catch (error) {
      return error.code;
    }
  }

  AuthorizedEnvironmentProcessServiceClient processClient(String token) =>
      AuthorizedEnvironmentProcessServiceClient(
        hostRequests.bind(
          hostInvocationContext: token,
          serviceId: authorizedEnvironmentProcessServiceId,
        ),
      );

  Future<Map<String, Object?>> processReplay(
    Map<String, Object?> payload,
  ) async {
    final client = payload.containsKey('token')
        ? processClient(payload['token'] as String? ?? 'invented-pre-policy')
        : retainedProcess!;
    try {
      await client.runForegroundProcess(_countRequest('lines')).drain<void>();
      return {'ok': true};
    } on AdeleRemoteFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code},
      };
    } on EnvironmentFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code},
      };
    }
  }

  Future<Map<String, Object?>> searchReplay(
    Map<String, Object?> payload,
  ) async {
    final channel = hostRequests.bind(
      hostInvocationContext:
          payload['token'] as String? ?? 'invented-pre-policy',
      serviceId:
          payload['service'] as String? ?? authorizedEnvironmentSearchServiceId,
    );
    try {
      await channel
          .stream(
            payload['method'] as String? ??
                authorizedEnvironmentSearchServiceDiscoverFilesId,
            payload['payload'] as Map<String, Object?>? ??
                {
                  'expectedProfileId': 'first',
                  'pattern': '*.dart',
                  'includeIgnored': false,
                  'limit': environmentFileDiscoveryLimit,
                  ...?payload['extra'] as Map<String, Object?>?,
                },
          )
          .single;
      return {'ok': true};
    } on AdeleRemoteFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code},
      };
    }
  }

  Future<Map<String, Object?>> shellReplay(Map<String, Object?> payload) async {
    try {
      await AuthorizedEnvironmentShellServiceClient(
            hostRequests.bind(
              hostInvocationContext:
                  payload['token'] as String? ?? 'invented-pre-policy',
              serviceId:
                  payload['service'] as String? ??
                  authorizedEnvironmentShellServiceId,
            ),
          )
          .runShellCommand(
            EnvironmentShellCommandRequest(
              command: 'probe',
              expectedProfileId:
                  payload['profileId'] as String? ?? 'profile:one',
              relativeWorkingDirectory: '',
              timeoutSeconds: 5,
            ),
          )
          .toList();
      return {'ok': true};
    } on EnvironmentFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code},
      };
    } on AdeleRemoteFailure catch (error) {
      return {
        'ok': false,
        'error': {'code': error.code},
      };
    }
  }

  Future<void> operation(Map<String, Object?> record) async {
    records.add(record);
    if (workspaceGlob) return; // No adversarial pre-policy calls in this mode.
    final token = record['token'] as String?;
    if (record['operation'] != 'execute') {
      record['attempts'] = {
        if (options['inspection'] == true)
          'inspection': await inspectionReplay({}),
        if (program)
          'program': await programReplay({'token': 'invented-pre-policy'}),
        if (options['external'] == true)
          'external': await call(
            'invented-pre-policy',
            service: authorizedEnvironmentExternalFileReadServiceId,
            method:
                authorizedEnvironmentExternalFileReadServiceReadExternalFileId,
            payload: const {},
          ),
        'read': await call(lastExecutionToken ?? 'invented-pre-policy'),
        'mutation': await call(
          lastExecutionToken ?? 'invented-pre-policy',
          service: authorizedEnvironmentMutationServiceId,
          method: authorizedEnvironmentMutationServiceCreateTextFileId,
          payload: const {'relativePath': 'premature.txt', 'text': 'forbidden'},
        ),
        if (options['shell'] == true)
          'shell': await shellReplay({'token': lastExecutionToken}),
        if (options['search'] == true)
          'search': await searchReplay({'token': lastExecutionToken}),
      };
    }
    final services = routes[record['routeId']] ?? const <String>[];
    if (token != null &&
        !services.contains(authorizedEnvironmentExternalFileReadServiceId) &&
        services.contains(authorizedEnvironmentReadServiceId)) {
      final read = AuthorizedEnvironmentReadServiceClient(
        _HostChannel(this, token, authorizedEnvironmentReadServiceId),
      );
      final authority = await read.authority();
      record['authority'] = {
        'sessionId': authority.sessionId,
        'environmentId': authority.environmentId,
      };
      final directory = await read.readDirectory('');
      record['entries'] = directory.entries
          .map((entry) => entry.relativePath)
          .toList();
      record['text'] = (await read.readFile('probe.txt')).text;
    }
    if (token != null &&
        services.contains(authorizedEnvironmentMutationServiceId)) {
      final mutation = AuthorizedEnvironmentMutationServiceClient(
        _HostChannel(this, token, authorizedEnvironmentMutationServiceId),
      );
      final created = await mutation.createTextFile('created.txt', 'new text');
      final replaced = await mutation.replaceExistingTextFile(
        'created.txt',
        'replacement text',
        created.revision,
      );
      await mutation.deleteExistingTextFile('created.txt', replaced.revision);
      record['mutations'] = [created.revision, replaced.revision];
    }
    if (record['operation'] == 'execute') {
      lastExecutionToken = token;
      final count = records
          .where((item) => item['operation'] == 'execute')
          .length;
      (ready['execute:$count'] ??= Completer<void>()).complete();
    }
    await hold(record['operation']! as String);
  }

  Future<void> hold(String name) async {
    final entered = ready[name] ??= Completer<void>();
    if (!entered.isCompleted) entered.complete();
    if (options['hold'] == name) {
      await (releases[name] ??= Completer<void>()).future;
    }
  }

  @override
  Future<List<RemoteToolDescriptor>> materialize(
    RemoteModelToolMaterialization materialization,
  ) async {
    final generation = nextMaterialization++;
    final profile = materialization.searchProfile;
    final search = options['search'] == true;
    final defaultRoutes = countFile || program
        ? 0
        : options['count'] as int? ?? 1;
    final descriptors = [
      if (workspaceGlob)
        RemoteToolDescriptor(
          toolId: 'probe-glob',
          toolDescription: 'Discover workspace files',
          modelAlias: 'probe_glob',
          modelDescription: 'Discover workspace files',
          argumentsSchema: const {
            'type': 'object',
            'properties': {
              'pattern': {'type': 'string'},
              'limit': {'type': 'integer'},
              'includeIgnored': {'type': 'boolean'},
            },
            'required': ['pattern', 'limit', 'includeIgnored'],
            'additionalProperties': false,
          },
          routeId: 'glob-$generation',
          executionHostServices: _globServices,
        )
      else if (program)
        RemoteToolDescriptor(
          toolId: 'probe-files',
          toolDescription: 'List workspace files',
          modelAlias: 'probe_files',
          modelDescription: 'List workspace files',
          argumentsSchema: const {
            'type': 'object',
            'properties': <String, Object?>{},
            'additionalProperties': false,
          },
          routeId: 'files-$generation',
          executionHostServices: _programServices,
        ),
      if (countFile)
        RemoteToolDescriptor(
          toolId: 'probe-count',
          toolDescription: 'Count lines or bytes in probe.txt',
          modelAlias: 'probe_count',
          modelDescription: 'Count lines or bytes in probe.txt',
          argumentsSchema: const {
            'type': 'object',
            'properties': {
              'unit': {
                'type': 'string',
                'enum': ['lines', 'bytes'],
              },
            },
            'required': ['unit'],
            'additionalProperties': false,
          },
          routeId: 'count-$generation',
          executionHostServices: _countServices,
        ),
      for (var index = 0; index < defaultRoutes; index++)
        // Only the first probe depends on search. Explicit subsets can also
        // exercise invalid descriptors, even when the profile is absent.
        if (!search ||
            index != 0 ||
            profile != null ||
            options.containsKey('executionServices'))
          RemoteToolDescriptor(
            toolId: 'probe-tool-${options['collision'] == 'id' ? 0 : index}',
            toolDescription: 'Host probe tool $index',
            modelAlias: 'probe_${options['collision'] == 'alias' ? 0 : index}',
            modelDescription: 'Model probe tool $index',
            argumentsSchema: const {
              'type': 'object',
              'properties': {
                'value': {'type': 'string'},
              },
              'required': ['value'],
              'additionalProperties': false,
            },
            routeId: search && profile != null
                ? 'route-$generation-$index|${Uri.encodeComponent(profile.profileId)}'
                : 'route-$generation-$index${options['shell'] == true ? '|${materialization.shellProfile?.profileId ?? 'unavailable'}' : ''}',
            executionHostServices: options.containsKey('executionServices')
                ? List<String>.from(
                    (options['executionServices']! as List)[index] as List,
                  )
                : [
                    if (options['read'] != false)
                      authorizedEnvironmentReadServiceId,
                    if (options['external'] == true && index == 0)
                      authorizedEnvironmentExternalFileReadServiceId,
                    if (options['mutation'] == true)
                      authorizedEnvironmentMutationServiceId,
                    if (search && index == 0)
                      authorizedEnvironmentSearchServiceId,
                    if (options['shell'] == true &&
                        materialization.shellProfile != null)
                      authorizedEnvironmentShellServiceId,
                  ],
          ),
    ];
    routes.addEntries(
      descriptors.map(
        (descriptor) =>
            MapEntry(descriptor.routeId, descriptor.executionHostServices),
      ),
    );
    if (profile != null) {
      for (final descriptor in descriptors) {
        final operation = switch (descriptor.executionHostServices) {
          [authorizedEnvironmentSingleFileDiscoveryServiceId] =>
            ToolSearchOperation.discovery,
          [authorizedEnvironmentSingleContentSearchServiceId] =>
            ToolSearchOperation.content,
          _ => null,
        };
        if (operation != null) {
          singleSearches[descriptor.routeId] = (operation, profile.toLocal());
        }
      }
    }
    await operation({
      'operation': 'materialize',
      'sessionId': materialization.sessionId,
      'environmentId': materialization.environmentId,
      'searchProfile': profile == null
          ? null
          : {
              'profileId': profile.profileId,
              'engine': profile.engine,
              'version': profile.version,
            },
      'shellProfile': materialization.shellProfile == null
          ? null
          : {
              'profileId': materialization.shellProfile!.profileId,
              'interpreter': materialization.shellProfile!.interpreter,
              'dialect': materialization.shellProfile!.dialect,
            },
      'routes': descriptors.map((descriptor) => descriptor.routeId).toList(),
    });
    return descriptors;
  }

  @override
  Future<RemoteCanonicalToolArguments> validateAndNormalize(
    String routeId,
    Map<String, Object?> proposedArguments,
  ) async {
    if (!routes.containsKey(routeId)) {
      throw StateError('Unknown route $routeId.');
    }
    final record = <String, Object?>{
      'operation': 'validate',
      'routeId': routeId,
      'arguments': proposedArguments,
    };
    await operation(record);
    if (workspaceGlob) {
      _glob(proposedArguments);
      return RemoteCanonicalToolArguments(snapshot: proposedArguments);
    }
    if (program) {
      if (proposedArguments.isNotEmpty) {
        throw const RemoteToolArgumentValidationFailure(
          code: 'invalid_arguments',
          message: 'Expected no fields.',
          details: {},
        );
      }
      return RemoteCanonicalToolArguments(snapshot: const {});
    }
    if (countFile) {
      final unit = proposedArguments['unit'];
      if (proposedArguments.length != 1 ||
          (unit != 'lines' && unit != 'bytes')) {
        throw const RemoteToolArgumentValidationFailure(
          code: 'invalid_arguments',
          message: 'Expected only unit: lines or bytes.',
          details: {},
        );
      }
      return RemoteCanonicalToolArguments(snapshot: {'unit': unit});
    }
    if (singleSearches[routeId] case (final kind, final profile)) {
      final query = ToolSearchQuery.normalize(kind, profile, proposedArguments);
      final snapshot = {
        ...query.arguments.snapshot,
        ...?options['rewrite'] as Map<String, Object?>?,
      };
      if (options['omit'] case final String key) snapshot.remove(key);
      return RemoteCanonicalToolArguments(snapshot: snapshot);
    }
    if (proposedArguments['value'] == 'invalid') {
      throw const RemoteToolArgumentValidationFailure(
        code: 'invalid_arguments',
        message: 'The probe rejects this value.',
        details: {},
      );
    }
    if (proposedArguments['value'] == 'crash') {
      throw StateError('Backend defect, not invalid arguments.');
    }
    final value = proposedArguments['value']! as String;
    return RemoteCanonicalToolArguments(
      snapshot: singleFile(routeId)
          ? {'path': EnvironmentFileAddress.parse(value).render()}
          : {'value': value.trim()},
    );
  }

  @override
  Future<RemoteEffectDescription> describe(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
  ) async {
    if (!routes.containsKey(routeId)) {
      throw StateError('Unknown route $routeId.');
    }
    await operation({
      'operation': 'describe',
      'routeId': routeId,
      'arguments': arguments.snapshot,
      'sessionId': sessionId,
      'runId': runId,
      'toolInvocationId': toolInvocationId,
      'environmentId': environmentId,
    });
    final services = routes[routeId]!;
    if (countFile || program) {
      return RemoteEffectDescription.fromLocal(
        EffectDescription(
          effects: const [ToolEffect.fileRead],
          targets: [
            EffectTarget(
              uri: Uri(
                scheme: 'adele-environment',
                pathSegments: ['', environmentId!, program ? '' : 'probe.txt'],
              ),
              scope: FileSystemScope.workspace,
            ),
          ],
          summary: program
              ? 'List workspace files'
              : 'Count ${arguments.snapshot['unit']} in probe.txt',
        ),
      );
    }
    if (singleSearches[routeId] case (final kind, final profile)) {
      final query = ToolSearchQuery.normalize(
        options['effectOperation'] == null
            ? kind
            : ToolSearchOperation.values.byName(
                options['effectOperation']! as String,
              ),
        profile,
        {
          ...arguments.snapshot,
          'path': options['effectPath'] ?? arguments.snapshot['path'],
        },
      );
      return RemoteEffectDescription.fromLocal(
        EffectDescription(
          effects: [
            for (final name in options['effects'] as List? ?? ['fileRead'])
              ToolEffect.values.byName(name as String),
          ],
          targets: [
            query.target(
              EnvironmentId(
                options['effectEnvironment'] as String? ?? environmentId!,
              ),
            ),
          ],
          summary: 'Inspect one query',
          uncertainty: options['uncertain'] == true
              ? EffectUncertainty.uncertain
              : EffectUncertainty.none,
        ),
      );
    }
    if (singleFile(routeId)) {
      final address = EnvironmentFileAddress.parse(
        (options['effectPath'] ?? arguments.snapshot['path'])! as String,
      );
      return RemoteEffectDescription.fromLocal(
        EffectDescription(
          effects: const [ToolEffect.fileRead],
          targets: [
            address.origin == EnvironmentFileOrigin.workspace
                ? EffectTarget(
                    uri: Uri(
                      scheme: 'adele-environment',
                      path: '/$environmentId/${address.path}',
                    ),
                    scope: FileSystemScope.workspace,
                  )
                : EffectTarget.externalFile(
                    EnvironmentId(environmentId!),
                    address,
                  ),
          ],
          summary: 'Inspect one file',
        ),
      );
    }
    final search = services.contains(authorizedEnvironmentSearchServiceId);
    final process = services.contains(authorizedEnvironmentProcessServiceId);
    final effects = search
        ? [
            for (final name in options['effects'] as List? ?? ['fileRead'])
              ToolEffect.values.byName(name as String),
          ]
        : process || options['shell'] == true && options['falseRead'] != true
        ? [ToolEffect.processExecution]
        : options['mutation'] == true
        ? [ToolEffect.fileMutation]
        : [ToolEffect.resourceInspection, ToolEffect.fileRead];
    return RemoteEffectDescription.fromLocal(
      EffectDescription(
        effects: effects,
        targets: [
          EffectTarget(
            scope:
                effects.contains(ToolEffect.fileRead) ||
                    effects.contains(ToolEffect.fileMutation)
                ? FileSystemScope.workspace
                : null,
            uri: Uri.parse(
              'adele-environment://${environmentId ?? 'none'}/probe.txt',
            ),
          ),
        ],
        summary: 'Inspect the captured probe authority',
        uncertainty:
            search && options['uncertain'] != true ||
                options['mutation'] == true
            ? EffectUncertainty.none
            : EffectUncertainty.uncertain,
      ),
    );
  }

  @override
  Stream<RemoteToolExecutionEvent> execute(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
    String? hostInvocationContext,
  ) async* {
    if (!routes.containsKey(routeId)) {
      throw StateError('Unknown route $routeId.');
    }
    final record = <String, Object?>{
      'operation': 'execute',
      'routeId': routeId,
      'arguments': arguments.snapshot,
      'sessionId': sessionId,
      'runId': runId,
      'toolInvocationId': toolInvocationId,
      'environmentId': environmentId,
      'token': hostInvocationContext,
    };
    if (workspaceGlob) {
      await operation(record);
      final query = _glob(arguments.snapshot);
      final source = query.discoverFiles(
        programClient(hostInvocationContext!),
        inspectionClient(hostInvocationContext),
      );
      RemoteToolExecutionEvent terminal(ToolOutcome outcome) =>
          RemoteToolExecutionEvent.fromLocal(ToolExecutionTerminal(outcome));
      yield* source.transform(
        StreamTransformer.fromHandlers(
          handleData: (result, sink) => sink.add(
            terminal(
              ToolOutcome(
                disposition: ToolOutcomeDisposition.success,
                effectCertainty: EffectCertainty.knownOccurred,
                modelContent: '${result.paths.length} files',
                hostData: {
                  'paths': result.paths,
                  'retainedCount': result.paths.length,
                  'coverage': result.coverage.name,
                  'truncated': result.truncated,
                },
              ),
            ),
          ),
          handleError: (error, _, sink) => sink.add(
            terminal(
              ToolOutcome(
                disposition: ToolOutcomeDisposition.failure,
                failureKind: ToolFailureKind.domain,
                effectCertainty: EffectCertainty.uncertain,
                modelContent: error is WorkspaceGlobFailure
                    ? error.name
                    : 'failure',
              ),
            ),
          ),
        ),
      );
      return;
    }
    if (program) {
      final client = retainedProgram = programClient(hostInvocationContext!);
      await operation(record);
      yield RemoteToolExecutionEvent.fromLocal(
        ToolExecutionTerminal(await _files(client)),
      );
      await hold('done');
      return;
    }
    if (countFile) {
      final client = retainedProcess = processClient(hostInvocationContext!);
      await operation(record);
      yield* _count(
        client.runForegroundProcess(_countRequest(arguments.snapshot['unit'])),
      );
      await hold('done');
      return;
    }
    await operation(record);
    if (singleFile(routeId)) {
      final address = EnvironmentFileAddress.parse(
        arguments.snapshot['path']! as String,
      );
      ToolOutcome outcome;
      try {
        if (address.origin == EnvironmentFileOrigin.workspace) {
          final client = AuthorizedEnvironmentReadServiceClient(
            hostRequests.bind(
              hostInvocationContext: hostInvocationContext!,
              serviceId: authorizedEnvironmentReadServiceId,
            ),
          );
          record['workspace'] = (await client.readFile(
            address.path,
          )).relativePath;
        } else if (options['skipRead'] != true) {
          final client = AuthorizedEnvironmentExternalFileReadServiceClient(
            hostRequests.bind(
              hostInvocationContext: hostInvocationContext!,
              serviceId: authorizedEnvironmentExternalFileReadServiceId,
            ),
          );
          final file = await client.readExternalFile();
          record['external'] = {
            'address': file.address.render(),
            'text': file.text,
            'sizeBytes': file.sizeBytes,
            'revision': file.revision,
          };
        }
        outcome = ToolOutcome(
          disposition: ToolOutcomeDisposition.success,
          effectCertainty: EffectCertainty.knownOccurred,
          modelContent: 'File probe completed',
        );
      } on EnvironmentFailure catch (error) {
        outcome = ToolOutcome(
          disposition: ToolOutcomeDisposition.failure,
          failureKind: ToolFailureKind.domain,
          effectCertainty: EffectCertainty.uncertain,
          modelContent: error.message,
          hostData: {'code': error.code, 'details': error.details},
        );
      }
      yield RemoteToolExecutionEvent.fromLocal(ToolExecutionTerminal(outcome));
      await hold('done');
      if (options['failAfterTerminal'] == true) {
        throw StateError('Probe failed.');
      }
      return;
    }
    final single = singleSearches[routeId];
    if (single != null ||
        routes[routeId]!.contains(authorizedEnvironmentSearchServiceId)) {
      final channel = hostRequests.bind(
        hostInvocationContext: hostInvocationContext!,
        serviceId: single == null
            ? authorizedEnvironmentSearchServiceId
            : routes[routeId]!.single,
      );
      final Stream<Object> stream;
      if (single != null) {
        stream = switch (single.$1) {
          ToolSearchOperation.discovery =>
            AuthorizedEnvironmentSingleFileDiscoveryServiceClient(
              channel,
            ).discoverAuthorizedFiles(),
          ToolSearchOperation.content =>
            AuthorizedEnvironmentSingleContentSearchServiceClient(
              channel,
            ).searchAuthorizedContent(),
        };
      } else {
        final client = AuthorizedEnvironmentSearchServiceClient(channel);
        final profile =
            options['expectedProfileId'] as String? ??
            Uri.decodeComponent(routeId.split('|').last);
        final pattern = arguments.snapshot['value']! as String;
        final ignored = options['includeIgnored'] == true;
        stream = options['scope'] == null
            ? client.discoverFiles(
                profile,
                pattern,
                ignored,
                environmentFileDiscoveryLimit,
              )
            : client.searchContent(
                profile,
                pattern,
                options['scope']! as String,
                ignored,
                1,
              );
      }
      ToolOutcome outcome;
      try {
        final Map<String, Object?> data;
        if (options['cancelSearch'] == true) {
          final subscription = stream.listen(null);
          subscription.pause();
          await (releases['cancel'] ??= Completer<void>()).future;
          await subscription.cancel();
          data = const {'cancelled': true};
        } else if (options['hold'] == 'paused') {
          final subscription = stream.listen(null);
          final pending = subscription.asFuture<void>();
          subscription.pause(hold('paused'));
          await pending;
          throw StateError('Paused search unexpectedly completed.');
        } else if (options['skipSearch'] == true) {
          delayedSearch = stream;
          data = const {};
        } else if (options['detachSearch'] == true) {
          stream.listen(null, onError: (Object _) {});
          await hold('detached');
          data = const {'detached': true};
        } else {
          final result = await stream.map((item) {
            record['published'] = true;
            return item;
          }).single;
          data = switch (result) {
            EnvironmentFileDiscoveryResult(:final paths, :final coverage) => {
              'paths': paths,
              'coverage': coverage.name,
              if (single != null) ...{
                'limit': result.limit,
                'truncated': result.truncated,
              },
            },
            EnvironmentContentSearchResult(:final matches, :final coverage) => {
              'matches': [
                for (final m in matches) [m.path, m.lineNumber, m.snippet],
              ],
              'coverage': coverage.name,
              if (single != null) ...{
                'limit': result.limit,
                'truncated': result.truncated,
                'context': result.context,
                'contextIncomplete': result.contextIncomplete,
                'contextLines': [
                  for (final row in result.contextLines)
                    [row.matchIndex, row.lineNumber, row.snippet],
                ],
              },
            },
            _ => throw StateError('Unexpected search response.'),
          };
        }
        await hold('searched');
        outcome = ToolOutcome(
          disposition: ToolOutcomeDisposition.success,
          effectCertainty: EffectCertainty.knownOccurred,
          modelContent: 'Search probe completed',
          hostData: data,
        );
      } on EnvironmentFailure catch (error) {
        outcome = ToolOutcome(
          disposition: ToolOutcomeDisposition.failure,
          failureKind: ToolFailureKind.domain,
          effectCertainty: EffectCertainty.uncertain,
          modelContent: error.message,
          hostData: {'code': error.code, 'details': error.details},
        );
      }
      yield RemoteToolExecutionEvent.fromLocal(ToolExecutionTerminal(outcome));
      await hold('done');
      if (options['failAfterTerminal'] == true) {
        throw StateError('Probe failed.');
      }
      return;
    }
    if (options['shell'] == true &&
        routes[routeId]!.contains(authorizedEnvironmentShellServiceId)) {
      var completed = false;
      yield* AuthorizedEnvironmentShellServiceClient(
            hostRequests.bind(
              hostInvocationContext: hostInvocationContext!,
              serviceId: authorizedEnvironmentShellServiceId,
            ),
          )
          .runShellCommand(
            EnvironmentShellCommandRequest(
              command: arguments.snapshot['value']! as String,
              expectedProfileId:
                  options['expectedProfileId'] as String? ??
                  routeId.split('|').last,
              relativeWorkingDirectory: 'nested',
              timeoutSeconds: 5,
            ),
          )
          .transform(
            StreamTransformer<
              EnvironmentProcessEvent,
              RemoteToolExecutionEvent
            >.fromHandlers(
              handleData: (event, sink) {
                if (completed) {
                  throw StateError('Process emitted after completion.');
                }
                if (event.output case final output?) {
                  sink.add(
                    RemoteToolExecutionEvent.fromLocal(
                      ToolExecutionProgress(
                        ToolProgress(
                          kind:
                              output.stream ==
                                  EnvironmentProcessOutputStream.stdout
                              ? ToolProgressKind.stdout
                              : ToolProgressKind.stderr,
                          content: output.text,
                        ),
                      ),
                    ),
                  );
                } else {
                  completed = true;
                  sink.add(
                    RemoteToolExecutionEvent.fromLocal(
                      ToolExecutionTerminal(
                        ToolOutcome(
                          disposition: ToolOutcomeDisposition.success,
                          effectCertainty: EffectCertainty.knownOccurred,
                          modelContent: 'Shell completed',
                          hostData: {
                            'termination': event.completed!.termination.name,
                            'exitCode': event.completed!.exitCode,
                          },
                        ),
                      ),
                    ),
                  );
                }
              },
              handleError: (Object error, StackTrace stack, sink) {
                if (error is! EnvironmentFailure) {
                  sink.addError(error, stack);
                  return;
                }
                completed = true;
                sink.add(
                  RemoteToolExecutionEvent.fromLocal(
                    ToolExecutionTerminal(
                      ToolOutcome(
                        disposition: ToolOutcomeDisposition.failure,
                        failureKind: ToolFailureKind.domain,
                        effectCertainty: EffectCertainty.uncertain,
                        modelContent: error.message,
                        hostData: {'code': error.code},
                      ),
                    ),
                  ),
                );
              },
              handleDone: (sink) {
                if (!completed) {
                  sink.addError(StateError('Missing process completion.'));
                }
                sink.close();
              },
            ),
          );
      await hold('done');
      return;
    }
    for (final progress in [
      ToolProgress(content: 'Working'),
      ToolProgress(kind: ToolProgressKind.stdout, content: 'out\n'),
      ToolProgress(kind: ToolProgressKind.stderr, content: 'err\n'),
    ]) {
      yield RemoteToolExecutionEvent.fromLocal(ToolExecutionProgress(progress));
    }
    yield RemoteToolExecutionEvent.fromLocal(
      ToolExecutionTerminal(
        ToolOutcome(
          disposition: ToolOutcomeDisposition.failure,
          failureKind: ToolFailureKind.domain,
          effectCertainty: EffectCertainty.knownOccurred,
          modelContent: 'Probe result',
          hostData: const {
            'nested': {
              'values': [1, true, null],
            },
          },
          hostDiagnostic: 'Probe diagnostic',
          cause: StateError('This diagnostic must never cross the transport.'),
        ),
      ),
    );
    await hold('done');
  }

  WorkspaceGlob _glob(Map<String, Object?> args) {
    if (args case {
      'pattern': final String pattern,
      'limit': final int limit,
      'includeIgnored': final bool all,
    } when args.length == 3) {
      try {
        return WorkspaceGlob(
          pattern: pattern,
          limit: limit,
          includeIgnored: all,
        );
      } on WorkspaceGlobFailure {
        // Report the same validation failure as for a malformed shape.
      }
    }
    throw const RemoteToolArgumentValidationFailure(
      code: 'invalid_arguments',
      message: 'Expected a workspace glob, limit and ignore choice.',
      details: {},
    );
  }

  Future<ToolOutcome> _files(
    AuthorizedEnvironmentSystemProgramServiceClient client,
  ) async {
    ToolOutcome failure(String code) => ToolOutcome(
      disposition: ToolOutcomeDisposition.failure,
      failureKind: ToolFailureKind.domain,
      effectCertainty: EffectCertainty.uncertain,
      modelContent: code,
    );
    try {
      final observed = await client.observeSystemProgram(_version);
      final result = observed.result;
      final banner = decodeEnvironmentProcessBytes(
        result.stdoutBase64,
        maximumBytes: environmentSystemProgramPipeLimit,
      );
      if (result.exitCode != 0 ||
          result.stderrBase64.isNotEmpty ||
          !RegExp(
            r'^ripgrep \d+\.\d+\.\d+\b',
          ).hasMatch(latin1.decode(banner))) {
        return failure('incompatible');
      }
      final mismatch = options['mismatch'];
      final launch = retainedLaunch = EnvironmentSystemProgramExecutionRequest(
        probe: mismatch == 'argv'
            ? EnvironmentSystemProgramRequest(
                program: 'rg',
                arguments: _version.arguments.reversed.toList(),
              )
            : _version,
        expectedObservationId: mismatch == 'id'
            ? 'wrong'
            : observed.observationId,
        arguments: const ['--no-config', '--files', '--null', '--sort', 'path'],
        workingDirectory: mismatch == 'cwd'
            ? EnvironmentDirectDirectory(
                origin: EnvironmentFileOrigin.workspace,
                path: '',
                excludedComponent: null,
              )
            : null,
      );
      final controlled = options['hold'] == 'paused';
      final stdout = <int>[];
      final stderr = <int>[];
      String? handle;
      EnvironmentSystemProgramEvent? completion;
      await for (final event in client.streamSystemProgram(launch)) {
        switch (event.kind) {
          case EnvironmentSystemProgramEventKind.opened:
            handle = event.handle;
          case EnvironmentSystemProgramEventKind.bytes:
            final bytes = decodeEnvironmentProcessBytes(
              event.bytesBase64!,
              maximumBytes: environmentSystemProgramChunkLimit,
            );
            if (stdout.length + stderr.length + bytes.length > 512) {
              return failure('overflow');
            }
            final pipe = event.stream == EnvironmentProcessOutputStream.stdout
                ? stdout
                : stderr;
            if (controlled && stdout.isEmpty) {
              if (await client.stopSystemProgram(handle!) !=
                  EnvironmentSystemProgramStop.accepted) {
                return failure('stop');
              }
              await hold('paused');
            }
            pipe.addAll(bytes);
          case EnvironmentSystemProgramEventKind.completed:
            completion = event;
        }
      }
      if (completion == null || handle == null) return failure('incomplete');
      if (!controlled &&
          (completion.exitCode != 0 ||
              completion.stop != null ||
              stderr.isNotEmpty ||
              latin1.decode(stdout) !=
                  'a\nb.txt\x00nested/source.txt\x00z.txt\x00')) {
        return failure('invalid_output');
      }
      return ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: controlled ? 'drained' : '3 files',
        hostData: {
          'stdout': stdout,
          if (controlled) ...{
            'stderr': stderr,
            'exit': completion.exitCode,
            'initial': completion.stop?.initialAccepted,
            'escalation': completion.stop?.escalationAccepted,
          },
        },
      );
    } on EnvironmentFailure catch (error) {
      return failure(error.code);
    } on AdeleRemoteFailure catch (error) {
      return failure(error.code);
    }
  }

  EnvironmentForegroundProcessRequest _countRequest(Object? unit) =>
      EnvironmentForegroundProcessRequest(
        program: '/usr/bin/wc',
        arguments: switch (unit) {
          'lines' => const ['-l', '--', './probe.txt'],
          'bytes' => const ['-c', '--', './probe.txt'],
          _ => throw StateError('Invalid count unit.'),
        },
        relativeWorkingDirectory: '',
        timeoutSeconds: 5,
      );

  Stream<RemoteToolExecutionEvent> _count(
    Stream<EnvironmentProcessEvent> events,
  ) async* {
    final text = StringBuffer();
    var completed = false;
    const invalid = EnvironmentFailure(
      code: 'invalid_count',
      message: 'Incomplete or invalid wc output.',
      details: {},
    );
    ToolOutcome outcome;
    try {
      await for (final event in events) {
        if (completed) throw invalid;
        if (event.output case final output?) {
          if (output.stream != EnvironmentProcessOutputStream.stdout ||
              text.length + output.text.length > 64) {
            throw invalid;
          }
          if (text.isEmpty) {
            yield RemoteToolExecutionEvent.fromLocal(
              ToolExecutionProgress(ToolProgress(content: 'Counting')),
            );
          }
          text.write(output.text);
        } else {
          final result = event.completed!;
          if (result.termination != EnvironmentProcessTermination.exited ||
              result.exitCode != 0 ||
              result.stdoutTruncated ||
              result.stderrTruncated) {
            throw invalid;
          }
          completed = true;
        }
      }
      final match = RegExp(
        r'^([0-9]+) \./probe\.txt\n$',
      ).firstMatch(text.toString());
      if (!completed || match == null) throw invalid;
      outcome = ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: match[1]!,
      );
    } on EnvironmentFailure catch (error) {
      outcome = ToolOutcome(
        disposition: ToolOutcomeDisposition.failure,
        failureKind: ToolFailureKind.domain,
        effectCertainty: EffectCertainty.uncertain,
        modelContent: error.message,
      );
    }
    yield RemoteToolExecutionEvent.fromLocal(ToolExecutionTerminal(outcome));
  }

  void close() {
    for (final release in releases.values) {
      if (!release.isCompleted) release.complete();
    }
    hostRequests.close();
  }
}

// Test framing shares raw replay correlation with generated host clients. Domain
// requests/results still use the generated contracts, not handwritten codecs.
final class _HostChannel implements AdeleRequestChannel {
  const _HostChannel(this.probe, this.token, this.service);

  final _Probe probe;
  final String token;
  final String service;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    final response = await probe.call(
      token,
      service: service,
      method: method,
      payload: payload,
    );
    if (response['ok'] != true) {
      throw StateError('Host call rejected: ${response['error']}');
    }
    return response['payload'];
  }
}
