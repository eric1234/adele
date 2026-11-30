import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/plugins/temporary_chatgpt_selection.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';

import '../../../../../../app/test/support/git_worktree_fixture.dart';
import '../../../../../../app/test/support/prepared_normal_product.dart';
import '../../../../../../app/tool/chat_frontend_compiler.dart';
import '../../../../../../app/tool/local_directory_project_frontend_compiler.dart';
import '../../../../../../app/tool/task_browser_frontend_compiler.dart';
import '../../../../../../tools/backend_artifacts.dart';

const _project = 'dev.adele.plugin.local-directory-project';
const _browser = 'dev.adele.plugin.task-browser';
const _backends = {
  gitPluginId: 'plugins/git/packages/backend/bin/git_backend.dart',
  _project:
      'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
  // Enable Send through the real provider registration, without starting a Run.
  openAiPluginId:
      'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
  chatPluginId: 'app/test/support/gated_chat_backend.dart',
};
const _frontends = {chatPluginId, _project, _browser};

final class PreparedDraftNavigation extends PreparedApplication {
  PreparedDraftNavigation(super.repositoryRoot);

  Future<void> prepare() async {
    await createInstallationRoot('adele-chat-draft-navigation-');
    Future<void> compile(String entrypoint, File artifact) async {
      try {
        await compileAotSnapshot(
          dartExecutable: sdk.dart,
          workingDirectory: repositoryRoot,
          entrypoint: entrypoint,
          artifact: artifact,
          stage: 'draft-navigation-$entrypoint',
        );
      } on PluginBuildFailure catch (error) {
        fail(
          '$error\n${error.diagnostic?.stdoutText}\n${error.diagnostic?.stderrText}',
        );
      }
    }

    await compile(
      'packages/plugin_backend_host/bin/adele_backend_host.dart',
      host,
    );
    for (final id in {..._backends.keys, ..._frontends}) {
      final installation = await Directory('${root.path}/$id').create();
      final entrypoint = _backends[id];
      if (entrypoint != null) await compile(entrypoint, backend(id));
      final frontend = File('${installation.path}/frontend.evc');
      switch (id) {
        case chatPluginId:
          await compileChatFrontend(
            repositoryRoot: repositoryRoot,
            artifact: frontend,
          );
        case _project:
          await frontend.writeAsBytes(
            await compileLocalDirectoryProjectFrontend(
              repositoryRoot: repositoryRoot,
            ),
          );
        case _browser:
          await frontend.writeAsBytes(
            await compileTaskBrowserFrontend(repositoryRoot: repositoryRoot),
          );
      }
      await publishStockPluginInstallation(
        repositoryRoot: repositoryRoot,
        installationDirectory: installation,
        pluginId: id,
        displayName: id,
        backend: entrypoint != null,
        frontend: _frontends.contains(id),
      );
    }
  }

  @override
  Future<void> verifyStartup(
    WidgetTester tester,
    NativeAdeleRuntime runtime,
  ) async {
    final plugins = runtime.plugins;
    expect(
      plugins.state,
      ApplicationPluginState.ready,
      reason: '${plugins.failure}',
    );
    expect(plugins.catalog!.issues, isEmpty);
    expect(
      plugins.backends.map((b) => b.installation.metadata.id.value),
      unorderedEquals(_backends.keys),
    );
    for (final backend in plugins.backends) {
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
    expect(
      runtime.registry.providersFor(modelProviderCapability).map((p) => p.id),
      contains(stockChatGptProviderId),
    );
    final extensions = runtime.extensions;
    expect(
      extensions.discover(orchestrationStrategyContributions).single.id,
      chatStrategyExtensionId,
    );
    await pumpUntil(
      tester,
      () =>
          extensions
              .discover(projectSelectorContributions)
              .any(
                (b) =>
                    b.id.value == '$_project.project-selector' &&
                    b.value.projectProviderId.value ==
                        'dev.adele.project.local-directory',
              ) &&
          extensions
              .discover(taskBrowserContributions)
              .any((b) => b.id.value == '$_browser.task-browser') &&
          extensions
              .discover(mainContentContributions)
              .any((b) => b.id.value == '$chatPluginId.presentation'),
      describeFailure: () =>
          'Waiting for the installed Project selector, Task Browser and Chat presentation.',
    );
  }
}
