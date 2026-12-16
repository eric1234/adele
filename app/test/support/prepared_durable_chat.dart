import 'dart:async';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'backend_test_sdk.dart';
import 'git_worktree_fixture.dart';

const projectPluginId = 'dev.adele.plugin.local-directory-project';
const chatPluginId = 'dev.adele.plugin.chat-strategy';
const chatInstructions =
    'Retain the conversation exactly. Answer without tools.';
final localDirectoryProviderId = ProviderId(
  'dev.adele.project.local-directory',
);

/// Each suite compiles into its own temporary directory. Starting a runtime
/// activates new isolates; it never reuses another test's live bindings.
final class PreparedDurableChat {
  PreparedDurableChat(this.repository);

  final Directory repository;
  late final sdk = backendTestSdk();
  late final Directory artifacts;
  File get hostArtifact => artifact('host');
  File artifact(String id) => File('${artifacts.path}/$id.aot');

  Future<void> prepare() async {
    artifacts = await Directory.systemTemp.createTemp(
      'adele-durable-chat-aot-',
    );
    addTearDown(() => artifacts.delete(recursive: true));
    // Compile once; every runtime and Chat generation starts fresh AOT isolates.
    for (final entry in const {
      'host': 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      projectPluginId:
          'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
      gitPluginId: 'plugins/git/packages/backend/bin/git_backend.dart',
      chatPluginId:
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
    }.entries) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: entry.value,
        artifact: artifact(entry.key),
        stage: 'durable-chat-${entry.key}',
      );
    }
  }

  Future<DurableChatRuntime> start(
    ProductIdSource ids, {
    int maxModelInvocations = 8,
    Future<void> Function(ApplicationPluginBootstrap)? startInstalled,
  }) async {
    late final PluginBackendActivation git;
    final runtime = AdeleRuntime(
      ids: ids,
      maxModelInvocations: maxModelInvocations,
      captureEstablishmentOwner: (binding) {
        if (!git.ownsProvider(binding)) return null;
        return EnvironmentEstablishmentOwner(
          pluginId: PluginId(git.connection.pluginId),
          validate: () {
            if (!git.ownsProvider(binding)) {
              throw StateError('Environment owner retired.');
            }
          },
        );
      },
    );
    addTearDown(runtime.close);
    final PluginBackendHost host;
    if (startInstalled == null) {
      host = await PluginBackendHost.start(
        dartaotruntimeExecutable: sdk.aotRuntime,
        hostArtifactPath: hostArtifact.path,
      );
    } else {
      await startInstalled(runtime.plugins);
      host = runtime.plugins.host!;
    }
    final backends = DurableChatRuntime(runtime, host, artifacts);
    addTearDown(backends.close);
    await backends.activate(projectPluginId);
    git = await backends.activate(gitPluginId);
    expect(
      runtime.registry.providersFor(projectProviderCapability).single.id,
      localDirectoryProviderId,
    );
    expect(
      runtime.registry.providersFor(environmentProviderCapability).single.id,
      gitProviderId,
    );
    return backends;
  }
}

final class DurableChatRuntime {
  DurableChatRuntime(this.runtime, this.host, this.artifacts);
  final AdeleRuntime runtime;
  final PluginBackendHost host;
  final Directory artifacts;
  final activations = <PluginBackendActivation>[];
  Future<void>? _closing;

  Future<PluginBackendActivation> activate(
    String pluginId, {
    AdeleBackendDispatcher Function(AdeleBackendDispatcher)? interceptStorage,
    RemoteExtensionAdapterRegistry? adapters,
  }) async {
    final connection = await host.startPlugin(
      pluginId: pluginId,
      artifactUri: File('${artifacts.path}/$pluginId.aot').uri,
      createInfrastructureServices: (connection) {
        final services = projectStorageServices(runtime.lifecycle, connection);
        if (interceptStorage != null) {
          services[projectStorageServiceId] = interceptStorage(
            services[projectStorageServiceId]!,
          );
        }
        return services;
      },
    );
    final activation = await PluginBackendActivation.registerAdvertised(
      connection: connection,
      capabilities: runtime.registry,
      extensions: runtime.extensions,
      adapters: adapters ?? createRemoteExtensionAdapters(),
    );
    activations.add(activation);
    expect(connection.isClosed, isFalse);
    return activation;
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      for (final activation in activations.reversed) {
        await activation.close();
      }
    } finally {
      try {
        if (!identical(host, runtime.plugins.host)) await host.close();
      } finally {
        await runtime.close();
      }
    }
  }
}

Future<({Project project, Task task, Environment environment, Session session})>
createChatSession(AdeleRuntime runtime, Directory source) async {
  final project = await runtime.lifecycle.openProject(
    sourceLocation: source.uri,
    provider: runtime.lifecycle.resolveProjectProvider(
      localDirectoryProviderId,
    ),
  );
  final created = await runtime.lifecycle.createTask(
    projectId: project.id,
    title: 'Durable Chat Task',
  );
  final session = runtime.lifecycle.createSession(
    taskId: created.task.id,
    strategyId: chatStrategyId,
  );
  return (
    project: project,
    task: created.task,
    environment: created.environment,
    session: session,
  );
}

ChatSessionServiceClient chatClient(PluginBackendConnection connection) =>
    ChatSessionServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        chatSessionServiceId,
      ),
    );

Future<SessionOrchestrationRun> createChatRun(
  AdeleRuntime runtime,
  SessionId sessionId,
  String runId,
  ModelPort model, {
  ToolCatalog? toolCatalog,
  ToolPolicy policy = const _NoTools(),
}) async {
  final run = await createSessionOrchestrationRun(
    maxModelInvocations: runtime.maxModelInvocations,
    lifecycle: runtime.lifecycle,
    sessionId: sessionId,
    runId: RunId(runId),
    contextComposer: runtime.contextComposer,
    model: model,
    toolCatalog: toolCatalog ?? ToolCatalog(),
    policy: policy,
  );
  addTearDown(run.close);
  return run;
}

/// Only the model is native. Chat sequencing, history, and storage cross AOT RPC.
final class DeterministicChatModel implements ModelPort {
  DeterministicChatModel(
    this.expected,
    this.answer, {
    this.histories = const {},
  });
  final ChatSessionSnapshot expected;
  final String answer;
  final Map<String, String> histories;
  int calls = 0;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    expect(++calls, 1);
    expectChatModelInput(request, expected, histories: histories);
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: ModelTextOutput(answer),
    );
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(
        effectiveModel: 'durable-chat-deterministic',
      ),
    );
  }
}

void expectChatModelInput(
  SemanticModelRequest request,
  ChatSessionSnapshot expected, {
  Map<String, String> histories = const {},
  int runLocalItems = 0,
}) {
  expect(request.instructions, contains(expected.instructions));
  final messages = [
    for (final entry in expected.entries) ...[
      (entry.role, entry.content),
      if (histories.containsKey(entry.runId))
        ('assistant', histories[entry.runId]!),
    ],
  ];
  expect(request.input, hasLength(messages.length + runLocalItems));
  final prefix = request.input.take(messages.length).toList();
  expect(prefix, everyElement(isA<SemanticMessageInput>()));
  expect(
    prefix.cast<SemanticMessageInput>().map(
      (item) => (item.role.name, item.content),
    ),
    messages,
  );
  for (final item in prefix.cast<SemanticMessageInput>()) {
    expect(item.providerItemId, isNull);
    expect(item.providerNativeMetadata, isNull);
  }
}

ToolCatalog readCatalog(RecordingReadTool tool) =>
    ToolCatalog()..register(tool._registration);

/// A generated manifest with distinguishable lines, JSON escapes and UTF-8.
/// A single read fits the old unary limit; retaining the outcome both on the
/// tool and on its completion observation takes the evidence over that limit.
String largeChatManifest() => [
  for (var i = 0; i < 4096; i++)
    'assets/batch_$i/report.csv\t"Report $i"\tlocale=fr_CA\tunit=\u00b5s\tmode=read-only\n',
].join();

final class RecordingReadTool implements ToolExecutable, ModelToolContribution {
  RecordingReadTool(File baseline, {File? details})
    : _files = {'baseline.txt': baseline, 'details.txt': ?details};
  final Map<String, File> _files;
  final runIds = <String>[];
  final _invocations = <(String, String)>{};

  String get _description => 'Read ${_files.keys.join(' or ')}.';

  ToolRegistration get _registration => ToolRegistration(
    definition: ToolDefinition(
      id: ToolId('dev.adele.test.read-fixture'),
      description: _description,
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'read_fixture',
      description: _description,
      argumentsSchema: const {'type': 'object'},
    ),
    executable: this,
  );

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async => [_registration];

  @override
  void validateBinding() {}

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> arguments) {
    expect(arguments.keys, ['path']);
    expect(_files.keys, contains(arguments['path']));
    return CanonicalToolArguments(arguments);
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async => EffectDescription(
    effects: const [ToolEffect.fileRead],
    targets: [
      EffectTarget(
        uri: Uri.parse('file:///${arguments.snapshot['path']}'),
        scope: FileSystemScope.workspace,
      ),
    ],
    summary: 'Read ${arguments.snapshot['path']}.',
  );

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    expect(
      _invocations.add((context.runId.value, context.toolInvocationId)),
      isTrue,
    );
    runIds.add(context.runId.value);
    final path = arguments.snapshot['path']! as String;
    yield ToolExecutionProgress(ToolProgress(content: 'Reading $path.'));
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: '$path:\n${await _files[path]!.readAsString()}',
        hostData: const {'private': 'host-secret'},
      ),
    );
  }
}

final class _NoTools implements ToolPolicy {
  const _NoTools();
  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) => throw StateError(
    'This deterministic conversation must not invoke tools.',
  );
}

Future<void> approve(SessionOrchestrationRun run) {
  final pending =
      run.run.interruptions.values.single as ToolApprovalInterruption;
  return run.resolveApproval(
    ToolApprovalResolution(
      interruptionId: pending.id,
      toolInvocationId: pending.toolInvocationId,
      approved: true,
    ),
  );
}

final class CountingToolPolicy implements ToolPolicy {
  CountingToolPolicy({this.askAt = const {}});
  final Set<int> askAt;
  int calls = 0;

  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) => askAt.contains(++calls)
      ? ToolPolicyDecision.ask
      : ToolPolicyDecision.allow;
}

void expectChatHistory(
  ChatSessionSnapshot snapshot,
  List<(String, String)> entries, {
  String instructions = chatInstructions,
}) {
  expect(snapshot.instructions, instructions);
  expect(snapshot.entries.map((entry) => (entry.role, entry.content)), entries);
  expect(snapshot.entries.map((entry) => entry.id), [
    for (var index = 0; index < entries.length; index++) 'entry-$index',
  ]);
}

Future<Directory> createChatRepository() async {
  final source = await Directory.systemTemp.createTemp(
    'adele-durable-chat-project-',
  );
  addTearDown(() => source.delete(recursive: true));
  await File(
    '${source.path}/baseline.txt',
  ).writeAsString('Durable Chat fixture.\n');
  await git(source, ['init', '--initial-branch=main']);
  await git(source, ['add', 'baseline.txt']);
  await git(source, ['commit', '-m', 'Fixture baseline']);
  return source;
}
