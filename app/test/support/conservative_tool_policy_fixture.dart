import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/tool_authorization_policy_composer.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_tool_authorization.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../tools/backend_artifacts.dart';
import 'backend_test_sdk.dart';

const policyPluginId = 'dev.adele.plugin.conservative-tool-policy';
const policyExtensionId = '$policyPluginId.authorization';
final policyEnabled = SettingId('$policyPluginId.enabled');
final policyRunId = RunId('policy-parity');
final policyModelId = ProviderId('dev.adele.test.policy-model');

enum StockPolicy { absent, enabled, disabled }

/// Compiled once per suite; no runtime or live registrations are shared.
final class PolicyArtifacts {
  PolicyArtifacts._(
    this.installations,
    this._emptyInstallations,
    this.hostArtifact,
    this.aotRuntime,
  );

  final Directory installations;
  final Directory _emptyInstallations;
  final File hostArtifact;
  final String aotRuntime;

  static Future<PolicyArtifacts> prepare(Directory repository) async {
    final artifacts = await Directory.systemTemp.createTemp(
      'adele-stock-policy-',
    );
    addTearDown(() => artifacts.delete(recursive: true));
    final installations = Directory.fromUri(
      artifacts.uri.resolve('installations/'),
    );
    final emptyInstallations = await Directory.fromUri(
      artifacts.uri.resolve('empty/'),
    ).create();
    final sdk = backendTestSdk();
    final hostArtifact = File.fromUri(artifacts.uri.resolve('host.aot'));
    final backend = File.fromUri(
      installations.uri.resolve('conservative-tool-policy/backend.aot'),
    );
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: hostArtifact,
      ),
      (
        entrypoint:
            'plugins/conservative_tool_policy/packages/backend/bin/conservative_tool_policy_backend.dart',
        artifact: backend,
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: 'stock-policy-integration',
      );
    }
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: backend.parent,
      pluginId: policyPluginId,
      displayName: 'Conservative Tool Policy',
      backend: true,
    );
    return PolicyArtifacts._(
      installations,
      emptyInstallations,
      hostArtifact,
      sdk.aotRuntime,
    );
  }

  Future<PolicyFixture> createRuntime() async {
    final runtime = AdeleRuntime(maxModelInvocations: 2);
    addTearDown(runtime.close);
    final chat = ChatStrategyPlugin();
    addTearDown(chat.activate(runtime.extensions).close);
    final tool = PolicyTool();
    final channels = PolicyChannels();
    addTearDown(
      runtime.extensions
          .register(
            point: modelToolContributions,
            id: ExtensionId('dev.adele.test.policy-tool'),
            value: tool,
          )
          .close,
    );
    for (final provider in [
      ProviderDescriptor(
        id: policyModelId,
        capability: modelProviderCapability,
        pluginId: 'dev.adele.test.model',
        displayName: 'Local deterministic model',
        serviceId: modelProviderServiceId,
      ),
      ProviderDescriptor(
        id: ProviderId('dev.adele.test.environment'),
        capability: environmentProviderCapability,
        pluginId: 'dev.adele.test.environment',
        displayName: 'Fixture Environment',
        serviceId: environmentProviderServiceId,
      ),
    ]) {
      addTearDown(
        runtime.registry
            .register(
              provider: provider,
              endpoint: AdeleRequestChannelEndpoint(
                channel: channels,
                serviceId: provider.serviceId,
                isAvailable: () => true,
              ),
            )
            .close,
      );
    }
    final project = runtime.lifecycle.createProject(
      Uri.parse('file:///fixture'),
    );
    final task = await runtime.lifecycle.createTask(
      projectId: project.id,
      title: 'Stock authorization',
    );
    final session = runtime.lifecycle.createSession(
      taskId: task.task.id,
      strategyId: chatStrategyId,
    );
    return PolicyFixture._(this, runtime, chat, session, tool, channels);
  }
}

/// One canonical Session, with its own runtime, native Chat and substitutes.
final class PolicyFixture {
  PolicyFixture._(
    this._artifacts,
    this.runtime,
    this.chat,
    this.session,
    this.tool,
    this.channels,
  );

  final PolicyArtifacts _artifacts;
  final AdeleRuntime runtime;
  final ChatStrategyPlugin chat;
  final Session session;
  final PolicyTool tool;
  final PolicyChannels channels;

  Future<ApplicationPluginBootstrap> start({
    StockPolicy stock = StockPolicy.enabled,
    ApplicationPluginBootstrap? bootstrap,
    Future<PreparedSettingsSnapshot> Function(PreparedPluginCatalog)?
    loadSettings,
  }) async {
    final installed = stock != StockPolicy.absent;
    final plugins = bootstrap ?? runtime.plugins;
    plugins.configureSettingsLoader(
      loadSettings ??
          (catalog) async => PreparedSettingsSnapshot.resolve(
            catalog,
            globalOverrides: {
              if (stock == StockPolicy.disabled) policyEnabled: false,
            },
          ),
    );
    await plugins.start(
      installationRoot:
          (installed
                  ? _artifacts.installations
                  : _artifacts._emptyInstallations)
              .path,
      dartaotruntimeExecutable: _artifacts.aotRuntime,
      hostArtifactPath: _artifacts.hostArtifact.path,
      startupArguments: const {},
    );
    expect(plugins.state, ApplicationPluginState.ready);
    expect(plugins.catalog!.issues, isEmpty);
    expect(plugins.backends, hasLength(installed ? 1 : 0));
    if (installed) {
      final backend = plugins.backends.single;
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
      expect(backend.installation.metadata.id.value, policyPluginId);
      expect(backend.installation.authorizationPolicies, [
        ExtensionId(policyExtensionId),
      ]);
      expect(backend.installation.authorizationPolicyEnabledSettings, {
        ExtensionId(policyExtensionId): policyEnabled,
      });
      expect(plugins.expectedToolAuthorizationPolicies, {
        if (stock == StockPolicy.enabled)
          backend.installation: [ExtensionId(policyExtensionId)],
      });
      expect(backend.installation.frontend, isNull);
      expect(
        backend.installation.backendArtifactUri!.path,
        endsWith('/installations/conservative-tool-policy/backend.aot'),
      );
      expect(backend.connection!.capabilityExposures, isEmpty);
      expect(backend.connection!.extensionExposures.map((e) => e.toMap()), [
        if (stock == StockPolicy.enabled)
          {
            'extensionPointId': toolAuthorizationPolicies.value,
            'extensionId': policyExtensionId,
            'serviceId': remoteToolAuthorizationPolicyServiceId,
            'configurationContext': 'default',
            'metadata': {'routeId': 'conservative'},
          },
      ]);
      expect(
        runtime.extensions
            .discover(toolAuthorizationPolicies)
            .where((binding) => binding.id.value == policyExtensionId),
        hasLength(stock == StockPolicy.enabled ? 1 : 0),
      );
    } else {
      expect(plugins.host, isNull);
      expect(plugins.expectedToolAuthorizationPolicies, isEmpty);
      expect(runtime.extensions.discover(toolAuthorizationPolicies), isEmpty);
    }
    return plugins;
  }

  Future<ToolInvocation> resolve() async {
    final result = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('policy-invocation'),
      proposal: ProviderToolProposal(
        providerCallId: 'proposal',
        alias: 'harmless_read',
        arguments: const {'command': '  echo harmless  ', 'ignored': true},
      ),
      tools: MaterializedToolSet([
        MaterializedTool(
          definition: tool.definition,
          modelDefinition: tool.modelDefinition,
          executable: tool,
        ),
      ]),
      runId: policyRunId,
      sessionId: session.id,
    );
    return (result as ResolvedToolProposal).invocation;
  }

  ToolAuthorizationPolicyComposer composer({
    ApplicationPluginBootstrap? plugins,
  }) => ToolAuthorizationPolicyComposer(
    extensions: runtime.extensions,
    plugins: plugins ?? runtime.plugins,
    lifecycle: runtime.lifecycle,
    session: session,
    runId: policyRunId,
  );
}

EffectDescription policyEffects(
  Iterable<ToolEffect> effects, [
  EffectUncertainty uncertainty = EffectUncertainty.none,
]) => EffectDescription(
  effects: effects,
  targets: [
    EffectTarget(
      uri: Uri.parse('file:///source.dart'),
      scope:
          effects.contains(ToolEffect.fileRead) ||
              effects.contains(ToolEffect.fileMutation)
          ? FileSystemScope.workspace
          : null,
    ),
  ],
  summary: 'Read workspace files only.',
  uncertainty: uncertainty,
);

final class PolicyTool implements ModelToolContribution, ToolExecutable {
  final definition = ToolDefinition(
    id: ToolId('dev.adele.test.read'),
    description: 'Read only',
  );
  final modelDefinition = ModelToolDefinition(
    alias: 'harmless_read',
    description: 'Read only',
    argumentsSchema: const {'type': 'object'},
  );
  EffectDescription effects = policyEffects([ToolEffect.fileRead]);
  int executions = 0;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async => [
    ToolRegistration(
      definition: definition,
      modelDefinition: modelDefinition,
      executable: this,
    ),
  ];

  @override
  void validateBinding() {}

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> arguments) =>
      CanonicalToolArguments({
        'command': (arguments['command']! as String).trim(),
      });

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async => effects;

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    expect(arguments.snapshot, {'command': 'echo harmless'});
    executions++;
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Executed fixture operation.',
      ),
    );
  }
}

// Only product establishment and deterministic model output are substituted.
// Policy transport/bootstrap, Chat sequencing, and host authorization are real.
final class PolicyChannels implements AdeleStreamChannel {
  int environmentRequests = 0;
  final modelRequests = <Map<String, Object?>>[];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    expect(method, environmentProviderServiceEstablishId);
    environmentRequests++;
    return {'providerState': <String, Object?>{}, 'initialState': null};
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) async* {
    expect(method, modelProviderServiceInvokeId);
    modelRequests.add(payload['request']! as Map<String, Object?>);
    if (modelRequests.length == 1) {
      yield {
        'kind': 'output',
        'observation': null,
        'terminal': null,
        'output': {
          'kind': 'toolProposal',
          'text': null,
          'toolProposal': {
            'callId': 'proposal',
            'name': 'harmless_read',
            'arguments': {'command': '  echo harmless  ', 'ignored': true},
          },
          'itemId': 'proposal',
          'nativeMetadata': null,
          'nativePresentation': null,
        },
      };
    } else {
      yield {
        'kind': 'output',
        'observation': null,
        'terminal': null,
        'output': {
          'kind': 'text',
          'text': 'Tool outcome received.',
          'toolProposal': null,
          'itemId': 'answer',
          'nativeMetadata': null,
          'nativePresentation': null,
        },
      };
    }
    yield {
      'kind': 'terminal',
      'observation': null,
      'output': null,
      'terminal': {
        'settlement': 'completed',
        'incompleteReason': null,
        'failure': null,
        'providerStopReason': 'stop',
        'usage': null,
        'effectiveModel': 'fixture-model',
        'responseId': 'fixture-response',
        'requestId': null,
        'nativeState': null,
        'affinityState': null,
        'replayScope': null,
      },
    };
  }
}
