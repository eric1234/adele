import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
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
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/fixed_tool_policy.dart';
import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/prepared_git_search.dart';
import '../../test/support/remote_search_fixture.dart';
import 'support/source_coding_live_test_support.dart';
import 'support/source_read_evidence_test_support.dart';

const String _gitPluginId = 'dev.adele.plugin.git';
const String _gitEnvironmentProviderId = 'dev.adele.environment.git-worktree';
const String _agentsMdPluginId = 'dev.adele.plugin.agents-md';
const String _sourceRelativePath = sourceCodingSettingsPath;
const String _transientSourceRelativePath =
    'plugins/source_editor/transient_source_fixture.txt';
const String _transientSourceContent = 'transient ADELE content \u{1f642}\n';

void main() {
  late String repository;
  late String dartaotruntime;
  late File hostArtifact;
  late File gitArtifact;
  late File agentsMdArtifact;
  late File searchToolsArtifact;
  late File filesystemToolsArtifact;
  late File commandToolsArtifact;
  late File chatStrategyArtifact;

  setUpAll(() async {
    repository = Directory.current.parent.path;
    final Directory artifacts = Directory(
      '$repository/.dart_tool/adele/integration/phase-v-a4-search-read',
    )..createSync(recursive: true);
    final String dart = _dartExecutable();
    dartaotruntime =
        '${File(dart).parent.path}/${Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime'}';
    hostArtifact = File('${artifacts.path}/host.aot');
    gitArtifact = File('${artifacts.path}/git.aot');
    agentsMdArtifact = File('${artifacts.path}/agents-md.aot');
    searchToolsArtifact = File('${artifacts.path}/search-tools.aot');
    filesystemToolsArtifact = File('${artifacts.path}/filesystem-tools.aot');
    commandToolsArtifact = File('${artifacts.path}/command-tools.aot');
    chatStrategyArtifact = File('${artifacts.path}/chat-strategy.aot');
    await Future.wait<void>(<Future<void>>[
      _compile(
        dart,
        '$repository/plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
        chatStrategyArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/packages/plugin_backend_host/bin/adele_backend_host.dart',
        hostArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/plugins/git/packages/backend/bin/'
        'git_backend.dart',
        gitArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/plugins/agents_md/packages/backend/bin/agents_md_backend.dart',
        agentsMdArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/plugins/search_tools/packages/backend/bin/search_tools_backend.dart',
        searchToolsArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/plugins/filesystem_tools/packages/backend/bin/filesystem_tools_backend.dart',
        filesystemToolsArtifact.path,
        repository,
      ),
      _compile(
        dart,
        '$repository/plugins/command_tools/packages/backend/bin/command_tools_backend.dart',
        commandToolsArtifact.path,
        repository,
      ),
    ]);
  });

  test(
    'normal prepared runtime retains remote AGENTS, Search, Filesystem and Command with canonical Session authority',
    () async {
      final topology = await SourceCodingLiveHarness.start(
        artifacts: SourceCodingLiveArtifacts(
          repository: repository,
          dartAotRuntime: dartaotruntime,
          hostArtifact: hostArtifact,
          backends: {
            chatStrategyPluginId.value: chatStrategyArtifact,
            _gitPluginId: gitArtifact,
            _agentsMdPluginId: agentsMdArtifact,
            'dev.adele.plugin.command-tools': commandToolsArtifact,
            'dev.adele.plugin.search-tools': searchToolsArtifact,
            'dev.adele.plugin.filesystem-tools': filesystemToolsArtifact,
          },
        ),
        identity: 'topology',
        taskTitle: 'Establish a canonical development Session',
        maxModelInvocations: 3,
        enableCommandTools: true,
      );
      addTearDown(topology.close);
      final source = topology.projectSource;

      expect(topology.registry, same(topology.runtime.registry));
      expect(topology.lifecycle, same(topology.runtime.lifecycle));
      expect(topology.store, same(topology.runtime.store));
      expect(topology.contextComposer, same(topology.runtime.contextComposer));
      expect(topology.chatSession, isA<ChatSessionServiceClient>());
      expect(topology.runtime.plugins.host, same(topology.host));
      expect(topology.runtime.plugins.catalog!.installations, hasLength(6));
      final agentsMdBinding = topology.runtime.extensions
          .discover(inferenceContextSources)
          .single;
      expect(agentsMdBinding.id.value, '$_agentsMdPluginId.instructions');
      expect(agentsMdBinding.validate, returnsNormally);
      expect(
        agentsMdBinding.value.failureMode,
        InferenceContextFailureMode.required,
      );
      expect(topology.sessionId, topology.session.id);
      expect(topology.session.taskId, topology.task.id);
      expect(topology.session.strategyId, chatStrategyId);
      expect(
        topology.store.session(topology.sessionId),
        same(topology.session),
      );
      expect(
        topology.store.requireSessionAuthority(topology.sessionId),
        same(topology.authority),
      );
      expect(topology.authority.sessionId, topology.session.id);
      expect(topology.authority.taskId, topology.session.taskId);
      expect(topology.authority.environmentId, topology.environment.id);
      final ResolvedOrchestrationStrategy strategy = topology.lifecycle
          .resolveSessionStrategy(topology.sessionId);
      expect(strategy.strategyId, topology.session.strategyId);
      expect(strategy.validateBinding, returnsNormally);
      final MaterializedToolSet tools = topology.catalog.materialize();
      expect(
        tools.tools.map((MaterializedTool tool) => tool.modelDefinition.alias),
        <String>[
          'run_command',
          'search_command_output',
          'search',
          'glob',
          'read_file',
          'apply_patch',
          'create_file',
          'delete_file',
        ],
      );

      // Both trees sort before plugins/. A root search must still reach the
      // declaration, not stop on binary reads or fill with ignored matches.
      final taskRoot = topology.taskWorktreePath;
      final discoveryRoot = '$taskRoot/glob-fixture';
      await Directory('$taskRoot/assets').create();
      await Directory('$discoveryRoot/dependencies').create(recursive: true);
      await File('$taskRoot/.gitignore').writeAsString('dependencies/\n');
      for (var i = 0; i <= environmentContentSearchLimit; i++) {
        await File('$taskRoot/assets/$i.bin').writeAsBytes([0, 255, i]);
        await File(
          '$discoveryRoot/dependencies/$i.txt',
        ).writeAsString('$sourceCodingSettingId dependency\n');
      }
      await Directory('$discoveryRoot/nested').create(recursive: true);
      await File('$discoveryRoot/source.dart').writeAsString('source');
      await File('$discoveryRoot/nested/child.dart').writeAsString('child');
      await Link('$discoveryRoot/link').create('nested');
      await Link('$discoveryRoot/alias.dart').create('source.dart');
      final glob = tools.byAlias('glob')!;
      expect(glob.definition.id.value, 'dev.adele.plugin.search-tools.glob');
      var discoveryInvocation = 0;
      Future<ToolOutcome> discover(
        String pattern, {
        bool includeIgnored = false,
        int? limit,
      }) async {
        final invocation = await resolveSearch(
          tools,
          topology.sessionId,
          {
            'pattern': pattern,
            if (includeIgnored) 'includeIgnored': true,
            'limit': ?limit,
          },
          alias: 'glob',
          runId: RunId('run-glob-${++discoveryInvocation}'),
        );
        expect(invocation.canonicalArguments, {
          'path': '',
          'pattern': pattern,
          'includeIgnored': includeIgnored,
          'limit': ?limit,
        });
        return executeResolvedSearch(invocation);
      }

      final globOutcome = await discover('glob-fixture/*');
      expect(globOutcome.disposition, ToolOutcomeDisposition.success);
      expect(globOutcome.hostData['path'], '');
      expect(
        globOutcome.modelContent,
        startsWith('Glob results:\nScope: root\nPattern: "glob-fixture/*"\n'),
      );
      expect(globOutcome.hostData['matches'], [
        {'path': 'glob-fixture/source.dart', 'kind': 'file'},
      ]);
      expect(globOutcome.hostData['coverage'], 'complete');
      expect(
        globOutcome.hostData['environmentId'],
        topology.environment.id.value,
      );
      expect(globOutcome.hostData['truncated'], false);
      final aliasListing = await topology.environmentMaterialization.provider
          .readDirectory(topology.environment.id, 'glob-fixture/link');
      expect(
        aliasListing.entries.single.relativePath,
        'glob-fixture/link/child.dart',
      );
      for (final pattern in ['glob-fixture/link/*', 'glob-fixture/link/**']) {
        final blocked = await discover(pattern);
        expect(blocked.disposition, ToolOutcomeDisposition.success);
        expect(blocked.hostData['matches'], isEmpty);
        expect(blocked.hostData['coverage'], 'complete');
        expect(blocked.hostData['truncated'], false);
      }
      final recursive = await discover('glob-fixture/**');
      expect(recursive.hostData['matches'], [
        {'path': 'glob-fixture/nested/child.dart', 'kind': 'file'},
        {'path': 'glob-fixture/source.dart', 'kind': 'file'},
      ]);
      final limited = await discover('glob-fixture/**', limit: 1);
      expect(limited.hostData['limit'], 1);
      expect(limited.hostData['coverage'], 'matchLimit');
      expect(limited.hostData['matches'], hasLength(1));
      expect(limited.modelContent, contains('match limit (1)'));
      const ignored = 'glob-fixture/dependencies/0.txt';
      final override = await discover(ignored, includeIgnored: true);
      expect(override.hostData['matches'], [
        {'path': ignored, 'kind': 'file'},
      ]);
      final ignoredContent = await executeSearch(
        tools,
        topology.sessionId,
        pattern: sourceCodingSettingId,
        path: ignored,
        includeIgnored: true,
      );
      expect(ignoredContent.hostData['matches'], [
        {
          'path': ignored,
          'lineNumber': 1,
          'snippet': '$sourceCodingSettingId dependency',
        },
      ]);
      expect(
        ignoredContent.modelContent,
        contains('Project ignores: disabled.'),
      );

      const String taskGuidance = 'Use the Session-authorized Task source.\n';
      await File(
        '${source.path}/AGENTS.md',
      ).writeAsString('Wrong Project guidance.');
      await File(
        '${topology.taskWorktreePath}/AGENTS.md',
      ).writeAsString(taskGuidance);
      final EnvironmentTextFile guidance = await topology
          .environmentMaterialization
          .provider
          .readFile(topology.environment.id, 'AGENTS.md');
      expect(
        (await topology.chatSession.snapshot(topology.sessionId.value)).entries,
        isEmpty,
      );
      final _SearchReadModel model = _SearchReadModel();
      final result = await topology.run(
        identity: 'topology',
        userPrompt: 'Locate and read the Source Editor folding declaration.',
        developmentInstructions:
            'Inspect source through the authorized Environment.',
        model: model,
      );
      expectSuccessfulSourceCodingRun(
        result: result,
        authority: topology.authority,
      );
      expect(result.session.entries, hasLength(2));
      final search = sourceCodingToolAttempts(
        result.run.journal.records,
        'search',
      ).single;
      expect(search.prepared.invocation.canonicalArguments, {
        'pattern': sourceCodingSettingId,
        'path': '',
        'includeIgnored': false,
        'limit': 1,
      });
      expect(search.outcome.hostData['limit'], 1);
      expect(search.outcome.hostData['coverage'], 'complete');
      expect(search.outcome.hostData['retainedCount'], 1);
      expect(search.outcome.hostData, isNot(contains('context')));
      expect(search.outcome.hostData, isNot(contains('contextLines')));
      expect(search.outcome.hostData, isNot(contains('contextIncomplete')));
      expect(model.discoveredPath, _sourceRelativePath);
      expect(model.receivedRealSource, isTrue);
      expect(model.requests, hasLength(3));
      for (final SemanticModelRequest request in model.requests) {
        final InferenceContextSourceResult source =
            request.context.sourceResults.single;
        expect(source.sourceId, agentsMdBinding.id);
        expect(source.failureMode, InferenceContextFailureMode.required);
        expect(source.status, InferenceContextSourceStatus.contributed);
        expect(source.materials.last.text, taskGuidance);
        expect(source.materials.last.revision, guidance.revision);
        expect(
          renderInferenceInstructions(request.context),
          isNot(contains('Wrong Project guidance.')),
        );
      }

      // Registration retirement follows the asynchronous termination signal.
      final agentsMdRetired = topology.runtime.extensions.changes.firstWhere(
        (_) => topology.runtime.extensions
            .discover(inferenceContextSources)
            .isEmpty,
      );
      await topology.host.stopPlugin(_agentsMdPluginId);
      await agentsMdRetired.timeout(const Duration(seconds: 10));
      expect(topology.host.isClosed, isFalse);
      expect(agentsMdBinding.validate, throwsA(isA<StaleExtensionBinding>()));
      expect(
        () => agentsMdBinding.value,
        throwsA(isA<StaleExtensionBinding>()),
      );
      expect(
        topology.runtime.extensions.discover(inferenceContextSources),
        isEmpty,
        reason:
            'A terminated backend must not activate an in-process fallback.',
      );
      expect(strategy.validateBinding, returnsNormally);
      for (final MaterializedTool tool in tools.tools) {
        expect(tool.executable.validateBinding, returnsNormally);
      }
      expect(
        topology.registry.providersFor(environmentProviderCapability),
        hasLength(1),
      );
      expect(
        model.requests.last.context.sourceResults.single.materials.last.text,
        taskGuidance,
      );

      await topology.close();

      expect(topology.host.isClosed, isTrue);
      expect(
        topology.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      expect(
        topology.runtime.extensions.discover(modelToolContributions),
        isEmpty,
      );
      expect(
        topology.runtime.extensions.discover(inferenceContextSources),
        isEmpty,
      );
      expect(agentsMdBinding.validate, throwsA(isA<StaleExtensionBinding>()));
      expect(strategy.validateBinding, throwsA(isA<StaleExtensionBinding>()));
      for (final MaterializedTool tool in tools.tools) {
        expect(
          tool.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
      }
      expect(
        () => topology.lifecycle.resolveSessionStrategy(topology.sessionId),
        throwsA(isA<OrchestrationStrategyUnavailable>()),
      );
      expect(
        topology.store.session(topology.sessionId),
        same(topology.session),
      );
      expect(topology.session.strategyId, chatStrategyId);
    },
    skip: stockSearchSkipReason,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'agent answers a usage question from one Git search with context and no read_file',
    () async {
      const identity = 'search-usage';
      final topology = await SourceCodingLiveHarness.start(
        artifacts: SourceCodingLiveArtifacts(
          repository: repository,
          dartAotRuntime: dartaotruntime,
          hostArtifact: hostArtifact,
          backends: {
            chatStrategyPluginId.value: chatStrategyArtifact,
            _gitPluginId: gitArtifact,
            'dev.adele.plugin.search-tools': searchToolsArtifact,
            'dev.adele.plugin.filesystem-tools': filesystemToolsArtifact,
          },
        ),
        identity: identity,
        taskTitle: 'Inspect Source Editor usage',
        maxModelInvocations: 2,
      );
      addTearDown(topology.close);
      const path = 'plugins/source_editor/usage.dart';
      await File('${topology.taskWorktreePath}/$path').writeAsString(
        'void showSettings() {\n'
        '  openSourceEditor(\n'
        '    mode: EditorMode.preview,\n'
        '  );\n'
        '}\n',
      );
      final result = await topology.run(
        identity: identity,
        userPrompt: 'Which mode does showSettings pass to openSourceEditor?',
        developmentInstructions: 'Answer from the Task source.',
        model: _SearchUsageModel(),
      );

      final run = result.run;
      expect(run.state, RunState.completed, reason: run.failure?.toString());
      final events = run.journal.records.map((record) => record.event);
      final invocation = events
          .whereType<ToolInvocationPrepared>()
          .single
          .invocation;
      expect(
        invocation.tool.definition.id.value,
        'dev.adele.plugin.search-tools.search',
      );
      expect(invocation.canonicalArguments, {
        'path': 'plugins/source_editor',
        'pattern': r'openSourceEditor\(',
        'includeIgnored': false,
        'limit': 1,
        'context': 1,
      });
      expect(
        events.whereType<ToolExecutionStarted>().single.invocationId,
        invocation.id,
      );
      final completed = events.whereType<ToolExecutionCompleted>().single;
      expect(completed.invocationId, invocation.id);
      expect(completed.outcome.disposition, ToolOutcomeDisposition.success);
      final data = completed.outcome.hostData;
      expect(data['environmentId'], topology.authority.environmentId.value);
      expect(data['engine'], 'ripgrep');
      expect(data['matches'], [
        {'path': path, 'lineNumber': 2, 'snippet': '  openSourceEditor('},
      ]);
      expect(data['retainedCount'], 1);
      expect(data['coverage'], 'complete');
      expect(data['truncated'], false);
      expect(data['context'], 1);
      expect(data['contextIncomplete'], false);
      expect(data['contextLines'], [
        {'matchIndex': 0, 'lineNumber': 1, 'snippet': 'void showSettings() {'},
        {
          'matchIndex': 0,
          'lineNumber': 3,
          'snippet': '    mode: EditorMode.preview,',
        },
      ]);
      expect(
        completed.outcome.modelContent,
        'Search results:\nScope: "plugins/source_editor"\nProject ignores: applied.\n'
        'File: "$path"\n1- "void showSettings() {"\n2: "  openSourceEditor("\n'
        '3- "    mode: EditorMode.preview,"\nComplete.',
      );
      expect(result.session.entries.last.role, 'assistant');
      expect(result.session.entries.last.content, 'EditorMode.preview');
    },
    skip: stockSearchSkipReason,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'agent searches then reads real source through remote Search and Environment generations',
    () async {
      final Directory container = await Directory.systemTemp.createTemp(
        'adele-session-environment-read-',
      );
      addTearDown(() async {
        if (await container.exists()) await container.delete(recursive: true);
      });
      final Directory source = Directory('${container.path}/source');
      final String expectedSource = await _createSourceRepository(
        repository: repository,
        source: source,
      );
      final PluginBackendHost host = await PluginBackendHost.start(
        dartaotruntimeExecutable: dartaotruntime,
        hostArtifactPath: hostArtifact.path,
      );
      addTearDown(() async {
        if (!host.isClosed) await host.close(graceful: false);
      });
      final CapabilityRegistry registry = CapabilityRegistry();
      final ProviderId providerId = ProviderId(_gitEnvironmentProviderId);
      late final PluginCapabilityActivation environmentGenerationA;
      final InMemoryProductStore store = InMemoryProductStore();
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      final ExtensionRegistration strategyActivation = chat.activate(
        extensions,
      );
      addTearDown(strategyActivation.close);
      final ProductLifecycleCoordinator lifecycle =
          ProductLifecycleCoordinator.generated(
            store: store,
            registry: registry,
            extensions: extensions,
            ids: const _IntegrationIds('session-environment-read'),
            captureEstablishmentOwner: (binding) =>
                _establishmentOwner(environmentGenerationA, binding),
          );
      addTearDown(lifecycle.close);
      environmentGenerationA = await _startGeneration(
        host: host,
        registry: registry,
        lifecycle: lifecycle,
        artifact: gitArtifact,
        providerId: providerId,
      );
      addTearDown(environmentGenerationA.close);
      final Project project = lifecycle.createProject(source.uri);
      final TaskCreationResult created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Read real ADELE source',
        providerId: providerId,
      );
      final EnvironmentMaterialization materializationA = lifecycle
          .environmentRuntime
          .currentMaterialization(created.environment.id)!;
      final Session session = lifecycle.createSession(
        taskId: created.task.id,
        strategyId: chatStrategyId,
      );
      final SessionId sessionId = session.id;
      final SessionEnvironmentAuthority authority = store
          .requireSessionAuthority(sessionId);
      final PluginBackendActivation filesystemActivation =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.filesystem-tools',
              artifactUri: filesystemToolsArtifact.uri,
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(filesystemActivation.close);
      final PluginBackendActivation searchGenerationA =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.search-tools',
              artifactUri: searchToolsArtifact.uri,
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(searchGenerationA.close);
      final ToolCatalog catalogA = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      final MaterializedTool readFileA = catalogA.materialize().byAlias(
        'read_file',
      )!;
      final MaterializedTool searchA = catalogA.materialize().byAlias(
        'search',
      )!;
      final ChatSessionState history = chat.sessions.obtain(sessionId)
        ..instructions =
            'Search for and read the requested source before answering.'
        ..appendUserMessage('Inspect the maintained code folding declaration.');
      final model = _SearchReadModel(scope: './plugins//source_editor/');
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            maxModelInvocations: 8,
            lifecycle: lifecycle,
            sessionId: sessionId,
            runId: RunId('run-environment-read'),
            contextComposer: InferenceContextComposer(extensions),
            model: model,
            toolCatalog: catalogA,
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );
      addTearDown(strategy.close);
      final AgentRun run = strategy.run;

      await strategy.start();

      expect(run.state, RunState.completed, reason: run.failure?.toString());
      expect(authority.environmentId, created.environment.id);
      expect(model.invocations, 3);
      expect(model.receivedRealSource, isTrue);
      expect(model.discoveredPath, _sourceRelativePath);
      expect(strategy.lastToolOutcome?.hostData['text'], expectedSource);
      expect(
        history.snapshot().entries.last.content,
        allOf(contains(_sourceRelativePath), contains('false')),
      );

      await searchGenerationA.close();
      expect(searchGenerationA.connection.isClosed, isTrue);
      expect(host.isClosed, isFalse);
      expect(
        searchA.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(readFileA.executable.validateBinding, returnsNormally);
      final ToolCatalog inactiveCatalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      expect(
        inactiveCatalog.materialize().tools.map(
          (tool) => tool.modelDefinition.alias,
        ),
        <String>['read_file', 'apply_patch', 'create_file', 'delete_file'],
      );

      final PluginBackendActivation searchGenerationB =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.search-tools',
              artifactUri: searchToolsArtifact.uri,
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(searchGenerationB.close);
      expect(
        searchGenerationB.connection,
        isNot(same(searchGenerationA.connection)),
      );
      final ToolCatalog pluginGenerationBCatalog =
          await buildModelToolCatalogForSession(
            sessionId: sessionId,
            environmentRuntime: lifecycle.environmentRuntime,
            extensions: extensions,
          );
      final pluginGenerationBTools = pluginGenerationBCatalog.materialize();
      final searchB = pluginGenerationBTools.byAlias('search')!;
      expect(searchB.executable.validateBinding, returnsNormally);
      expect(
        searchA.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        (await _executeSearch(
          pluginGenerationBTools,
          sessionId,
        )).hostData['matches'],
        isNotEmpty,
      );

      await environmentGenerationA.close();
      expect(
        searchB.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        readFileA.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      final PluginCapabilityActivation environmentGenerationB =
          await _startGeneration(
            host: host,
            registry: registry,
            lifecycle: lifecycle,
            artifact: gitArtifact,
            providerId: providerId,
          );
      addTearDown(environmentGenerationB.close);
      expect(
        readFileA.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );

      final ToolCatalog catalogB = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      final EnvironmentMaterialization materializationB = lifecycle
          .environmentRuntime
          .currentMaterialization(created.environment.id)!;
      final restoredTools = catalogB.materialize();
      final readFileB = restoredTools.byAlias('read_file')!;
      const String siblingPath = 'plugins/source_editor/scope-decoy.txt';
      final String worktreePath = gitWorktreeFixturePath(
        store.project(project.id)!,
        materializationB.environment,
      );
      await File(
        '$worktreePath/$siblingPath',
      ).writeAsString('$sourceCodingSettingId decoy\n');
      final ToolOutcome restoredSearch = await _executeSearch(
        restoredTools,
        sessionId,
      );

      expect(materializationB, isNot(same(materializationA)));
      expect(materializationB.environment.id, materializationA.environment.id);
      expect(restoredSearch.disposition, ToolOutcomeDisposition.success);
      expect(restoredSearch.hostData['path'], 'plugins/source_editor');
      final ToolOutcome missingScope = await _executeSearch(
        restoredTools,
        sessionId,
        path: 'missing-directory',
      );
      expect(missingScope.disposition, ToolOutcomeDisposition.failure);
      expect(missingScope.failureKind, ToolFailureKind.domain);
      expect(missingScope.hostData['path'], 'missing-directory');
      expect(missingScope.hostData['code'], 'not_found');
      expect(
        missingScope.hostData['environmentId'],
        authority.environmentId.value,
      );
      expect(missingScope.hostData, isNot(contains('matches')));
      expect(missingScope.hostData, isNot(contains('coverage')));

      final ToolOutcome fileScope = await _executeSearch(
        restoredTools,
        sessionId,
        path: _sourceRelativePath,
      );
      final List<String> sourceLines = const LineSplitter().convert(
        expectedSource,
      );
      final int matchingLine = sourceLines.indexWhere(
        (line) => line.contains(sourceCodingSettingId),
      );
      expect(matchingLine, isNonNegative);
      final Map<String, Object?> expectedMatch = <String, Object?>{
        'path': _sourceRelativePath,
        'lineNumber': matchingLine + 1,
        'snippet': sourceLines[matchingLine],
      };
      expect(fileScope.disposition, ToolOutcomeDisposition.success);
      expect(fileScope.effectCertainty, EffectCertainty.knownOccurred);
      expect(fileScope.hostData['path'], _sourceRelativePath);
      expect(fileScope.hostData['pattern'], sourceCodingSettingId);
      expect(
        fileScope.hostData['environmentId'],
        authority.environmentId.value,
      );
      expect(fileScope.hostData['matches'], <Object?>[expectedMatch]);
      expect(fileScope.hostData['truncated'], false);
      expect(fileScope.hostData['coverage'], 'complete');
      expect(fileScope.hostData['retainedCount'], 1);
      expect(fileScope.hostData['includeIgnored'], false);
      expect(
        fileScope.modelContent,
        'Search results:\nScope: ${jsonEncode(_sourceRelativePath)}\n'
        'Project ignores: applied.\n'
        '${matchingLine + 1}: ${jsonEncode(sourceLines[matchingLine])}\nComplete.',
      );
      expect(
        restoredSearch.hostData['matches'],
        contains(
          equals(<String, Object?>{
            'path': siblingPath,
            'lineNumber': 1,
            'snippet': '$sourceCodingSettingId decoy',
          }),
        ),
      );
      expect(await File('${source.path}/$siblingPath').exists(), false);
      expect(
        await File('$worktreePath/$_sourceRelativePath').readAsString(),
        expectedSource,
      );
      expect(
        await File('${source.path}/$_sourceRelativePath').readAsString(),
        expectedSource,
      );
      expect(
        restoredSearch.hostData['matches'],
        contains(
          isA<Map<String, Object?>>().having(
            (match) => match['path'],
            'path',
            _sourceRelativePath,
          ),
        ),
      );
      expect(readFileB.executable.validateBinding, returnsNormally);
      expect(
        searchA.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        searchB.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );

      await environmentGenerationB.close();
      await host.close();
    },
    skip: stockSearchSkipReason,
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'F3c real-AOT Filesystem reads, patches and validates isolated Git source',
    () async {
      final Directory container = await Directory.systemTemp.createTemp(
        'adele-session-environment-patch-',
      );
      addTearDown(() async {
        if (await container.exists()) await container.delete(recursive: true);
      });
      final Directory source = Directory('${container.path}/source');
      final String originalSource = await _createSourceRepository(
        repository: repository,
        source: source,
      );
      final PluginBackendHost host = await PluginBackendHost.start(
        dartaotruntimeExecutable: dartaotruntime,
        hostArtifactPath: hostArtifact.path,
        // Select fixture capability independently of the invoking user's shell.
        environment: const {'SHELL': '/bin/sh'},
      );
      addTearDown(() async {
        if (!host.isClosed) await host.close(graceful: false);
      });
      final CapabilityRegistry registry = CapabilityRegistry();
      final ProviderId providerId = ProviderId(_gitEnvironmentProviderId);
      late final PluginCapabilityActivation environmentActivation;
      final InMemoryProductStore store = InMemoryProductStore();
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      final ExtensionRegistration strategyActivation = chat.activate(
        extensions,
      );
      addTearDown(strategyActivation.close);
      final ProductLifecycleCoordinator lifecycle =
          ProductLifecycleCoordinator.generated(
            store: store,
            registry: registry,
            extensions: extensions,
            ids: const _IntegrationIds('session-environment-patch'),
            captureEstablishmentOwner: (binding) =>
                _establishmentOwner(environmentActivation, binding),
          );
      environmentActivation = await _startGeneration(
        host: host,
        registry: registry,
        lifecycle: lifecycle,
        artifact: gitArtifact,
        providerId: providerId,
      );
      addTearDown(environmentActivation.close);
      addTearDown(() async {
        try {
          if (!host.isClosed) await host.close(graceful: false);
        } finally {
          await lifecycle.close();
        }
      });
      final Project project = lifecycle.createProject(source.uri);
      final TaskCreationResult created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Patch real ADELE source',
        providerId: providerId,
      );
      final Session session = lifecycle.createSession(
        taskId: created.task.id,
        strategyId: chatStrategyId,
      );
      final SessionId sessionId = session.id;
      final SessionEnvironmentAuthority authority = store
          .requireSessionAuthority(sessionId);
      final PluginBackendActivation filesystemActivation =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.filesystem-tools',
              artifactUri: filesystemToolsArtifact.uri,
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(filesystemActivation.close);
      final commandActivation =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.command-tools',
              artifactUri: commandToolsArtifact.uri,
              createInfrastructureServices: (connection) =>
                  projectStorageServices(lifecycle, connection),
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(commandActivation.close);
      final storage = ProjectStorageHost(
        lifecycle: lifecycle,
        owner: PluginId(commandActivation.connection.pluginId),
        validateAccess:
            commandActivation.connection.validateInfrastructureContext,
      );
      expect(await storage.isDurableSession(sessionId.value), isFalse);
      expect(lifecycle.databaseForSession(sessionId), isNull);
      final shellDescription = await SessionModelToolHostContext(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
      ).requireHostService<AuthorizedEnvironmentShellDescriptionFacet>();
      final shellProfile = await shellDescription.describeShell();
      final ToolCatalog catalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      final MaterializedToolSet tools = catalog.materialize();
      final commandModel = tools.byAlias('run_command')!.modelDefinition;
      expect(
        commandModel.description,
        allOf(
          contains(jsonEncode(shellProfile.interpreter)),
          contains(jsonEncode(shellProfile.dialect)),
          contains('previewHeadLines'),
          contains('previewTailLines'),
          contains('search_command_output'),
          contains('runId'),
          contains('toolInvocationId'),
        ),
      );
      final _ReadPatchCommandModel model = _ReadPatchCommandModel();
      final ChatSessionState history = chat.sessions.obtain(sessionId)
        ..instructions =
            'Read the requested source, use its visible revision for one '
            'apply_patch call with ordered exact edits, validate it with '
            'git diff --check using direct arguments, then report the result.'
        ..appendUserMessage('Update the code folding default safely.');
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            maxModelInvocations: 8,
            lifecycle: lifecycle,
            sessionId: sessionId,
            runId: RunId('run-environment-patch'),
            contextComposer: InferenceContextComposer(extensions),
            model: model,
            toolCatalog: catalog,
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );
      addTearDown(strategy.close);
      final AgentRun run = strategy.run;

      expect(tools.tools.map((tool) => tool.modelDefinition.alias), <String>[
        'read_file',
        'apply_patch',
        'create_file',
        'delete_file',
        'run_command',
        'search_command_output',
      ]);
      for (final MaterializedTool tool in tools.tools) {
        final Object? properties =
            tool.modelDefinition.argumentsSchema['properties'];
        expect(properties, isA<Map<String, Object?>>());
        expect(
          (properties! as Map<String, Object?>).keys,
          isNot(contains('environmentId')),
        );
      }

      await strategy.start();

      expect(
        run.state,
        RunState.completed,
        reason:
            '${run.failure}\n'
            '${strategy.lastToolOutcome?.hostDiagnostic}\n'
            'Last tool outcome: ${strategy.lastToolOutcome?.hostData}',
      );
      expect(model.invocations, 4);
      expect(model.observedPath, _sourceRelativePath);
      expect(
        model.observedSource,
        originalSource.substring(originalSource.indexOf('\n') + 1),
      );
      expect(model.expectedRevision, isNotEmpty);
      expect(model.postWriteRevision, isNot(model.expectedRevision));
      expect(authority.environmentId, created.environment.id);
      expect(
        history.snapshot().entries.last.content,
        allOf(
          contains('code folding default to true'),
          contains('git diff --check exited with code 0'),
        ),
      );

      final List<ToolInvocationPrepared> prepared = run.journal.records
          .map((record) => record.event)
          .whereType<ToolInvocationPrepared>()
          .toList(growable: false);
      expect(
        prepared.map((event) => event.invocation.tool.modelDefinition.alias),
        <String>['read_file', 'apply_patch', 'run_command'],
      );
      expect(model.edits, hasLength(2));
      expect(model.edits.last['search'], model.edits.first['replace']);
      expect(
        originalSource,
        isNot(contains(model.edits.last['search']! as String)),
      );
      expect(prepared[1].invocation.canonicalArguments, <String, Object?>{
        'relativePath': _sourceRelativePath,
        'expectedRevision': model.expectedRevision,
        'edits': model.edits,
      });
      expect(
        prepared[1].invocation.proposal.arguments,
        prepared[1].invocation.canonicalArguments,
      );
      final command = prepared.last.invocation;
      expect(command.proposal.providerCallId, 'command-call-mutation');
      expect(command.proposal.arguments, command.canonicalArguments);
      expect(command.canonicalArguments, <String, Object?>{
        'program': 'git',
        'arguments': <Object?>['diff', '--check'],
        'workingDirectory': '',
        'timeoutSeconds': 30,
      });
      expect(model.commandReference, {
        'runId': run.id.value,
        'toolInvocationId': command.id.value,
      });
      final List<ToolExecutionCompleted> completed = run.journal.records
          .map((record) => record.event)
          .whereType<ToolExecutionCompleted>()
          .toList(growable: false);
      expect(completed, hasLength(3));
      expect(
        completed.map((event) => event.outcome.disposition),
        everyElement(ToolOutcomeDisposition.success),
      );
      expect(
        completed.map((event) => event.outcome.hostData['environmentId']),
        everyElement(authority.environmentId.value),
      );
      expect(
        completed.first.outcome.hostData['revision'],
        model.expectedRevision,
      );
      expect(completed.first.outcome.hostData['text'], model.observedSource);
      expect(completed.first.outcome.hostData['startLine'], 2);
      expectSourceReadEvidence(
        arguments: prepared.first.invocation.canonicalArguments,
        outcome: completed.first.outcome,
        originalText: originalSource,
        path: _sourceRelativePath,
        revision: model.expectedRevision!,
      );
      expect(
        completed.first.outcome.hostData['sizeBytes'],
        utf8.encode(originalSource).length,
      );
      expect(completed[1].outcome.hostData, <String, Object?>{
        'environmentId': authority.environmentId.value,
        'relativePath': _sourceRelativePath,
        'editCount': model.edits.length,
        'newRevision': model.postWriteRevision,
      });
      expect(
        completed[1].outcome.modelContent,
        'Patched: ${jsonEncode(_sourceRelativePath)}\n'
        'Edits applied: ${model.edits.length}\n'
        'Revision: ${jsonEncode(model.postWriteRevision)}',
      );
      expect(completed.last.outcome.hostData['termination'], 'exited');
      expect(completed.last.outcome.hostData['exitCode'], 0);
      expect(completed.last.outcome.hostData['captureState'], 'complete');
      expect(completed.last.outcome.hostData['program'], 'git');
      expect(completed.last.outcome.hostData['arguments'], <Object?>[
        'diff',
        '--check',
      ]);
      final List<ToolPolicyEvaluated> policyEvaluations = run.journal.records
          .map((record) => record.event)
          .whereType<ToolPolicyEvaluated>()
          .toList(growable: false);
      expect(policyEvaluations, hasLength(3));
      expect(policyEvaluations.last.decision, ToolPolicyDecision.allow);
      expect(policyEvaluations[1].effects.effects, <ToolEffect>{
        ToolEffect.fileMutation,
      });
      expect(
        policyEvaluations[1].effects.targets.single.uri.toString(),
        'adele-environment:/${authority.environmentId.value}/'
        '$_sourceRelativePath',
      );
      expect(policyEvaluations.last.effects.effects, <ToolEffect>{
        ToolEffect.processExecution,
      });
      expect(
        policyEvaluations.last.effects.uncertainty,
        EffectUncertainty.uncertain,
      );
      expect(
        policyEvaluations.last.effects.targets.single.uri.toString(),
        'adele-environment:/${authority.environmentId.value}/',
      );
      expect(
        policyEvaluations.last.effects.summary,
        contains('Run program "git" with arguments ["diff","--check"]'),
      );

      final ExecutionEventRecord readCompleted = run.journal.records
          .singleWhere(
            (ExecutionEventRecord record) =>
                record.event is ToolExecutionCompleted &&
                (record.event as ToolExecutionCompleted).invocationId ==
                    prepared.first.invocation.id,
          );
      final ExecutionEventRecord patchPrepared = run.journal.records
          .singleWhere(
            (ExecutionEventRecord record) =>
                record.event is ToolInvocationPrepared &&
                (record.event as ToolInvocationPrepared).invocation.id ==
                    prepared[1].invocation.id,
          );
      final ExecutionEventRecord patchCompleted = run.journal.records
          .singleWhere(
            (ExecutionEventRecord record) =>
                record.event is ToolExecutionCompleted &&
                (record.event as ToolExecutionCompleted).invocationId ==
                    prepared[1].invocation.id,
          );
      final ExecutionEventRecord commandStarted = run.journal.records
          .singleWhere(
            (ExecutionEventRecord record) =>
                record.event is ToolExecutionStarted &&
                (record.event as ToolExecutionStarted).invocationId ==
                    prepared.last.invocation.id,
          );
      final ExecutionEventRecord commandCompleted = run.journal.records
          .singleWhere(
            (ExecutionEventRecord record) =>
                record.event is ToolExecutionCompleted &&
                (record.event as ToolExecutionCompleted).invocationId ==
                    prepared.last.invocation.id,
          );
      final ExecutionEventRecord finalModelStarted = run.journal.records
          .where(
            (ExecutionEventRecord record) =>
                record.event is ModelInvocationStarted,
          )
          .last;
      expect(readCompleted.sequence, lessThan(patchPrepared.sequence));
      expect(patchPrepared.sequence, lessThan(patchCompleted.sequence));
      expect(patchCompleted.sequence, lessThan(commandStarted.sequence));
      expect(commandStarted.sequence, lessThan(commandCompleted.sequence));
      expect(commandCompleted.sequence, lessThan(finalModelStarted.sequence));

      final EnvironmentMaterialization materialization = lifecycle
          .environmentRuntime
          .currentMaterialization(created.environment.id)!;
      final EnvironmentTextFile resultingFile = await materialization.provider
          .readFile(created.environment.id, _sourceRelativePath);
      final String expectedTaskSource = originalSource.replaceFirst(
        '"default": false',
        '"default": true',
      );
      expect(resultingFile.text, expectedTaskSource);
      expect(resultingFile.revision, model.postWriteRevision);
      final String worktreePath = gitWorktreeFixturePath(
        store.project(project.id)!,
        materialization.environment,
      );
      final File worktreeSource = File('$worktreePath/$_sourceRelativePath');
      expect(await worktreeSource.readAsString(), resultingFile.text);
      expect(
        worktreeSource.path,
        isNot(File('${source.path}/$_sourceRelativePath').path),
      );
      final String unchangedProjectSource = await File(
        '${source.path}/$_sourceRelativePath',
      ).readAsString();
      expect(unchangedProjectSource, originalSource);
      expect(unchangedProjectSource, contains('"default": false'));
      expect(unchangedProjectSource, isNot(contains('"default": true')));

      expect(await storage.isDurableSession(sessionId.value), isFalse);
      expect(lifecycle.databaseForSession(sessionId), isNull);
      final database = lifecycle.databaseForSession(
        sessionId,
        accessMode: ProjectStorageAccessMode.durableOrTemporary,
      )!;
      final temporaryDatabase = File(database.path);
      expect(temporaryDatabase.existsSync(), isTrue);
      expect(database.path, isNot(startsWith(container.path)));

      await strategy.close();
      await commandActivation.close();
      await expectLater(
        storage.isDurableSession(sessionId.value),
        throwsA(isA<PluginConnectionClosed>()),
      );
      await environmentActivation.close();
      await host.close();
      expect(temporaryDatabase.existsSync(), isTrue);
      await lifecycle.close();
      expect(temporaryDatabase.parent.existsSync(), isFalse);
      expect(() => database.queryPluginRows('SELECT 1', {}), throwsStateError);
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'F3c real-AOT Filesystem creates, reads and deletes isolated Git source',
    () async {
      final Directory container = await Directory.systemTemp.createTemp(
        'adele-session-environment-create-delete-',
      );
      addTearDown(() async {
        if (await container.exists()) await container.delete(recursive: true);
      });
      final Directory source = Directory('${container.path}/source');
      await _createSourceRepository(repository: repository, source: source);
      final File projectTarget = File(
        '${source.path}/$_transientSourceRelativePath',
      );
      final File checkoutTarget = File(
        '$repository/$_transientSourceRelativePath',
      );
      expect(await projectTarget.exists(), isFalse);
      expect(await checkoutTarget.exists(), isFalse);

      final PluginBackendHost host = await PluginBackendHost.start(
        dartaotruntimeExecutable: dartaotruntime,
        hostArtifactPath: hostArtifact.path,
      );
      addTearDown(() async {
        if (!host.isClosed) await host.close(graceful: false);
      });
      final CapabilityRegistry registry = CapabilityRegistry();
      final ProviderId providerId = ProviderId(_gitEnvironmentProviderId);
      late final PluginCapabilityActivation environmentActivation;
      final InMemoryProductStore store = InMemoryProductStore();
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      final ExtensionRegistration strategyActivation = chat.activate(
        extensions,
      );
      addTearDown(strategyActivation.close);
      final ProductLifecycleCoordinator lifecycle =
          ProductLifecycleCoordinator.generated(
            store: store,
            registry: registry,
            extensions: extensions,
            ids: const _IntegrationIds('session-environment-create-delete'),
            captureEstablishmentOwner: (binding) =>
                _establishmentOwner(environmentActivation, binding),
          );
      addTearDown(lifecycle.close);
      environmentActivation = await _startGeneration(
        host: host,
        registry: registry,
        lifecycle: lifecycle,
        artifact: gitArtifact,
        providerId: providerId,
      );
      addTearDown(environmentActivation.close);
      final Project project = lifecycle.createProject(source.uri);
      final TaskCreationResult created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Create and delete transient source',
        providerId: providerId,
      );
      final Session session = lifecycle.createSession(
        taskId: created.task.id,
        strategyId: chatStrategyId,
      );
      final SessionId sessionId = session.id;
      final SessionEnvironmentAuthority authority = store
          .requireSessionAuthority(sessionId);
      final PluginBackendActivation filesystemActivation =
          await PluginBackendActivation.registerAdvertised(
            connection: await host.startPlugin(
              pluginId: 'dev.adele.plugin.filesystem-tools',
              artifactUri: filesystemToolsArtifact.uri,
            ),
            capabilities: registry,
            extensions: extensions,
            adapters: createRemoteExtensionAdapters(),
          );
      addTearDown(filesystemActivation.close);
      final ToolCatalog catalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: lifecycle.environmentRuntime,
        extensions: extensions,
      );
      final MaterializedToolSet tools = catalog.materialize();
      expect(tools.tools.map((tool) => tool.modelDefinition.alias), <String>[
        'read_file',
        'apply_patch',
        'create_file',
        'delete_file',
      ]);
      final String worktreePath = gitWorktreeFixturePath(
        store.project(project.id)!,
        store.environment(created.environment.id)!,
      );
      final File taskTarget = File(
        '$worktreePath/$_transientSourceRelativePath',
      );
      bool taskOnlyExistenceObserved = false;
      final _CreateReadDeleteModel model = _CreateReadDeleteModel(
        beforeDelete: () async {
          expect(await taskTarget.readAsString(), _transientSourceContent);
          expect(await projectTarget.exists(), isFalse);
          expect(await checkoutTarget.exists(), isFalse);
          taskOnlyExistenceObserved = true;
        },
      );
      final ChatSessionState history = chat.sessions.obtain(sessionId)
        ..instructions =
            'Create the requested new file, read it, use the read result '
            'Revision to delete it safely, then report completion.'
        ..appendUserMessage('Create, verify, and remove the transient file.');
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            maxModelInvocations: 8,
            lifecycle: lifecycle,
            sessionId: sessionId,
            runId: RunId('run-environment-create-delete'),
            contextComposer: InferenceContextComposer(extensions),
            model: model,
            toolCatalog: catalog,
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );
      addTearDown(strategy.close);
      final AgentRun run = strategy.run;

      await strategy.start();

      expect(run.state, RunState.completed);
      expect(model.invocations, 4);
      expect(model.createdPath, _transientSourceRelativePath);
      expect(model.readPath, _transientSourceRelativePath);
      expect(model.observedContent, _transientSourceContent);
      expect(model.createdRevision, isNotEmpty);
      expect(model.readRevision, model.createdRevision);
      expect(model.deleteExpectedRevision, model.readRevision);
      expect(model.deleteResultConsumed, isTrue);
      expect(taskOnlyExistenceObserved, isTrue);
      expect(authority.environmentId, created.environment.id);
      expect(
        history.snapshot().entries.last.content,
        contains('created, verified, and deleted'),
      );

      final List<ExecutionEventRecord> preparedRecords = run.journal.records
          .where((record) => record.event is ToolInvocationPrepared)
          .toList(growable: false);
      final List<ToolInvocationPrepared> prepared = preparedRecords
          .map((record) => record.event as ToolInvocationPrepared)
          .toList(growable: false);
      expect(
        prepared.map((event) => event.invocation.tool.modelDefinition.alias),
        <String>['create_file', 'read_file', 'delete_file'],
      );
      expect(
        prepared.last.invocation.canonicalArguments['expectedRevision'],
        model.readRevision,
      );
      expect(
        prepared.last.invocation.proposal.arguments['expectedRevision'],
        model.readRevision,
      );

      final List<ExecutionEventRecord> completedRecords = run.journal.records
          .where((record) => record.event is ToolExecutionCompleted)
          .toList(growable: false);
      final List<ToolExecutionCompleted> completed = completedRecords
          .map((record) => record.event as ToolExecutionCompleted)
          .toList(growable: false);
      expect(completed, hasLength(3));
      expect(
        completed.map((event) => event.outcome.disposition),
        everyElement(ToolOutcomeDisposition.success),
      );
      expect(
        completed.map((event) => event.outcome.effectCertainty),
        everyElement(EffectCertainty.knownOccurred),
      );
      expect(
        completed.map((event) => event.outcome.hostData['environmentId']),
        everyElement(authority.environmentId.value),
      );
      expect(
        completed.first.outcome.hostData['revision'],
        model.createdRevision,
      );
      expect(
        completed[1].outcome.hostData['path'],
        _transientSourceRelativePath,
      );
      expect(completed[1].outcome.hostData['revision'], model.readRevision);
      expect(completed[1].outcome.hostData['text'], _transientSourceContent);

      final List<ToolPolicyEvaluated> policy = run.journal.records
          .map((record) => record.event)
          .whereType<ToolPolicyEvaluated>()
          .toList(growable: false);
      expect(policy, hasLength(3));
      expect(
        policy.map((event) => event.decision),
        everyElement(ToolPolicyDecision.allow),
      );
      expect(policy[0].effects.effects, <ToolEffect>{ToolEffect.fileMutation});
      expect(policy[1].effects.effects, <ToolEffect>{ToolEffect.fileRead});
      expect(policy[2].effects.effects, <ToolEffect>{ToolEffect.fileMutation});
      expect(
        policy.map((event) => event.effects.uncertainty),
        everyElement(EffectUncertainty.none),
      );
      final String expectedTarget =
          'adele-environment:/${authority.environmentId.value}/'
          '$_transientSourceRelativePath';
      expect(
        policy.map((event) => event.effects.targets.single.uri.toString()),
        everyElement(expectedTarget),
      );

      final ExecutionEventRecord createCompleted = completedRecords.first;
      final ExecutionEventRecord readPrepared = preparedRecords[1];
      final ExecutionEventRecord readCompleted = completedRecords[1];
      final ExecutionEventRecord deletePrepared = preparedRecords[2];
      final ExecutionEventRecord deleteCompleted = completedRecords[2];
      final ExecutionEventRecord finalModelStarted = run.journal.records
          .where((record) => record.event is ModelInvocationStarted)
          .last;
      expect(createCompleted.sequence, lessThan(readPrepared.sequence));
      expect(readPrepared.sequence, lessThan(readCompleted.sequence));
      expect(readCompleted.sequence, lessThan(deletePrepared.sequence));
      expect(deletePrepared.sequence, lessThan(deleteCompleted.sequence));
      expect(deleteCompleted.sequence, lessThan(finalModelStarted.sequence));

      expect(await taskTarget.exists(), isFalse);
      expect(await projectTarget.exists(), isFalse);
      expect(await checkoutTarget.exists(), isFalse);

      await environmentActivation.close();
      await host.close();
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

final class _SearchUsageModel implements ModelPort {
  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    final outcomes = request.input.whereType<SemanticToolOutcomeInput>();
    final ModelOutputItem item;
    if (outcomes.isEmpty) {
      expect(request.tools.byAlias('read_file'), isNotNull);
      item = ModelToolProposalOutput(
        ProviderToolProposal(
          providerCallId: 'usage',
          alias: 'search',
          arguments: const {
            'path': 'plugins/source_editor',
            'pattern': r'openSourceEditor\(',
            'limit': 1,
            'context': 1,
          },
        ),
      );
    } else {
      // Only a nonmatching, model-visible row can supply the answer.
      final content = outcomes.single.outcome.modelContent;
      final mode = RegExp(
        r'^\d+- " +mode: (EditorMode\.\w+),"$',
        multiLine: true,
      ).allMatches(content).single;
      item = ModelTextOutput(mode[1]!);
    }
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: item,
    );
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

final class _SearchReadModel implements ModelPort {
  _SearchReadModel({this.scope});

  final String? scope;
  int invocations = 0;
  bool receivedRealSource = false;
  String? discoveredPath;
  final List<SemanticModelRequest> requests = <SemanticModelRequest>[];

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    invocations++;
    requests.add(request);
    final List<SemanticToolOutcomeInput> outcomes = request.input
        .whereType<SemanticToolOutcomeInput>()
        .toList(growable: false);
    if (outcomes.isEmpty) {
      final MaterializedTool search = request.tools.byAlias('search')!;
      const common = {'pattern', 'path', 'includeIgnored', 'limit'};
      _requireModelSchema(
        search,
        expectedProperties: const {...common, 'context'},
      );
      _requireModelSchema(
        request.tools.byAlias('glob')!,
        expectedProperties: common,
      );
      _requireModelSchema(
        request.tools.byAlias('read_file')!,
        expectedProperties: const {'path', 'startLine', 'lineCount'},
      );
      final schema = search.modelDefinition.argumentsSchema;
      expect(schema['required'], ['pattern']);
      final properties = schema['properties']! as Map<String, Object?>;
      expect(properties['context'], {
        'type': 'integer',
        'minimum': 0,
        'maximum': environmentSearchContextLimit,
        'default': 0,
      });
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'search-call-1',
            alias: 'search',
            arguments: <String, Object?>{
              'pattern': sourceCodingSettingId,
              'path': ?scope,
              'limit': 1,
            },
          ),
        ),
      );
    } else if (outcomes.length == 1) {
      discoveredPath = singleSearchMatchPath(
        outcomes.single.outcome.modelContent,
      );
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'read-call-1',
            alias: 'read_file',
            arguments: <String, Object?>{'path': discoveredPath},
          ),
        ),
      );
    } else {
      final String content = outcomes.last.outcome.modelContent;
      receivedRealSource =
          content.contains(sourceCodingSettingId) &&
          content.contains('"default": false');
      if (!receivedRealSource) {
        throw StateError(
          'The model did not receive real ADELE source content.',
        );
      }
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput(
          '$discoveredPath declares code folding with default false.',
        ),
      );
    }
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(
        effectiveModel: 'deterministic-search-read-v1',
      ),
    );
  }
}

final class _ReadPatchCommandModel implements ModelPort {
  final _commandProposal = ProviderToolProposal(
    providerCallId: 'command-call-mutation',
    alias: 'run_command',
    arguments: const <String, Object?>{
      'program': 'git',
      'arguments': <Object?>['diff', '--check'],
      'workingDirectory': '',
      'timeoutSeconds': 30,
    },
  );

  int invocations = 0;
  String? observedPath;
  String? observedSource;
  String? expectedRevision;
  String? postWriteRevision;
  late List<Map<String, Object?>> edits;
  Map<String, Object?>? commandReference;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    invocations++;
    final outcomes = request.input.whereType<SemanticToolOutcomeInput>().toList(
      growable: false,
    );
    if (outcomes.isEmpty) {
      final MaterializedTool readFile = request.tools.byAlias('read_file')!;
      final MaterializedTool applyPatch = request.tools.byAlias('apply_patch')!;
      _requireModelSchema(
        readFile,
        expectedProperties: const <String>{'path', 'startLine', 'lineCount'},
      );
      expect(
        applyPatch.modelDefinition.argumentsSchema,
        const <String, Object?>{
          'type': 'object',
          'required': <Object?>['relativePath', 'expectedRevision', 'edits'],
          'properties': <String, Object?>{
            'relativePath': <String, Object?>{'type': 'string'},
            'expectedRevision': <String, Object?>{'type': 'string'},
            'edits': <String, Object?>{
              'type': 'array',
              'minItems': 1,
              'items': <String, Object?>{
                'type': 'object',
                'required': <Object?>['search', 'replace'],
                'properties': <String, Object?>{
                  'search': <String, Object?>{'type': 'string', 'minLength': 1},
                  'replace': <String, Object?>{'type': 'string'},
                },
                'additionalProperties': false,
              },
            },
          },
          'additionalProperties': false,
        },
      );
      final command = request.tools.byAlias('run_command')!.modelDefinition;
      final schema = command.argumentsSchema;
      final properties = schema['properties']! as Map<String, Object?>;
      const previewFields = ['previewHeadLines', 'previewTailLines'];
      expect(properties.keys, [
        'program',
        'shellCommand',
        'arguments',
        'workingDirectory',
        'timeoutSeconds',
        ...previewFields,
      ]);
      expect(schema['required'] ?? const [], isEmpty);
      for (final field in previewFields) {
        expect(properties[field], {
          'type': 'integer',
          'minimum': 0,
          'maximum': 100,
        });
      }
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'read-call-mutation',
            alias: 'read_file',
            arguments: const <String, Object?>{
              'path': _sourceRelativePath,
              'startLine': 2,
            },
          ),
        ),
      );
    } else if (outcomes.length == 1) {
      final file = _parseVisibleFile(outcomes.single.outcome.modelContent);
      observedPath = file.path;
      observedSource = file.text;
      expectedRevision = file.revision;
      final List<String> candidateLines = file.text
          .split('\n')
          .where((line) => line.contains('"default": false'))
          .toList(growable: false);
      if (candidateLines.length != 1) {
        throw StateError(
          'The model-visible source did not contain one patch target line.',
        );
      }
      final String search = candidateLines.single;
      // Keep the intermediate JSON valid and distinct: the second edit must
      // match the result of the first, not the original source.
      final String intermediate = search.replaceFirst(
        '"default": false',
        '"default":  true',
      );
      final String replace = search.replaceFirst(
        '"default": false',
        '"default": true',
      );
      edits = <Map<String, Object?>>[
        <String, Object?>{'search': search, 'replace': intermediate},
        <String, Object?>{'search': intermediate, 'replace': replace},
      ];
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'patch-call-mutation',
            alias: 'apply_patch',
            arguments: <String, Object?>{
              'relativePath': file.path,
              'expectedRevision': file.revision,
              'edits': edits,
            },
          ),
        ),
      );
    } else if (outcomes.length == 2) {
      final result = _parseVisiblePatch(outcomes.last.outcome.modelContent);
      if (result.relativePath != observedPath) {
        throw StateError('The patch result named another file.');
      }
      if (result.editCount != edits.length) {
        throw StateError('The patch result did not apply every ordered edit.');
      }
      postWriteRevision = result.revision;
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(_commandProposal),
      );
    } else if (outcomes.length == 3) {
      final command = outcomes.last;
      expect(command.providerCallId, _commandProposal.providerCallId);
      final proposal = request.input
          .whereType<SemanticToolProposalInput>()
          .map((item) => item.proposal)
          .singleWhere((item) => item.providerCallId == command.providerCallId);
      expect(proposal.alias, _commandProposal.alias);
      expect(proposal.arguments, _commandProposal.arguments);
      const header =
          'Termination: exited\nExit code: 0\nCapture: complete\n'
          'Retained command output: ';
      const preview = '\nPreview: stdout empty, stderr empty';
      final content = command.outcome.modelContent;
      expect(content, startsWith(header));
      expect(content, endsWith(preview));
      final reference = content.substring(
        header.length,
        content.length - preview.length,
      );
      commandReference = jsonDecode(reference) as Map<String, Object?>;
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput(
          'Patched $observedPath, changed code folding default to true, and '
          'git diff --check exited with code 0.',
        ),
      );
    } else {
      throw StateError('Unexpected deterministic model continuation.');
    }
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(
        effectiveModel: 'deterministic-read-patch-command-v1',
      ),
    );
  }
}

final class _CreateReadDeleteModel implements ModelPort {
  _CreateReadDeleteModel({required this.beforeDelete});

  final Future<void> Function() beforeDelete;
  int invocations = 0;
  String? createdPath;
  String? createdRevision;
  String? readPath;
  String? readRevision;
  String? observedContent;
  String? deleteExpectedRevision;
  bool deleteResultConsumed = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    invocations++;
    final List<String> modelVisibleOutcomes = request.input
        .whereType<SemanticToolOutcomeInput>()
        .map((input) => input.outcome.modelContent)
        .toList(growable: false);
    if (modelVisibleOutcomes.isEmpty) {
      _requireModelSchema(
        request.tools.byAlias('create_file')!,
        expectedProperties: const <String>{'relativePath', 'content'},
      );
      _requireModelSchema(
        request.tools.byAlias('read_file')!,
        expectedProperties: const <String>{'path', 'startLine', 'lineCount'},
      );
      _requireModelSchema(
        request.tools.byAlias('delete_file')!,
        expectedProperties: const <String>{'relativePath', 'expectedRevision'},
      );
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'create-call-d1',
            alias: 'create_file',
            arguments: const <String, Object?>{
              'relativePath': _transientSourceRelativePath,
              'content': _transientSourceContent,
            },
          ),
        ),
      );
    } else if (modelVisibleOutcomes.length == 1) {
      final _VisibleCreation creation = _parseVisibleCreation(
        modelVisibleOutcomes.single,
      );
      createdPath = creation.relativePath;
      createdRevision = creation.revision;
      if (createdPath != _transientSourceRelativePath) {
        throw StateError('Create File returned another path.');
      }
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'read-call-d1',
            alias: 'read_file',
            arguments: <String, Object?>{'path': createdPath},
          ),
        ),
      );
    } else if (modelVisibleOutcomes.length == 2) {
      final _VisibleFile file = _parseVisibleFile(modelVisibleOutcomes.last);
      readPath = file.path;
      readRevision = file.revision;
      observedContent = file.text;
      if (readPath != createdPath ||
          readRevision != createdRevision ||
          observedContent != _transientSourceContent) {
        throw StateError(
          'Read File did not observe the exact model-visible creation.',
        );
      }
      await beforeDelete();
      deleteExpectedRevision = file.revision;
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'delete-call-d1',
            alias: 'delete_file',
            arguments: <String, Object?>{
              'relativePath': file.path,
              'expectedRevision': file.revision,
            },
          ),
        ),
      );
    } else if (modelVisibleOutcomes.length == 3) {
      deleteResultConsumed =
          modelVisibleOutcomes.last ==
          'Deleted: ${jsonEncode(_transientSourceRelativePath)}';
      if (!deleteResultConsumed) {
        throw StateError('Delete File did not report the expected path.');
      }
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput(
          'The transient file was created, verified, and deleted.',
        ),
      );
    } else {
      throw StateError('Unexpected deterministic model continuation.');
    }
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(
        effectiveModel: 'deterministic-create-read-delete-v1',
      ),
    );
  }
}

void _requireModelSchema(
  MaterializedTool tool, {
  required Set<String> expectedProperties,
}) {
  final Object? properties = tool.modelDefinition.argumentsSchema['properties'];
  if (properties is! Map<String, Object?> ||
      properties.keys.toSet().difference(expectedProperties).isNotEmpty ||
      properties.length != expectedProperties.length) {
    throw StateError(
      '${tool.modelDefinition.alias} exposed unexpected model arguments.',
    );
  }
}

final class _VisibleFile {
  const _VisibleFile({
    required this.path,
    required this.revision,
    required this.text,
  });

  final String path;
  final String revision;
  final String text;
}

_VisibleFile _parseVisibleFile(String modelContent) {
  final int firstNewline = modelContent.indexOf('\n');
  final int secondNewline = modelContent.indexOf('\n', firstNewline + 1);
  final int sourceSeparator = modelContent.indexOf('\n\n');
  if (firstNewline < 0 ||
      secondNewline < 0 ||
      sourceSeparator < secondNewline) {
    throw StateError('Read File returned malformed model-visible content.');
  }
  final String fileLine = modelContent.substring(0, firstNewline);
  final String revisionLine = modelContent.substring(
    firstNewline + 1,
    secondNewline,
  );
  const String filePrefix = 'File: ';
  const String revisionPrefix = 'Revision: ';
  if (!fileLine.startsWith(filePrefix) ||
      !revisionLine.startsWith(revisionPrefix)) {
    throw StateError('Read File omitted model-visible file metadata.');
  }
  final Object? path = jsonDecode(fileLine.substring(filePrefix.length));
  final Object? revision = jsonDecode(
    revisionLine.substring(revisionPrefix.length),
  );
  if (path is! String || revision is! String) {
    throw StateError('Read File metadata was not encoded as strings.');
  }
  return _VisibleFile(
    path: path,
    revision: revision,
    text: modelContent.substring(sourceSeparator + 2),
  );
}

final class _VisiblePatch {
  const _VisiblePatch({
    required this.relativePath,
    required this.editCount,
    required this.revision,
  });

  final String relativePath;
  final int editCount;
  final String revision;
}

final class _VisibleCreation {
  const _VisibleCreation({required this.relativePath, required this.revision});

  final String relativePath;
  final String revision;
}

_VisibleCreation _parseVisibleCreation(String modelContent) {
  final int newline = modelContent.indexOf('\n');
  if (newline < 0) {
    throw StateError('Create File returned malformed model-visible content.');
  }
  final String pathLine = modelContent.substring(0, newline);
  final String revisionLine = modelContent.substring(newline + 1);
  const String pathPrefix = 'Created: ';
  const String revisionPrefix = 'Revision: ';
  if (!pathLine.startsWith(pathPrefix) ||
      !revisionLine.startsWith(revisionPrefix)) {
    throw StateError('Create File omitted model-visible file metadata.');
  }
  final Object? relativePath = jsonDecode(
    pathLine.substring(pathPrefix.length),
  );
  final Object? revision = jsonDecode(
    revisionLine.substring(revisionPrefix.length),
  );
  if (relativePath is! String || revision is! String) {
    throw StateError('Create File metadata was not encoded as strings.');
  }
  return _VisibleCreation(relativePath: relativePath, revision: revision);
}

_VisiblePatch _parseVisiblePatch(String modelContent) {
  final List<String> lines = modelContent.split('\n');
  if (lines.length != 3) {
    throw StateError('Apply Patch returned malformed model-visible content.');
  }
  final String pathLine = lines[0];
  final String editCountLine = lines[1];
  final String revisionLine = lines[2];
  const String pathPrefix = 'Patched: ';
  const String editCountPrefix = 'Edits applied: ';
  const String revisionPrefix = 'Revision: ';
  if (!pathLine.startsWith(pathPrefix) ||
      !editCountLine.startsWith(editCountPrefix) ||
      !revisionLine.startsWith(revisionPrefix)) {
    throw StateError('Apply Patch omitted model-visible file metadata.');
  }
  final Object? relativePath = jsonDecode(
    pathLine.substring(pathPrefix.length),
  );
  final Object? revision = jsonDecode(
    revisionLine.substring(revisionPrefix.length),
  );
  final int? editCount = int.tryParse(
    editCountLine.substring(editCountPrefix.length),
  );
  if (relativePath is! String || revision is! String) {
    throw StateError('Apply Patch metadata was not encoded as strings.');
  }
  if (editCount == null ||
      editCount < 1 ||
      editCountLine != '$editCountPrefix$editCount') {
    throw StateError('Apply Patch returned an invalid edit count.');
  }
  return _VisiblePatch(
    relativePath: relativePath,
    editCount: editCount,
    revision: revision,
  );
}

Future<ToolOutcome> _executeSearch(
  MaterializedToolSet tools,
  SessionId sessionId, {
  String path = 'plugins/source_editor',
}) =>
    executeSearch(tools, sessionId, pattern: sourceCodingSettingId, path: path);

Future<PluginCapabilityActivation> _startGeneration({
  required PluginBackendHost host,
  required CapabilityRegistry registry,
  required ProductLifecycleCoordinator lifecycle,
  required File artifact,
  required ProviderId providerId,
}) async {
  final PluginBackendConnection connection = await host.startPlugin(
    pluginId: _gitPluginId,
    artifactUri: artifact.uri,
    createInfrastructureServices: (connection) =>
        projectStorageServices(lifecycle, connection),
  );
  return PluginCapabilityActivation.register(
    connection: connection,
    registry: registry,
    exposures: <PluginCapabilityExposure>[
      PluginCapabilityExposure(
        provider: ProviderDescriptor(
          id: providerId,
          capability: environmentProviderCapability,
          pluginId: connection.pluginId,
          displayName: 'Git Worktree Environment',
          serviceId: environmentProviderServiceId,
        ),
        configurationContext: connection.defaultConfigurationContext,
      ),
    ],
  );
}

EnvironmentEstablishmentOwner? _establishmentOwner(
  PluginCapabilityActivation activation,
  ProviderBinding binding,
) {
  if (!activation.owns(binding)) return null;
  return EnvironmentEstablishmentOwner(
    pluginId: PluginId(activation.connection.pluginId),
    validate: () {
      if (!activation.owns(binding)) {
        throw StateError('Environment owner retired.');
      }
    },
  );
}

Future<String> _createSourceRepository({
  required String repository,
  required Directory source,
}) async {
  await source.create(recursive: true);
  final File maintainedSource = File('$repository/$_sourceRelativePath');
  final String content = await maintainedSource.readAsString();
  final File copiedSource = File('${source.path}/$_sourceRelativePath');
  await copiedSource.parent.create(recursive: true);
  await copiedSource.writeAsString(content);
  final List<String> supportingPaths = <String>['README.md'];
  for (final String relativePath in supportingPaths) {
    final File maintained = File('$repository/$relativePath');
    final File copied = File('${source.path}/$relativePath');
    await copied.parent.create(recursive: true);
    await copied.writeAsString(await maintained.readAsString());
  }
  await _git(source, const <String>['init']);
  await _git(source, const <String>['config', 'user.name', 'ADELE Test']);
  await _git(source, const <String>[
    'config',
    'user.email',
    'adele@example.invalid',
  ]);
  await _git(source, const <String>['add', '.']);
  await _git(source, const <String>[
    'commit',
    '-m',
    'Add ADELE source fixture',
  ]);
  return content;
}

Future<void> _git(Directory source, List<String> arguments) async {
  final ProcessResult result = await Process.run('git', <String>[
    '-C',
    source.path,
    ...arguments,
  ]);
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
}

Future<void> _compile(
  String dart,
  String entrypoint,
  String output,
  String workingDirectory,
) async {
  final ProcessResult result = await Process.run(dart, <String>[
    'compile',
    'aot-snapshot',
    entrypoint,
    '-o',
    output,
  ], workingDirectory: workingDirectory);
  if (result.exitCode != 0) throw StateError(result.stderr.toString());
}

String _dartExecutable() {
  final String? flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final String executable =
        '$flutterRoot${Platform.pathSeparator}bin${Platform.pathSeparator}cache${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin${Platform.pathSeparator}${Platform.isWindows ? 'dart.exe' : 'dart'}';
    if (File(executable).existsSync()) return executable;
  }
  final String executable = Platform.resolvedExecutable;
  if (File(executable).parent.path.endsWith(
    '${Platform.pathSeparator}dart-sdk${Platform.pathSeparator}bin',
  )) {
    return executable;
  }
  throw StateError('Unable to locate the Dart SDK executable for AOT tests.');
}

final class _IntegrationIds implements ProductIdSource {
  const _IntegrationIds(this.sessionId);

  final String sessionId;

  @override
  EnvironmentId nextEnvironmentId() => EnvironmentId('environment-real-source');

  @override
  ProjectId nextProjectId() => ProjectId('project-real-source');

  @override
  SessionId nextSessionId() => SessionId(sessionId);

  @override
  TaskId nextTaskId() => TaskId('task-real-source');
}
