import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/model_provider_host.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:resource_inspector_contract/resource_inspector_contract.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

import '../../test/support/agent_capability_adapters.dart';
import '../../test/support/fixed_tool_policy.dart';
import '../../test/support/openai_provider_fixture.dart';
import '../../test/support/prepared_git_search.dart';
import 'support/chat_test_topology.dart';
import 'support/source_coding_live_test_support.dart';
import 'support/source_read_evidence_test_support.dart';

const String _gitPluginId = 'dev.adele.plugin.git';
const String _gitEnvironmentProviderId = 'dev.adele.environment.git-worktree';

void main() {
  final suite = PreparedOpenaiProvider(Directory.current.parent);
  late File inspectorArtifact;
  late File gitArtifact;
  late File searchToolsArtifact;
  late File filesystemToolsArtifact;

  setUpAll(() async {
    await suite.prepare();
    (
      inspectorArtifact,
      gitArtifact,
      searchToolsArtifact,
      filesystemToolsArtifact,
    ) = await (
      suite.compileBackend(
        'plugins/resource_inspector/packages/basic_backend/bin/resource_inspector_basic_backend.dart',
        'inspector.aot',
      ),
      suite.compileBackend(
        'plugins/git/packages/backend/bin/git_backend.dart',
        'git.aot',
      ),
      suite.compileBackend(
        'plugins/search_tools/packages/backend/bin/search_tools_backend.dart',
        'search-tools.aot',
      ),
      suite.compileBackend(
        'plugins/filesystem_tools/packages/backend/bin/filesystem_tools_backend.dart',
        'filesystem-tools.aot',
      ),
    ).wait;
  });

  Future<
    ({AdeleRuntime runtime, ProviderStorage storage, ProviderBinding binding})
  >
  startAgent(
    HttpServer responses, {
    required String apiKey,
    Map<String, File> peers = const {},
  }) async {
    final container = await Directory.systemTemp.createTemp(
      'adele-openai-agent-',
    );
    addTearDown(() => container.delete(recursive: true));
    final runtime = AdeleRuntime(
      localStateRoot: () => '${container.path}/state',
    );
    addTearDown(runtime.close);
    final artifacts = SourceCodingLiveArtifacts(
      repository: suite.repository.path,
      dartAotRuntime: suite.runtime,
      hostArtifact: suite.host,
      backends: {openaiId: suite.openai, ...peers},
    );
    final storage = await artifacts.start(
      runtime: runtime,
      container: container,
      openai: (
        apiKey: apiKey,
        endpoint:
            'http://${responses.address.address}:${responses.port}/v1/responses',
      ),
    );
    final binding = runtime.registry.resolve(
      modelProviderCapability,
      providerId: agentTestProviderId,
    );
    expect(
      runtime.plugins.backendForProvider(binding)!.connection!.pluginId,
      openaiId,
    );
    return (runtime: runtime, storage: storage!, binding: binding);
  }

  test(
    'runs multiple AOT OpenAI proposals through sequential approvals and one continuation',
    () async {
      final List<Map<String, Object?>> calls = <Map<String, Object?>>[
        for (var index = 1; index <= 3; index++)
          <String, Object?>{
            'type': 'function_call',
            'id': 'fc_$index',
            'call_id': 'call_$index',
            'name': 'inspect_resource',
            'arguments': '{"uri":"file:///tmp/adele-phase-iv-$index.txt"}',
            'namespace': 'resources_$index',
            'status': 'completed',
          },
      ];
      final List<Map<String, Object?>> outbound = <Map<String, Object?>>[];
      final HttpServer responses = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final StreamSubscription<HttpRequest> responsesSubscription = responses
          .listen((HttpRequest request) {
            unawaited(() async {
              expect(request.uri.path, '/v1/responses');
              expect(
                request.headers.value(HttpHeaders.authorizationHeader),
                'Bearer fake-aot-openai-key',
              );
              final Map<String, Object?> body =
                  jsonDecode(await utf8.decoder.bind(request).join())!
                      as Map<String, Object?>;
              outbound.add(body);
              request.response.headers.contentType = ContentType(
                'text',
                'event-stream',
                charset: 'utf-8',
              );
              if (outbound.length == 1) {
                _sse(
                  request.response,
                  _outputDone(_reasoning('rs_a', 'encrypted-a')),
                );
                _sse(
                  request.response,
                  _outputDone(_message('msg_1', 'Inspecting the resources.')),
                );
                _sse(
                  request.response,
                  _outputDone(_reasoning('rs_b', 'encrypted-b')),
                );
                _sse(request.response, _outputDone(calls[0]));
                _sse(
                  request.response,
                  _outputDone(_reasoning('rs_c', 'encrypted-c')),
                );
                for (final Map<String, Object?> call in calls.skip(1)) {
                  _sse(request.response, _outputDone(call));
                }
                _sse(request.response, _completed('resp_1'));
              } else {
                expect(outbound, hasLength(2));
                _sse(
                  request.response,
                  _outputDone(
                    _message('msg_2', 'The resource inspections are complete.'),
                  ),
                );
                _sse(request.response, _completed('resp_2'));
              }
              await request.response.close();
            }());
          });
      addTearDown(() async {
        await responsesSubscription.cancel();
        await responses.close(force: true);
      });
      final agent = await startAgent(responses, apiKey: 'fake-aot-openai-key');
      final registry = agent.runtime.registry;
      final inspector = await _startInspector(
        host: agent.runtime.plugins.host!,
        registry: registry,
        artifact: inspectorArtifact,
      );
      final ModelProviderCapabilityAdapter modelAdapter =
          ModelProviderCapabilityAdapter(
            agent.binding,
            selectedModel: 'test-openai-model',
          );
      final ResourceInspectorToolExecutable tool =
          ResourceInspectorToolExecutable(
            registry.resolve(
              resourceInspectCapability,
              providerId: basicResourceInspectorProviderId,
            ),
          );
      final ChatTestTopology topology = ChatTestTopology(
        SessionId('session-openai-b4'),
      );
      addTearDown(topology.close);
      final ChatSessionState session = topology.chat.sessions.obtain(
        topology.session.id,
      )..appendUserMessage('Inspect the three Phase IV resources.');
      final ToolCatalog catalog = ToolCatalog()..register(tool.registration);
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            maxModelInvocations: 8,
            lifecycle: topology.lifecycle,
            sessionId: topology.session.id,
            runId: RunId('run-openai-b4'),
            contextComposer: topology.contextComposer,
            model: modelAdapter,
            toolCatalog: catalog,
            policy: const FixedToolPolicy(ToolPolicyDecision.ask),
          );
      addTearDown(strategy.close);
      final AgentRun run = strategy.run;

      await strategy.start();

      final List<ModelToolProposalOutput> proposals = run.journal.records
          .map((record) => record.event)
          .whereType<ModelOutputObserved>()
          .map((event) => event.item)
          .whereType<ModelToolProposalOutput>()
          .toList(growable: false);
      expect(proposals.map((output) => output.providerItemId), <String>[
        'fc_1',
        'fc_2',
        'fc_3',
      ]);
      for (var index = 1; index <= 3; index++) {
        final ModelToolProposalOutput output = proposals[index - 1];
        expect(output.proposal.providerCallId, 'call_$index');
        expect(output.proposal.arguments, <String, Object?>{
          'uri': 'file:///tmp/adele-phase-iv-$index.txt',
        });
        expect(
          output.providerNativeMetadata!.kind,
          'openai.responses.semantic-item.v1',
        );
        expect(output.providerNativeMetadata!.compatibility, <String, Object?>{
          'version': 1,
          'itemType': 'function_call',
        });
        expect(output.providerNativeMetadata!.data, <String, Object?>{
          'namespace': 'resources_$index',
        });
      }

      final List<ToolInvocationId> approvedInvocations = <ToolInvocationId>[];
      for (var index = 1; index <= 3; index++) {
        expect(run.state, RunState.waiting);
        expect(outbound, hasLength(1));
        expect(outbound.single['parallel_tool_calls'], isTrue);
        expect(modelAdapter.invocationCount, 1);
        expect(agent.storage.readReferences, hasLength(1));
        expect(tool.invocationCount, index - 1);
        expect(inspector.requestCount, index - 1);
        expect(
          run.journal.records
              .map((record) => record.event)
              .whereType<ToolExecutionCompleted>(),
          hasLength(index - 1),
        );
        final ToolApprovalInterruption approval =
            run.interruptions.values.single as ToolApprovalInterruption;
        expect(approval.toolId, resourceInspectionToolId);
        expect(approval.canonicalArguments, <String, Object?>{
          'uri': 'file:///tmp/adele-phase-iv-$index.txt',
        });
        approvedInvocations.add(approval.toolInvocationId);
        await strategy.resolveApproval(
          ToolApprovalResolution(
            interruptionId: approval.id,
            toolInvocationId: approval.toolInvocationId,
            approved: true,
          ),
        );
      }

      expect(
        run.journal.records
            .map(
              (record) => switch (record.event) {
                ModelInvocationStarted() => 'model started',
                ModelInvocationSettled() => 'model settled',
                ToolExecutionStarted(:final invocationId) =>
                  'start ${invocationId.value}',
                ToolExecutionCompleted(:final invocationId) =>
                  'end ${invocationId.value}',
                _ => null,
              },
            )
            .whereType<String>(),
        <String>[
          'model started',
          'model settled',
          for (final ToolInvocationId id in approvedInvocations) ...<String>[
            'start ${id.value}',
            'end ${id.value}',
          ],
          'model started',
          'model settled',
        ],
      );

      expect(run.state, RunState.completed);
      expect(tool.invocationCount, 3);
      expect(inspector.requestCount, 3);
      expect(modelAdapter.invocationCount, 2);
      expect(agent.storage.readReferences, hasLength(2));
      expect(outbound, hasLength(2));
      expect(outbound[1]['parallel_tool_calls'], isTrue);
      expect(
        session.snapshot().entries.last.content,
        'The resource inspections are complete.',
      );
      final List<Object?> secondInput = outbound[1]['input']! as List<Object?>;
      expect(
        secondInput.map(
          (Object? item) => (item! as Map<String, Object?>)['type'],
        ),
        <String>[
          'message',
          'reasoning',
          'message',
          'reasoning',
          'function_call',
          'reasoning',
          'function_call',
          'function_call',
          'function_call_output',
          'function_call_output',
          'function_call_output',
        ],
      );
      expect(secondInput[1], _reasoning('rs_a', 'encrypted-a'));
      expect(secondInput[3], _reasoning('rs_b', 'encrypted-b'));
      expect(secondInput[5], _reasoning('rs_c', 'encrypted-c'));
      expect(secondInput[4], calls[0]);
      expect(secondInput[6], calls[1]);
      expect(secondInput[7], calls[2]);
      expect(secondInput[2], <String, Object?>{
        'type': 'message',
        'role': 'assistant',
        'content': <Object?>[
          <String, Object?>{
            'type': 'output_text',
            'text': 'Inspecting the resources.',
            'annotations': <Object?>[],
          },
        ],
        'id': 'msg_1',
        'status': 'completed',
      });
      for (var index = 1; index <= 3; index++) {
        expect(secondInput[7 + index], <String, Object?>{
          'type': 'function_call_output',
          'call_id': 'call_$index',
          'output': 'Basic inspection of file:///tmp/adele-phase-iv-$index.txt',
        });
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'searches and reads real ADELE source through four shared-host AOT backends',
    () async {
      final Directory container = await Directory.systemTemp.createTemp(
        'adele-openai-environment-source-',
      );
      addTearDown(() async {
        if (await container.exists()) await container.delete(recursive: true);
      });
      final Directory sourceRepository = Directory('${container.path}/source');
      await createAgentSourceRepository(
        repository: suite.repository.path,
        source: sourceRepository,
      );
      final List<Map<String, Object?>> outbound = <Map<String, Object?>>[];
      const searchArguments = {'pattern': sourceCodingSettingId, 'context': 0};
      String? discoveredPath;
      final HttpServer responses = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final StreamSubscription<HttpRequest>
      responsesSubscription = responses.listen((HttpRequest request) {
        unawaited(() async {
          expect(request.uri.path, '/v1/responses');
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            'Bearer fake-source-coding-key',
          );
          final Map<String, Object?> body =
              jsonDecode(await utf8.decoder.bind(request).join())!
                  as Map<String, Object?>;
          outbound.add(body);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          switch (outbound.length) {
            case 1:
              final List<Object?> tools = body['tools']! as List<Object?>;
              expect(
                tools.map<String>(
                  (Object? tool) =>
                      (tool! as Map<String, Object?>)['name']! as String,
                ),
                containsAll(<String>[
                  'search',
                  'glob',
                  'read_file',
                  'apply_patch',
                  'create_file',
                  'delete_file',
                ]),
              );
              expect(tools, hasLength(6));
              final String encodedTools = jsonEncode(tools);
              for (final String forbidden in <String>[
                'EnvironmentId',
                'environmentId',
                'TaskId',
                'providerId',
                'provider selection',
              ]) {
                expect(encodedTools, isNot(contains(forbidden)));
              }
              _sse(
                request.response,
                _outputDone(_reasoning('rs_search', 'encrypted-search')),
              );
              _sse(
                request.response,
                _outputDone(<String, Object?>{
                  'type': 'function_call',
                  'id': 'fc_search',
                  'call_id': 'call_search',
                  'name': 'search',
                  'arguments': jsonEncode(searchArguments),
                  'status': 'completed',
                }),
              );
              _sse(request.response, _completed('resp_search'));
            case 2:
              final List<Object?> input = body['input']! as List<Object?>;
              expect(
                input.map(
                  (Object? item) => (item! as Map<String, Object?>)['type'],
                ),
                <String>[
                  'message',
                  'reasoning',
                  'function_call',
                  'function_call_output',
                ],
              );
              expect(input[1], _reasoning('rs_search', 'encrypted-search'));
              expect(
                jsonDecode(
                  (input[2]! as Map<String, Object?>)['arguments']! as String,
                ),
                searchArguments,
              );
              expect(
                (input[3]! as Map<String, Object?>)['call_id'],
                'call_search',
              );
              final String searchOutput =
                  (input[3]! as Map<String, Object?>)['output']! as String;
              discoveredPath = singleSearchMatchPath(searchOutput);
              expect(discoveredPath, sourceCodingSettingsPath);
              _sse(
                request.response,
                _outputDone(_reasoning('rs_read', 'encrypted-read')),
              );
              _sse(
                request.response,
                _outputDone(<String, Object?>{
                  'type': 'function_call',
                  'id': 'fc_read',
                  'call_id': 'call_read',
                  'name': 'read_file',
                  'arguments': jsonEncode(<String, Object?>{
                    'path': discoveredPath,
                  }),
                  'status': 'completed',
                }),
              );
              _sse(request.response, _completed('resp_read'));
            case 3:
              final List<Object?> input = body['input']! as List<Object?>;
              expect(
                input.map(
                  (Object? item) => (item! as Map<String, Object?>)['type'],
                ),
                <String>[
                  'message',
                  'reasoning',
                  'function_call',
                  'function_call_output',
                  'reasoning',
                  'function_call',
                  'function_call_output',
                ],
              );
              expect(input[4], _reasoning('rs_read', 'encrypted-read'));
              expect(
                jsonDecode(
                  (input[5]! as Map<String, Object?>)['arguments']! as String,
                ),
                <String, Object?>{'path': discoveredPath},
              );
              expect(
                (input[6]! as Map<String, Object?>)['call_id'],
                'call_read',
              );
              expect(
                (input[6]! as Map<String, Object?>)['output'],
                allOf(
                  startsWith('File: ${jsonEncode(sourceCodingSettingsPath)}'),
                  contains(sourceCodingSettingId),
                  contains('"default": false'),
                ),
              );
              _sse(
                request.response,
                _outputDone(
                  _message(
                    'msg_final',
                    '$sourceCodingSettingsPath declares code folding with default false.',
                  ),
                ),
              );
              _sse(request.response, _completed('resp_final'));
            default:
              fail('Unexpected Responses invocation ${outbound.length}.');
          }
          await request.response.close();
        }());
      });
      addTearDown(() async {
        await responsesSubscription.cancel();
        await responses.close(force: true);
      });
      final agent = await startAgent(
        responses,
        apiKey: 'fake-source-coding-key',
        peers: {
          _gitPluginId: gitArtifact,
          'dev.adele.plugin.search-tools': searchToolsArtifact,
          'dev.adele.plugin.filesystem-tools': filesystemToolsArtifact,
        },
      );
      final runtime = agent.runtime;
      final int sharedBackendHostProcess = runtime.plugins.host!.processId;
      expect(sharedBackendHostProcess, isNot(pid));
      expect(runtime.plugins.backends, hasLength(4));
      final registry = runtime.registry;
      final ProviderId environmentProviderId = ProviderId(
        _gitEnvironmentProviderId,
      );
      final modelBinding = agent.binding;
      final store = runtime.store;
      final extensions = runtime.extensions;
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      final ExtensionRegistration strategyActivation = chat.activate(
        extensions,
      );
      addTearDown(strategyActivation.close);
      final lifecycle = runtime.lifecycle;
      final ProviderBinding environmentBinding = registry.resolve(
        environmentProviderCapability,
        providerId: environmentProviderId,
      );
      final Project project = lifecycle.createProject(sourceRepository.uri);
      final TaskCreationResult created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Inspect ADELE source with OpenAI',
        providerId: environmentProviderId,
      );
      final Session productSession = lifecycle.createSession(
        taskId: created.task.id,
        strategyId: chatStrategyId,
      );
      final SessionId sessionId = productSession.id;
      final SessionEnvironmentAuthority authority = store
          .requireSessionAuthority(sessionId);
      expect(authority.environmentId, created.environment.id);
      final ProviderBinding materializedEnvironmentBinding = lifecycle
          .environmentRuntime
          .currentMaterialization(created.environment.id)!
          .binding;
      expect(
        materializedEnvironmentBinding.provider,
        same(environmentBinding.provider),
      );
      expect(
        materializedEnvironmentBinding.requestChannel,
        same(environmentBinding.requestChannel),
      );
      final ToolCatalog catalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      final tools = catalog.materialize();
      expect(tools.byAlias('search'), isNotNull);
      expect(tools.byAlias('glob'), isNotNull);
      final ModelProviderCapabilityAdapter modelAdapter =
          ModelProviderCapabilityAdapter(
            modelBinding,
            selectedModel: 'test-openai-model',
          );
      final ChatSessionState session = chat.sessions.obtain(sessionId)
        ..instructions =
            'Use search to locate the requested declaration, then call read_file '
            'with `path` set to the returned workspace-relative path before answering.'
        ..appendUserMessage(
          'Find where $sourceCodingSettingId is declared, inspect the source, and report its path and default value.',
        );
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            maxModelInvocations: 8,
            lifecycle: lifecycle,
            sessionId: sessionId,
            runId: RunId('run-source-coding'),
            contextComposer: InferenceContextComposer(extensions),
            model: modelAdapter,
            toolCatalog: catalog,
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );
      addTearDown(strategy.close);
      final AgentRun run = strategy.run;

      await strategy.start();

      expect(run.state, RunState.completed);
      expect(modelAdapter.provider, same(modelBinding.provider));
      expect(modelAdapter.invocationCount, 3);
      expect(agent.storage.readReferences, hasLength(3));
      expect(runtime.plugins.host!.processId, sharedBackendHostProcess);
      expect(outbound, hasLength(3));
      // Compare the native definitions with the real AOT catalog and HTTP
      // request.
      final native = ExtensionRegistry();
      addTearDown(const SearchToolsPlugin().activate(native).close);
      final sourceTools = (await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: native,
      )).materialize();
      final sentTools = (outbound.first['tools'] as List<Object?>)
          .cast<Map<String, Object?>>();
      for (final alias in ['search', 'glob']) {
        final source = sourceTools.byAlias(alias)!;
        final remote = tools.byAlias(alias)!;
        final definition = source.modelDefinition;
        expect(remote.definition.description, source.definition.description);
        expect(remote.modelDefinition.description, definition.description);
        expect(definition.description, isNot(source.definition.description));
        expect(
          remote.modelDefinition.argumentsSchema,
          definition.argumentsSchema,
        );
        final sent = sentTools.singleWhere((tool) => tool['name'] == alias);
        expect(sent, {
          'type': 'function',
          'name': alias,
          'description': definition.description,
          'parameters': definition.argumentsSchema,
          'strict': false,
        });
        final schema = sent['parameters']! as Map<String, Object?>;
        final properties = schema['properties']! as Map<String, Object?>;
        expect(properties.containsKey('context'), alias == 'search');
      }
      expect(
        session.snapshot().entries.last.content,
        '$sourceCodingSettingsPath declares code folding with default false.',
      );
      final List<ToolInvocationPrepared> prepared = run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ToolInvocationPrepared>()
          .toList(growable: false);
      expect(prepared, hasLength(2));
      expect(prepared.map((p) => p.invocation.proposal.providerCallId), [
        'call_search',
        'call_read',
      ]);
      expect(
        prepared[0].invocation.tool.definition.id.value,
        'dev.adele.plugin.search-tools.search',
      );
      expect(prepared[0].invocation.tool.modelDefinition.alias, 'search');
      expect(prepared[0].invocation.canonicalArguments['context'], 0);
      expect(
        prepared[1].invocation.tool.definition.id.value,
        'dev.adele.plugin.filesystem-tools.read-file',
      );
      expect(prepared[1].invocation.tool.modelDefinition.alias, 'read_file');
      final List<ToolExecutionCompleted> completed = run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ToolExecutionCompleted>()
          .toList(growable: false);
      expect(completed, hasLength(2));
      expect(
        completed.map((event) => event.invocationId),
        prepared.map((event) => event.invocation.id),
      );
      expect(
        completed.map((event) => event.outcome.disposition),
        everyElement(ToolOutcomeDisposition.success),
      );
      expect(
        completed[0].outcome.hostData['environmentId'],
        authority.environmentId.value,
      );
      expect(completed[0].outcome.hostData['context'], 0);
      expect(completed[0].outcome.hostData, isNot(contains('contextLines')));
      expect(
        completed[0].outcome.hostData,
        isNot(contains('contextIncomplete')),
      );
      expect(
        completed[1].outcome.hostData['environmentId'],
        authority.environmentId.value,
      );
      expect(completed[1].outcome.hostData['path'], sourceCodingSettingsPath);
    },
    skip: stockSearchSkipReason,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<_CountingChannel> _startInspector({
  required PluginBackendHost host,
  required CapabilityRegistry registry,
  required File artifact,
}) async {
  final PluginBackendConnection connection = await host.startPlugin(
    pluginId: 'dev.adele.resource-inspector.basic-plugin',
    artifactUri: artifact.uri,
  );
  addTearDown(connection.close);
  final _CountingChannel channel = _CountingChannel(
    connection.channelFor(
      connection.defaultConfigurationContext,
      resourceInspectorServiceId,
    ),
  );
  final CapabilityRegistration registration = registry.register(
    provider: ProviderDescriptor(
      id: basicResourceInspectorProviderId,
      capability: resourceInspectCapability,
      pluginId: connection.pluginId,
      displayName: 'Basic Inspector',
      serviceId: resourceInspectorServiceId,
    ),
    endpoint: AdeleRequestChannelEndpoint(
      channel: channel,
      serviceId: resourceInspectorServiceId,
      isAvailable: () => !connection.isClosed,
    ),
  );
  addTearDown(registration.close);
  return channel;
}

Map<String, Object?> _outputDone(Map<String, Object?> item) =>
    <String, Object?>{'type': 'response.output_item.done', 'item': item};

Map<String, Object?> _message(String id, String text) => <String, Object?>{
  'type': 'message',
  'id': id,
  'role': 'assistant',
  'status': 'completed',
  'content': <Object?>[
    <String, Object?>{
      'type': 'output_text',
      'text': text,
      'annotations': <Object?>[],
    },
  ],
};

Map<String, Object?> _reasoning(String id, String encrypted) =>
    <String, Object?>{
      'type': 'reasoning',
      'id': id,
      'summary': <Object?>[],
      'encrypted_content': encrypted,
    };

Map<String, Object?> _completed(String id) => <String, Object?>{
  'type': 'response.completed',
  'response': <String, Object?>{
    'id': id,
    'model': 'test-openai-model',
    'usage': <String, Object?>{
      'input_tokens': 10,
      'output_tokens': 5,
      'total_tokens': 15,
    },
  },
};

void _sse(HttpResponse response, Map<String, Object?> event) {
  response.write('data: ${jsonEncode(event)}\n\n');
}

final class _CountingChannel implements AdeleRequestChannel {
  _CountingChannel(this.delegate);

  final AdeleRequestChannel delegate;
  int requestCount = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) {
    requestCount++;
    return delegate.request(method, payload);
  }
}
