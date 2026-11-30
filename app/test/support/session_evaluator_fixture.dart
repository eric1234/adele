import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:session_evaluator_contract/session_evaluator_contract.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../../../tools/stock_frontend_descriptors.dart';
import '../../tool/session_evaluator_frontend_compiler.dart';
import '../../tool/task_browser_frontend_compiler.dart';
import 'backend_test_sdk.dart';
import 'fixed_tool_policy.dart';
import 'project_provider.dart';

const chatPlugin = 'dev.adele.plugin.chat-strategy';
const commandPlugin = 'dev.adele.plugin.command-tools';
const evaluatorPlugin = 'dev.adele.plugin.session-evaluator';
const browserPlugin = 'dev.adele.plugin.task-browser';
const gitPlugin = 'dev.adele.plugin.git';
const fixtureInstructions =
    'Preserve exact evidence; use the deterministic fixture.';
const opaque = 'opaque-native-payload-must-not-be-exported';
final fixtureEnvironmentProvider = ProviderId(
  'dev.adele.test.evidence-environment',
);

/// Each suite compiles its own artifacts. Only unmodified installations are
/// shared across cases; fault-injected installations are created by the case.
final class SessionEvaluatorFixture {
  SessionEvaluatorFixture({
    required this.repositoryRoot,
    required this.interaction,
  });

  final Directory repositoryRoot;
  final bool interaction;
  late final Directory artifacts;
  late final String aotRuntime;
  late final File hostArtifact;
  late final Directory installations;
  late final Directory evaluatorOnly;
  late final Directory gatedEvaluator;
  late final Directory gitInstallations;

  late Directory source;
  late Directory localState;
  late Directory outputRoot;
  late AdeleRuntime runtime;
  late Project project;
  late TaskCreationResult task;
  late Session session;
  late ChatSessionServiceClient chat;
  late SessionEvaluatorServiceClient evaluator;
  late EvidenceEnvironmentChannel processes;

  Future<void> prepare() async {
    artifacts = await Directory.systemTemp.createTemp('adele-evidence-aot-');
    addTearDown(() => artifacts.delete(recursive: true));
    final sdk = backendTestSdk();
    aotRuntime = sdk.aotRuntime;
    hostArtifact = File('${artifacts.path}/host.aot');
    for (final entry in {
      'host': 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      if (interaction) 'child': 'app/test/fixtures/command_output_process.dart',
      if (!interaction)
        'gated-evaluator': 'app/test/fixtures/session_evaluation_backend.dart',
      chatPlugin:
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
      evaluatorPlugin:
          'plugins/session_evaluator/packages/backend/bin/session_evaluator_backend.dart',
      if (interaction)
        commandPlugin:
            'plugins/command_tools/packages/backend/bin/command_tools_backend.dart',
      if (interaction)
        gitPlugin: 'plugins/git/packages/backend/bin/git_backend.dart',
    }.entries) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repositoryRoot,
        entrypoint: entry.value,
        artifact: File('${artifacts.path}/${entry.key}.aot'),
        stage: 'session-evaluator-${entry.key}',
      );
    }
    // Both suites select a real Session through the installed Task Browser.
    await File('${artifacts.path}/evaluator.evc').writeAsBytes(
      await compileSessionEvaluatorFrontend(repositoryRoot: repositoryRoot),
    );
    await File('${artifacts.path}/browser.evc').writeAsBytes(
      await compileTaskBrowserFrontend(repositoryRoot: repositoryRoot),
    );
    installations = await install('initial', [
      chatPlugin,
      evaluatorPlugin,
      if (interaction) commandPlugin,
    ]);
    if (interaction) {
      evaluatorOnly = await install('replacement', [evaluatorPlugin]);
      gitInstallations = await install('git', [
        chatPlugin,
        evaluatorPlugin,
        gitPlugin,
      ]);
    } else {
      gatedEvaluator = await install('gated', [
        evaluatorPlugin,
      ], evaluatorArtifact: 'gated-evaluator');
    }
  }

  Future<Directory> install(
    String name,
    List<String> plugins, {
    String? evaluatorArtifact,
    bool evaluatorFrontendOnly = false,
    bool browser = false,
  }) async {
    final root = await artifacts.createTemp('$name-');
    for (final plugin in plugins) {
      final directory = await Directory('${root.path}/$plugin').create();
      if (plugin != evaluatorPlugin || !evaluatorFrontendOnly) {
        await File(
          '${artifacts.path}/${plugin == evaluatorPlugin ? evaluatorArtifact ?? plugin : plugin}.aot',
        ).copy('${directory.path}/backend.aot');
      }
      if (plugin == chatPlugin) {
        await File.fromUri(
          repositoryRoot.uri.resolve(
            'plugins/chat_strategy/settings.schema.json',
          ),
        ).copy('${directory.path}/settings.schema.json');
      }
      if (plugin == evaluatorPlugin) {
        await File(
          '${artifacts.path}/evaluator.evc',
        ).copy('${directory.path}/frontend.evc');
      }
      await File(
        '${directory.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {'id': plugin, 'version': '1', 'displayName': plugin},
          if (plugin == chatPlugin) 'settingsSchema': 'settings.schema.json',
          'components': {
            if (plugin != evaluatorPlugin || !evaluatorFrontendOnly)
              'backend': {'artifact': 'backend.aot'},
            if (plugin == evaluatorPlugin)
              'frontend': {
                'artifact': 'frontend.evc',
                'presentations': <Object?>[],
                'extensions':
                    stockFrontendExtensionDescriptors[evaluatorPlugin]!,
              },
          },
        }),
      );
    }
    if (browser) {
      final directory = await Directory('${root.path}/$browserPlugin').create();
      await File(
        '${artifacts.path}/browser.evc',
      ).copy('${directory.path}/frontend.evc');
      await File(
        '${directory.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': browserPlugin,
            'version': '1',
            'displayName': 'Task Browser',
          },
          'components': {
            'frontend': {
              'artifact': 'frontend.evc',
              'presentations': stockFrontendDescriptors[browserPlugin]!,
              'extensions': <Object?>[],
            },
          },
        }),
      );
    }
    return root;
  }

  Future<void> start(
    ApplicationPluginBootstrap bootstrap,
    Directory root,
  ) async {
    bootstrap.configureSettingsLoader(
      (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
    );
    await bootstrap.start(
      installationRoot: root.path,
      dartaotruntimeExecutable: aotRuntime,
      hostArtifactPath: hostArtifact.path,
    );
    expect(bootstrap.state, ApplicationPluginState.ready);
    expect(bootstrap.failure, isNull);
    expect(bootstrap.catalog!.issues, isEmpty);
    for (final backend in bootstrap.backends) {
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
  }

  Future<void> setUpCase() async {
    source = await Directory.systemTemp.createTemp('adele-evidence-project-');
    addTearDown(() => source.delete(recursive: true));
    localState = await Directory.systemTemp.createTemp('adele-handoff-');
    final temporaryState = localState;
    addTearDown(() => temporaryState.delete(recursive: true));
    outputRoot = Directory('${localState.path}/evaluations');
    runtime = AdeleRuntime(
      ids: MonotonicProductIdSource(seed: 'evidence'),
      localStateRoot: () => localState.path,
    );
    addTearDown(runtime.close);
    final provider = TestProjectProvider(runtime.registry);
    addTearDown(provider.close);
    final environment = runtime.registry.register(
      provider: ProviderDescriptor(
        id: fixtureEnvironmentProvider,
        capability: environmentProviderCapability,
        pluginId: 'dev.adele.test.environment',
        displayName: 'Deterministic Environment',
        serviceId: environmentProviderServiceId,
      ),
      endpoint: AdeleRequestChannelEndpoint(
        channel: processes = EvidenceEnvironmentChannel(source),
        serviceId: environmentProviderServiceId,
        isAvailable: () => true,
      ),
    );
    addTearDown(environment.close);
    await start(runtime.plugins, installations);
    final connection = backendConnection(runtime.plugins, evaluatorPlugin);
    expect(connection.capabilityExposures, isEmpty);
    expect(connection.extensionExposures, isEmpty);
    evaluator = evaluatorClient(connection);
    final chatConnection = backendConnection(runtime.plugins, chatPlugin);
    chat = ChatSessionServiceClient(
      chatConnection.channelFor(
        chatConnection.defaultConfigurationContext,
        chatSessionServiceId,
      ),
    );
    project = await runtime.lifecycle.openProject(
      sourceLocation: source.uri,
      provider: runtime.lifecycle.resolveProjectProvider(testProjectProviderId),
    );
    task = await runtime.lifecycle.createTask(
      projectId: project.id,
      title: 'Session evidence fixture',
      providerId: fixtureEnvironmentProvider,
    );
    session = runtime.lifecycle.createSession(
      taskId: task.task.id,
      strategyId: chatStrategyId,
    );
  }

  Session otherSession() => runtime.lifecycle.createSession(
    taskId: task.task.id,
    strategyId: chatStrategyId,
  );

  Future<SessionOrchestrationRun> createRun(
    Session owner,
    String id,
    EvidenceModel model, {
    ToolPolicyDecision decision = ToolPolicyDecision.allow,
    ToolId? toolId,
    EvidenceTool? tool,
    ToolCatalog? toolCatalog,
  }) async {
    final run = await createSessionOrchestrationRun(
      lifecycle: runtime.lifecycle,
      sessionId: owner.id,
      runId: RunId(id),
      contextComposer: runtime.contextComposer,
      model: model,
      toolCatalog:
          toolCatalog ??
          (ToolCatalog()..register(
            ToolRegistration(
              definition: ToolDefinition(
                id: toolId ?? ToolId('dev.adele.test.evidence-tool'),
                description: 'Deterministic evidence tool',
              ),
              modelDefinition: ModelToolDefinition(
                alias: 'evidence_tool',
                description: 'Deterministic evidence tool',
                argumentsSchema: const {},
              ),
              executable: tool ?? EvidenceTool(),
            ),
          )),
      policy: FixedToolPolicy(decision),
    );
    addTearDown(run.close);
    return run;
  }

  Future<Map<String, Object?>> collect(Session owner) =>
      readSessionEvidence(evaluator, owner.id.value);
}

PluginBackendConnection backendConnection(
  ApplicationPluginBootstrap bootstrap,
  String id,
) => bootstrap.backends
    .singleWhere((backend) => backend.installation.metadata.id.value == id)
    .connection!;

SessionEvaluatorServiceClient evaluatorClient(
  PluginBackendConnection connection,
) => SessionEvaluatorServiceClient(
  connection.channelFor(
    connection.defaultConfigurationContext,
    sessionEvaluatorServiceId,
  ),
);

SessionEvaluationHandoffServiceClient handoffClient(
  PluginBackendConnection connection,
) => SessionEvaluationHandoffServiceClient(
  connection.channelFor(
    connection.defaultConfigurationContext,
    sessionEvaluationHandoffServiceId,
  ),
);

Map<String, Object?> jsonMap(Object? value) =>
    Map<String, Object?>.from(value! as Map);
List<Map<String, Object?>> jsonMaps(Object? value) =>
    (value! as List).map(jsonMap).toList();

T inspectProject<T>(
  Directory source,
  T Function(Database) inspect, {
  bool write = false,
}) {
  final database = sqlite3.open(
    '${source.path}/${TestProjectProvider.databaseRelativePath}',
    mode: write ? OpenMode.readWrite : OpenMode.readOnly,
  );
  try {
    return inspect(database);
  } finally {
    database.close();
  }
}

List<Map<String, Object?>> queryRows(
  Database database,
  String sql, [
  List<Object?> parameters = const [],
]) => [
  for (final row in database.select(sql, parameters))
    Map<String, Object?>.from(row),
];

Map<String, Object?> projectSnapshot(Database database) => {
  'schema': queryRows(database, 'SELECT * FROM sqlite_master ORDER BY name'),
  for (final row in database.select(
    "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
  ))
    row['name']! as String: queryRows(
      database,
      'SELECT * FROM ${row['name']} ORDER BY 1, 2',
    ),
};

Map<String, Object?> storedRunEvidence(Database database, String runId) {
  List<Map<String, Object?>> rows(String table, String order) => [
    for (final row in queryRows(
      database,
      'SELECT * FROM adele_execution_$table WHERE run_id = ? ORDER BY $order',
      [runId],
    ))
      Map.of(row)
        ..remove('native_state_compatibility_json')
        ..remove('native_state_data_json')
        ..remove('native_metadata_compatibility_json')
        ..remove('native_metadata_data_json'),
  ];
  return {
    'root': rows('run_activity', 'run_id').single,
    'lifecycle': rows('run_lifecycle', 'sequence'),
    'model_invocations': rows('model_invocations', 'start_sequence'),
    'model_outputs': rows('model_outputs', 'sequence'),
    'tool_invocations': rows('tool_invocations', 'prepared_sequence'),
    'tool_changes': rows('tool_changes', 'sequence'),
    'rejected_proposals': rows('rejected_proposals', 'sequence'),
  };
}

final class EvidenceEnvironmentChannel implements AdeleStreamChannel {
  EvidenceEnvironmentChannel(this.source);
  final Directory source;
  int calls = 0;
  int shellDescriptions = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    if (method == environmentProviderServiceDescribeShellId) {
      shellDescriptions++;
      throw const PluginRemoteFailure(
        code: environmentShellUnavailableCode,
        message: 'This fixture supports direct processes, not shell commands.',
        declaredFailureType: environmentFailureTypeId,
      );
    }
    expect(method, environmentProviderServiceEstablishId);
    return {'providerState': <String, Object?>{}, 'initialState': null};
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) async* {
    expect(method, environmentProviderServiceRunForegroundProcessId);
    final request = jsonMap(payload['request']);
    expect(request['relativeWorkingDirectory'], '');
    calls++;
    // Only the Environment adapter is local: Command admission, capture, sealing,
    // and evaluator collection use the real AOT backends and Project storage.
    final result = await Process.run(
      request['program']! as String,
      List<String>.from(request['arguments']! as List),
      workingDirectory: source.path,
    ).timeout(Duration(seconds: request['timeoutSeconds']! as int));
    for (final (stream, text) in [
      ('stdout', result.stdout as String),
      ('stderr', result.stderr as String),
    ]) {
      for (var start = 0; start < text.length;) {
        var end = start + environmentProcessTextLimit;
        if (end > text.length) end = text.length;
        if (end < text.length &&
            text.codeUnitAt(end - 1) >= 0xd800 &&
            text.codeUnitAt(end - 1) <= 0xdbff) {
          end--;
        }
        yield {
          'kind': 'output',
          'output': {'stream': stream, 'text': text.substring(start, end)},
          'completed': null,
        };
        start = end;
      }
    }
    yield {
      'kind': 'completed',
      'output': null,
      'completed': {
        'termination': 'exited',
        'exitCode': result.exitCode,
        'stdoutTruncated': false,
        'stderrTruncated': false,
      },
    };
  }
}

final class EvidenceModel implements ModelPort {
  EvidenceModel(this.answer, {this.withTools = false, this.commandArguments});
  final String answer;
  final bool withTools;
  final Map<String, Object?>? commandArguments;
  int calls = 0;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    final propose = withTools && ++calls == 1;
    if (!withTools) calls++;
    if (propose) {
      yield ModelObservationEvent(
        invocationId: request.invocationId,
        observation: ModelTextDeltaObservation('not retained as an output'),
      );
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelNativeOutput(
          providerNativeMetadata: ModelNativeEnvelope(
            kind: 'fixture.native',
            compatibility: {'secret': opaque},
            data: {'opaque': opaque},
          ),
          presentation: ModelNativePresentation(
            kind: 'fixture.summary',
            compactText: 'Safe native summary',
            data: {'summary': 'Retained presentation'},
          ),
        ),
      );
      for (final alias in [
        commandArguments == null ? 'evidence_tool' : 'run_command',
        'unknown_tool',
      ]) {
        yield ModelOutputItemCompleted(
          invocationId: request.invocationId,
          item: ModelToolProposalOutput(
            ProviderToolProposal(
              providerCallId: 'call-$alias',
              alias: alias,
              arguments: commandArguments ?? const {'value': 7},
            ),
          ),
        );
      }
    } else {
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput(answer),
      );
    }
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(
        effectiveModel: 'deterministic-session-evidence',
        providerResponseId: 'response-$calls',
        usage: propose
            ? ModelUsage(
                inputTokens: 0,
                cacheReadTokens: 0,
                providerDetails: {'knownZero': true},
              )
            : null,
        providerNativeState: propose
            ? ModelNativeEnvelope(
                kind: 'fixture.state',
                compatibility: {'secret': opaque},
                data: {'opaque': opaque},
              )
            : null,
      ),
    );
  }
}

final class EvidenceTool implements ToolExecutable {
  EvidenceTool({this.canonicalArguments, this.hostData = const {'value': 7}});

  final CanonicalToolArguments? canonicalArguments;
  final Map<String, Object?> hostData;

  @override
  void validateBinding() {}
  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> arguments) =>
      canonicalArguments ?? CanonicalToolArguments(arguments);
  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async => EffectDescription(
    effects: const [ToolEffect.resourceInspection],
    targets: const [],
    summary: 'Deterministic read-only fixture',
  );
  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    yield ToolExecutionProgress(ToolProgress(content: 'Fixture progress'));
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Tool result.',
        hostData: hostData,
      ),
    );
  }
}
