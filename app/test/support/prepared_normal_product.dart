import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/run_id_source.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:adele_desktop/frontend/prepared_main_content_host.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import '../../../tools/stock_frontend_descriptors.dart';
import '../../tool/chat_frontend_compiler.dart';
import '../../tool/local_directory_project_frontend_compiler.dart';
import '../../tool/main_content_frontend_compiler.dart';
import '../../tool/openai_activity_frontend_compiler.dart';
import '../../tool/source_editor_frontend_compiler.dart';
import '../../tool/task_browser_frontend_compiler.dart';
import '../../tool/tool_inspection_frontend_compiler.dart';
import 'backend_test_sdk.dart';
import 'git_worktree_fixture.dart';
import 'openai_provider_fixture.dart'
    show ProviderStorage, createOpenaiApiKeyRecord, openaiId, openaiRecordType;

const _agentsMdPluginId = 'dev.adele.plugin.agents-md';
const searchPluginId = 'dev.adele.plugin.search-tools';
const filesystemPluginId = 'dev.adele.plugin.filesystem-tools';
const commandPluginId = 'dev.adele.plugin.command-tools';
const _policyPluginId = 'dev.adele.plugin.conservative-tool-policy';
const openAiPluginId = openaiId;
const _workbenchRecordId = 'workbench-openai';
const workbenchProviderId = '$openaiRecordType.$_workbenchRecordId';
const workbenchModel = 'gpt-5.5';
const workbenchApiKey = 'test-workbench-key';
const _responsesPath = '/v1/responses';
const chatPluginId = 'dev.adele.plugin.chat-strategy';
const _localDirectoryProjectPluginId =
    'dev.adele.plugin.local-directory-project';
const _taskBrowserPluginId = 'dev.adele.plugin.task-browser';
const sourceEditorPluginId = 'dev.adele.source-editor';
const _requiredToolInspections = {
  'dev.adele.plugin.filesystem-tools.read-file':
      'dev.adele.plugin.filesystem-tools.read-file-inspection',
  'dev.adele.plugin.filesystem-tools.apply-patch':
      'dev.adele.plugin.filesystem-tools.inspection',
  'dev.adele.plugin.command-tools.run-command':
      'dev.adele.plugin.command-tools.inspection',
};
const _reasoningPresentationKind = 'openai.responses.reasoning-summary.v1';
const _reasoningInspectionId = 'dev.adele.plugin.openai.activity-presentation';
const sourcePath = 'lib/task_answer.dart';
const taskText = 'const taskAnswer = "task-worktree-only";\n';
const agentsText = 'Inspect source before proposing an edit and validation.\n';

/// An immutable prepared installation tree and its specific readiness contract.
abstract class PreparedApplication {
  PreparedApplication(this.repositoryRoot);

  final Directory repositoryRoot;
  late final sdk = backendTestSdk();
  late final Directory directory;
  late final Directory root;
  String get dartaotruntime => sdk.aotRuntime;
  File get host => File('${directory.path}/host.aot');
  File backend(String id) => File('${root.path}/$id/backend.aot');

  Future<void> createInstallationRoot(String prefix) async {
    directory = await Directory.systemTemp.createTemp(prefix);
    addTearDown(() => directory.delete(recursive: true));
    root = await Directory('${directory.path}/installed').create();
  }

  Future<void> verifyStartup(WidgetTester tester, NativeAdeleRuntime runtime);

  Future<void> start(
    AdeleRuntime runtime, {
    Directory? installationRoot,
    String? dartaotruntimeExecutable,
    Map<String, List<String>>? startupArguments,
  }) => runtime.plugins.start(
    installationRoot: (installationRoot ?? root).path,
    dartaotruntimeExecutable: dartaotruntimeExecutable ?? dartaotruntime,
    hostArtifactPath: host.path,
    startupArguments: startupArguments,
  );
}

/// Suite-scoped stock artifacts. Cases copy the installations before modifying them.
class PreparedNormalProduct extends PreparedApplication {
  PreparedNormalProduct(super.repositoryRoot);

  Future<File>? _mainContentFixture;

  Future<File> mainContentFixture() => _mainContentFixture ??= () async {
    final artifact = File('${directory.path}/main-content.evc');
    await prepareMainContentFixture(
      repositoryRoot: repositoryRoot,
      artifact: artifact,
    );
    return artifact;
  }();

  Future<void> prepare() async {
    await createInstallationRoot('adele-normal-workbench-aot-');
    const entrypoints = {
      gitPluginId: 'plugins/git/packages/backend/bin/git_backend.dart',
      _agentsMdPluginId:
          'plugins/agents_md/packages/backend/bin/agents_md_backend.dart',
      searchPluginId:
          'plugins/search_tools/packages/backend/bin/search_tools_backend.dart',
      filesystemPluginId:
          'plugins/filesystem_tools/packages/backend/bin/filesystem_tools_backend.dart',
      commandPluginId:
          'plugins/command_tools/packages/backend/bin/command_tools_backend.dart',
      _policyPluginId:
          'plugins/conservative_tool_policy/packages/backend/bin/conservative_tool_policy_backend.dart',
      openAiPluginId:
          'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
      chatPluginId:
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
      _localDirectoryProjectPluginId:
          'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
    };
    for (final id in [
      ...entrypoints.keys,
      _taskBrowserPluginId,
      sourceEditorPluginId,
    ]) {
      final installed = await Directory('${root.path}/$id').create();
      if (id == _policyPluginId) {
        await publishStockPluginInstallation(
          repositoryRoot: repositoryRoot,
          installationDirectory: installed,
          pluginId: id,
          displayName: 'Conservative Tool Policy',
          backend: true,
        );
        continue;
      }
      if (id == sourceEditorPluginId || id == openAiPluginId) continue;
      await File(
        '${installed.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {'id': id, 'version': '1.0.0', 'displayName': id},
          'components': {
            if (entrypoints.containsKey(id))
              'backend': {'artifact': 'backend.aot'},
            if (stockFrontendDescriptors.containsKey(id) ||
                stockFrontendExtensionDescriptors.containsKey(id))
              'frontend': {
                'artifact': 'frontend.evc',
                'presentations': stockFrontendDescriptors[id] ?? const [],
                'extensions': ?stockFrontendExtensionDescriptors[id],
              },
          },
        }),
      );
    }
    await compileChatFrontend(
      repositoryRoot: repositoryRoot,
      artifact: File('${root.path}/$chatPluginId/frontend.evc'),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repositoryRoot,
      installationDirectory: Directory('${root.path}/$chatPluginId'),
      pluginId: chatPluginId,
      displayName: 'Chat',
      backend: true,
      frontend: true,
    );
    await File('${root.path}/$_taskBrowserPluginId/frontend.evc').writeAsBytes(
      await compileTaskBrowserFrontend(repositoryRoot: repositoryRoot),
    );
    await File('${root.path}/$sourceEditorPluginId/frontend.evc').writeAsBytes(
      await compileSourceEditorFrontend(repositoryRoot: repositoryRoot),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repositoryRoot,
      installationDirectory: Directory('${root.path}/$sourceEditorPluginId'),
      pluginId: sourceEditorPluginId,
      displayName: 'Source',
      frontend: true,
    );
    await File(
      '${root.path}/$_localDirectoryProjectPluginId/frontend.evc',
    ).writeAsBytes(
      await compileLocalDirectoryProjectFrontend(
        repositoryRoot: repositoryRoot,
      ),
    );
    // Match independent launcher compilation: the evaluator caches generated
    // owning-client type indices between Compiler instances in one isolate.
    final repository = repositoryRoot;
    await File('${root.path}/$openAiPluginId/frontend.evc').writeAsBytes(
      await Isolate.run(
        () => compileOpenAiActivityFrontend(repositoryRoot: repository),
      ),
    );
    await publishStockPluginInstallation(
      repositoryRoot: repositoryRoot,
      installationDirectory: Directory('${root.path}/$openAiPluginId'),
      pluginId: openAiPluginId,
      displayName: 'OpenAI',
      backend: true,
      frontend: true,
    );
    for (final (id, frontend) in [
      (filesystemPluginId, ToolInspectionFrontend.filesystem),
      (commandPluginId, ToolInspectionFrontend.command),
    ]) {
      await compileToolInspectionFrontend(
        repositoryRoot: repositoryRoot,
        artifact: File('${root.path}/$id/frontend.evc'),
        frontend: frontend,
      );
    }
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      artifact: host,
      stage: 'normal-workbench-host',
    );
    for (final entry in entrypoints.entries) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repositoryRoot,
        entrypoint: entry.value,
        artifact: backend(entry.key),
        stage: 'normal-workbench-${entry.key}',
      );
    }
  }

  @override
  Future<void> verifyStartup(
    WidgetTester tester,
    NativeAdeleRuntime runtime,
  ) async {
    final hasSource = runtime.plugins.catalog!.installations.any(
      (entry) => entry.metadata.id.value == sourceEditorPluginId,
    );
    String startupDiagnostics() => [
      'Required Tool Inspections: $_requiredToolInspections',
      'Tool Inspections: ${runtime.extensions.discover(toolActivityInspectionContributions).map((binding) => (binding.value.toolId.value, binding.id.value)).toList()}',
      'Required model-native presentation: ($_reasoningPresentationKind, $_reasoningInspectionId)',
      'Model-native presentations: ${runtime.extensions.discover(modelNativeActivityPresentationContributions).map((binding) => (binding.value.presentationKind, binding.id.value)).toList()}',
      'Required Project Selector: $_localDirectoryProjectPluginId.project-selector / dev.adele.project.local-directory',
      'Project Selectors: ${runtime.extensions.discover(projectSelectorContributions).map((binding) => (binding.id.value, binding.value.projectProviderId.value)).toList()}',
      'Required Task Browser: $_taskBrowserPluginId.task-browser',
      'Task Browsers: ${runtime.extensions.discover(taskBrowserContributions).map((binding) => binding.id.value).toList()}',
      if (hasSource) ...[
        'Required Source display: $sourceEditorPluginId.main-content',
        'Source displays: ${runtime.extensions.discover(displaySourceFileContributions).map((binding) => binding.id.value).toList()}',
      ],
      'Plugin bootstrap: ${runtime.plugins.state}; failure: ${runtime.plugins.failure}',
      'Catalog issues: ${runtime.plugins.catalog?.issues}',
      'Backend activations: ${runtime.plugins.backends.map((backend) => (backend.installation.metadata.id.value, backend.state, backend.failure)).toList()}',
    ].join('\n');
    await pumpUntil(
      tester,
      () =>
          runtime.extensions
              .discover(projectSelectorContributions)
              .any(
                (binding) =>
                    binding.id.value ==
                        '$_localDirectoryProjectPluginId.project-selector' &&
                    binding.value.projectProviderId.value ==
                        'dev.adele.project.local-directory',
              ) &&
          runtime.extensions
              .discover(taskBrowserContributions)
              .any(
                (binding) =>
                    binding.id.value == '$_taskBrowserPluginId.task-browser',
              ) &&
          _requiredToolInspections.entries.every(
            (required) => runtime.extensions
                .discover(toolActivityInspectionContributions)
                .any(
                  (binding) =>
                      binding.value.toolId.value == required.key &&
                      binding.id.value == required.value,
                ),
          ) &&
          runtime.extensions
              .discover(modelNativeActivityPresentationContributions)
              .any(
                (binding) =>
                    binding.value.presentationKind ==
                        _reasoningPresentationKind &&
                    binding.id.value == _reasoningInspectionId,
              ) &&
          (!hasSource ||
              runtime.extensions
                  .discover(displaySourceFileContributions)
                  .any(
                    (binding) =>
                        binding.id.value ==
                        '$sourceEditorPluginId.main-content',
                  )),
      describeFailure: startupDiagnostics,
    );
    try {
      expectRequiredActivityPresentations(runtime.extensions);
      expect(
        TaskBrowserResolver(runtime.extensions).resolve().id.value,
        '$_taskBrowserPluginId.task-browser',
      );
      if (hasSource) {
        expect(
          DisplaySourceFileResolver(runtime.extensions)
              .resolve(
                select: ExtensionId('$sourceEditorPluginId.main-content'),
              )
              .id
              .value,
          '$sourceEditorPluginId.main-content',
        );
      }
    } on Object catch (error) {
      fail('Invalid startup registrations: $error\n${startupDiagnostics()}');
    }
  }

  Future<Directory> copyInstallations(
    Directory parent, {
    Future<Directory> Function()? extraInstallation,
  }) async {
    final copy = await Directory('${parent.path}/installed').create();
    for (final directory in [
      ...await root.list().cast<Directory>().toList(),
      if (extraInstallation != null) await extraInstallation(),
    ]) {
      final installed = await Directory(
        '${copy.path}/${directory.uri.pathSegments.where((s) => s.isNotEmpty).last}',
      ).create();
      await for (final file in directory.list()) {
        await (file as File).copy(
          '${installed.path}/${file.uri.pathSegments.last}',
        );
      }
    }
    return copy;
  }
}

final class NormalProductFixture {
  NormalProductFixture._(this.directory, this.source);
  final Directory directory;
  final Directory source;
  late final runtime = NativeAdeleRuntime(
    ids: MonotonicProductIdSource(seed: 'f3g-product'),
    localStateRoot: () => configurationRoots.localStateRoot,
  );
  final runIds = NormalRunIds();
  final modelCaptures = <(SessionId, RunId)>[];
  final _storage = ProviderStorage();
  late final configurationRoots = storageRootsIn(directory);

  static PlatformStorageRoots storageRootsIn(Directory directory) =>
      PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${directory.path}/config',
        localStateRoot: '${directory.path}/state',
        localDataRoot: '${directory.path}/data',
        cacheRoot: '${directory.path}/cache',
      );

  static Future<NormalProductFixture> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'adele-normal-workbench-run-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final source = Directory('${directory.path}/project');
    await Directory('${source.path}/lib').create(recursive: true);
    await File('${source.path}/$sourcePath').writeAsString(taskText);
    await File('${source.path}/AGENTS.md').writeAsString(agentsText);
    await git(source, ['init', '--initial-branch=main']);
    await git(source, ['add', '.']);
    await git(source, ['commit', '-m', 'Fixture baseline']);
    final fixture = NormalProductFixture._(directory, source);
    addTearDown(fixture.runtime.close);
    return fixture;
  }

  AdeleShell shell(WidgetTester tester) =>
      tester.widget<AdeleShell>(find.byType(AdeleShell));

  RunExecutionStatus status(WidgetTester tester) =>
      tester.widget<RunExecutionStatus>(find.byType(RunExecutionStatus));

  /// Seed a disposable configured record before the application captures its
  /// own startup view. Only the protected storage survives across owners.
  Future<RunModelPreference> prepareOpenAiModel(
    Directory installations,
    HttpServer endpoint, {
    bool attachCredential = true,
  }) async {
    final catalog = await PreparedPluginCatalog.discover(installations.path);
    expect(catalog.issues, isEmpty);
    final settings = GlobalSettingsService(
      catalog: catalog.settings,
      records: catalog.records,
      roots: configurationRoots,
    );
    final credentials = CredentialService(_storage);
    final associations = RecordCredentialService(
      settings: settings,
      credentials: credentials,
    );
    try {
      await createOpenaiApiKeyRecord(
        settings,
        associations,
        id: _workbenchRecordId,
        name: 'Workbench OpenAI',
        endpoint:
            'http://${endpoint.address.address}:${endpoint.port}$_responsesPath',
        apiKey: attachCredential ? workbenchApiKey : null,
      );
      return RunModelPreference(
        providerId: ProviderId(workbenchProviderId),
        modelId: workbenchModel,
      );
    } finally {
      await associations.close();
      await settings.close();
      await credentials.close();
    }
  }

  Future<void> launch(
    WidgetTester tester,
    PreparedApplication prepared, {
    Directory? root,
    String? dartaotruntimeExecutable,
    RunModelPreference? modelPreference,
    PlatformStorageRoots? usingConfigurationRoots,
    NativeAdeleRuntime? usingRuntime,
    RunIdSource? usingRunIds,
    PreparedMainContentHost? mainContentHost,
    Duration exitTimeout = const Duration(seconds: 30),
    Duration exitPreflightThreshold = const Duration(seconds: 5),
    Map<String, List<String>> startupArguments = const {},
  }) async {
    final runtime = usingRuntime ?? this.runtime;
    expect(
      runtime.extensions.discover(orchestrationStrategyContributions),
      isEmpty,
    );
    expect(runtime.extensions.discover(modelToolContributions), isEmpty);
    final previousPicker = FileSelectorPlatform.instance;
    final picker = _DirectoryPicker(source.path);
    FileSelectorPlatform.instance = picker;
    addTearDown(() => FileSelectorPlatform.instance = previousPicker);
    if (modelPreference != null) {
      final binding = runtime.extensions.register(
        point: runModelPreferencesExtensionPoint,
        id: ExtensionId('test.workbench.run-model'),
        value: RunModelPreferenceContribution(
          captureRun: (session, run) async {
            modelCaptures.add((session.id, run));
            return modelPreference;
          },
        ),
      );
      addTearDown(binding.close);
    }
    final callsBeforeStartup = List.of(_storage.calls);
    late Future<void> starting;
    await tester.pumpWidget(
      AdeleApplication(
        createRuntime: () => runtime,
        configurationRoots: usingConfigurationRoots ?? configurationRoots,
        createCredentials: () => CredentialService(_storage),
        runIds: usingRunIds ?? runIds,
        mainContentHost: mainContentHost,
        exitTimeout: exitTimeout,
        exitPreflightThreshold: exitPreflightThreshold,
        bootstrapPlugins: (_) => starting = prepared.start(
          runtime,
          installationRoot: root,
          dartaotruntimeExecutable: dartaotruntimeExecutable,
          startupArguments: startupArguments,
        ),
      ),
    );
    addTearDown(() async {
      await tester.binding.handleRequestAppExit();
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await starting;
    await prepared.verifyStartup(tester, runtime);
    expect(
      _storage.calls,
      callsBeforeStartup,
      reason: 'Startup needs no protected access.',
    );
    expect(picker.calls, 0);
    if (usingRunIds == null) expect(runIds.values, isEmpty);
  }

  Future<void> openTask(WidgetTester tester) async {
    await tap(tester, 'Open Local Directory...');
    await pumpUntil(tester, () => shell(tester).project != null);
    final project = shell(tester).project!;
    expect(project.sourceLocation, source.uri);
    expect(runtime.store.project(project.id), same(project));
    expect(await File('${source.path}/.adele/data.db').exists(), isTrue);
    expect(runtime.store.tasksFor(project.id), isEmpty);
    await createTask(tester, 'Approve installed product work');
  }

  Future<void> createTask(WidgetTester tester, String title) async {
    final previous = shell(tester).task;
    await tap(tester, 'New Task');
    expect(find.text('Task title'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, title);
    await tap(tester, 'Create Task');
    await pumpUntil(
      tester,
      () => shell(tester).task != null && shell(tester).task != previous,
    );
    expect(
      runtime.lifecycle.environmentRuntime.currentMaterialization(
        shell(tester).environment!.id,
      ),
      isNotNull,
    );
    expect(
      runtime.store.primaryEnvironmentFor(shell(tester).task!.id),
      same(shell(tester).environment),
    );
  }
}

ChatSessionServiceClient chatClient(PluginBackendConnection connection) =>
    ChatSessionServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        chatSessionServiceId,
      ),
    );

final class NoReopenIds implements ProductIdSource, RunIdSource {
  int calls = 0;
  Never _allocate(String kind) {
    calls++;
    throw StateError('Displaying retained work must not allocate $kind IDs.');
  }

  @override
  ProjectId nextProjectId() => _allocate('Project');
  @override
  TaskId nextTaskId() => _allocate('Task');
  @override
  EnvironmentId nextEnvironmentId() => _allocate('Environment');
  @override
  SessionId nextSessionId() => _allocate('Session');
  @override
  RunId nextRunId() => _allocate('Run');
}

final class _DirectoryPicker extends FileSelectorPlatform {
  _DirectoryPicker(this.path);
  final String path;
  int calls = 0;
  @override
  Future<String?> getDirectoryPathWithOptions(FileDialogOptions options) async {
    calls++;
    return path;
  }
}

final class NormalRunIds implements RunIdSource {
  final values = <RunId>[];
  @override
  RunId nextRunId() {
    final id = RunId('f3g-run-${values.length + 1}');
    values.add(id);
    return id;
  }
}

// Terminal cursors do not settle. Advance gesture/route animation frames only;
// real process progress is always established by a bounded predicate or marker.
Future<void> terminalUntil(
  WidgetTester tester,
  FutureOr<bool> Function() ready,
  String description,
) async {
  final clock = Stopwatch()..start();
  while (!await ready()) {
    if (clock.elapsed >= const Duration(seconds: 15)) {
      fail('Timed out: $description');
    }
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
  }
  await tester.pump();
}

Future<void> terminalTap(WidgetTester tester, Finder target) async {
  await terminalUntil(tester, () => target.evaluate().isNotEmpty, '$target');
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void expectRequiredActivityPresentations(ExtensionRegistry extensions) {
  final tools = extensions.discover(toolActivityInspectionContributions);
  // Check every semantic ID, not only the required stock subset: unrelated
  // distinct tools are welcome, but ambiguous presentations are not.
  final toolResolver = ToolActivityInspectionResolver(extensions);
  for (final binding in tools) {
    toolResolver.resolve(binding.value.toolId);
  }
  for (final required in _requiredToolInspections.entries) {
    expect(toolResolver.resolve(ToolId(required.key)).id.value, required.value);
  }
  final modelResolver = ModelNativeActivityPresentationResolver(extensions);
  for (final binding in extensions.discover(
    modelNativeActivityPresentationContributions,
  )) {
    modelResolver.resolve(binding.value.presentationKind);
  }
  expect(
    modelResolver.resolve(_reasoningPresentationKind).id.value,
    _reasoningInspectionId,
  );
}

Future<void> pumpUntil(
  WidgetTester tester,
  FutureOr<bool> Function() ready, {
  String Function()? describeFailure,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!await ready() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(Duration.zero);
    await tester.pump();
  }
  expect(
    await ready(),
    isTrue,
    reason:
        'Timed out waiting for installed product state.'
        '${describeFailure == null ? '' : '\n${describeFailure()}'}',
  );
  await composerFrames(tester);
}

Future<void> tap(WidgetTester tester, String label) async {
  final button = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate(
      (widget) => widget is ButtonStyleButton || widget is ListTile,
    ),
  );
  await pumpUntil(tester, () => button.evaluate().isNotEmpty);
  await tester.ensureVisible(button);
  await tester.tap(button);
  await composerFrames(tester);
}

Session currentSession(WidgetTester tester) =>
    tester.widget<MainContentHost>(find.byType(MainContentHost)).session;

Finder composer() => find.descendant(
  of: chatView(),
  matching: find.byType(NativeRichDocumentEditorView),
);

Future<void> composerFrames(WidgetTester tester) async {
  // Native caret/selection animations need bounded frames, not pumpAndSettle.
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Finder chatView() => find.ancestor(
  of: find.descendant(
    of: find.byType(MainContentHost),
    matching: find.text('Ask ADELE...'),
  ),
  matching: find.byWidgetPredicate(
    (widget) => widget is $StatefulWidget$bridge,
  ),
);

Finder sessionRow(SessionId id) => find.ancestor(
  of: find.textContaining(id.value),
  matching: find.byType(ListTile),
);

Future<void> openSession(WidgetTester tester, SessionId id) async {
  final row = sessionRow(id);
  await tester.ensureVisible(row);
  await tester.tap(row);
  await composerFrames(tester);
}

Future<void> selectSettingsSection(WidgetTester tester, String label) async {
  await terminalTap(tester, find.byKey(const ValueKey('settings-section')));
  await terminalTap(tester, find.text(label).last);
}

Future<void> breadcrumb(WidgetTester tester, String key) async {
  final breadcrumb = find.byKey(ValueKey(key));
  await tester.ensureVisible(breadcrumb);
  await tester.tap(breadcrumb);
  await tester.pump();
}

/// Observe the actual stock provider's wire request, before any scripted reply.
Future<Map<String, Object?>> readWorkbenchModelRequest(
  HttpRequest request,
) async {
  expect(request.method, 'POST');
  expect(request.uri.path, _responsesPath);
  expect(
    request.headers.value(HttpHeaders.authorizationHeader),
    'Bearer $workbenchApiKey',
  );
  expect(request.headers.value(HttpHeaders.acceptHeader), 'text/event-stream');
  expect(request.headers.value('ChatGPT-Account-ID'), isNull);
  expect(request.headers.value('session-id'), isNull);
  expect(request.headers.value('x-codex-turn-state'), isNull);
  final body =
      jsonDecode(await utf8.decoder.bind(request).join())
          as Map<String, Object?>;
  expect(body['model'], workbenchModel);
  expect(body['stream'], isTrue);
  expect(body['store'], isFalse);
  return body;
}

Future<void> expectActiveWorkExitConfirmation(WidgetTester tester) async {
  await terminalUntil(
    tester,
    () => find.text('Exit with active work?').evaluate().isNotEmpty,
    'host confirmation for retained active or uncertain work',
  );
  expect(find.byType(AlertDialog), findsOneWidget);
  expect(find.text('Keep Working'), findsOneWidget);
  expect(find.text('Exit ADELE'), findsOneWidget);
}

Future<void> expectIncompleteExitConfirmation(WidgetTester tester) async {
  await terminalUntil(
    tester,
    () => find.text('Exit Anyway').evaluate().isNotEmpty,
    'recoverable non-human preflight wait',
  );
  expect(find.byType(AlertDialog), findsOneWidget);
  expect(
    find.text('The exit check is taking longer than expected'),
    findsOneWidget,
  );
  expect(
    find.textContaining('Unsaved changes or pending operations'),
    findsOneWidget,
  );
  expect(
    find.textContaining('No interrupted Run will automatically resume'),
    findsOneWidget,
  );
  expect(find.text('Keep Working'), findsOneWidget);
}

Future<Map<String, Object?>> sourceSnapshot(
  Directory repository, {
  required Directory taskWorktree,
}) async {
  repository = Directory(await repository.resolveSymbolicLinks());
  final taskPath = await taskWorktree.resolveSymbolicLinks();
  final files = <String, Object?>{};
  Future<void> visit(Directory directory) async {
    await for (final entity in directory.list(followLinks: false)) {
      if (entity.path == '${repository.path}/.git') continue;
      if (entity.path == taskPath) continue;
      // Session and Chat persistence may change only the Project database here.
      final relativePath = entity.path.substring(repository.path.length + 1);
      if (const {
        '.adele/data.db',
        '.adele/data.db-wal',
        '.adele/data.db-shm',
        '.adele/data.db-journal',
      }.contains(relativePath)) {
        continue;
      }
      if (entity is Directory) {
        await visit(entity);
      } else if (entity is File) {
        files[entity.path.substring(repository.path.length + 1)] = await entity
            .readAsBytes();
      } else {
        throw StateError('Unexpected fixture entity ${entity.path}.');
      }
    }
  }

  await visit(repository);
  return {
    'files': files,
    'head': await git(repository, ['rev-parse', 'HEAD']),
    'status': await git(repository, ['status', '--porcelain=v1', '-z']),
    'diff': await git(repository, ['diff', '--binary', 'HEAD']),
    'staged': await git(repository, ['diff', '--cached', '--binary']),
  };
}
