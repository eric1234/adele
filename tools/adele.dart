import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

// Target listings and test-plan must run before pub workspace bootstrap.
// ignore: avoid_relative_lib_imports
import '../packages/plugin_builder/lib/plugin_builder.dart';
import 'backend_artifacts.dart';
import 'build_timing.dart';
import 'code_editor_dependency.dart';
import 'code_editor_smoke.dart';
import 'contract_artifacts.dart';
import 'flutter_sdk.dart';
import 'rich_editor_dependency.dart';
import 'test_runner.dart';

const int _maximumDefaultTestJobs = 2;

const List<TestTarget> testTargets = <TestTarget>[
  TestTarget(
    name: 'adele_tools',
    path: '.',
    executable: 'dart',
    arguments: <String>['test'],
    testDirectory: 'test/tools',
    ciShards: 2,
    // Approximate 10-second file-slot costs from CI 847/848/850/851. Keep
    // Dart's default file concurrency: two suites overlap on a hosted runner.
    ciTestFileCosts: <String, int>{
      'test/tools/adele_test.dart': 5,
      'test/tools/code_editor_dependency_test.dart': 3,
      'test/tools/desktop_backend_compile_failure_test.dart': 4,
      'test/tools/desktop_build_inputs_test.dart': 4,
      'test/tools/desktop_final_input_fence_test.dart': 9,
      'test/tools/desktop_frontend_compile_failure_test.dart': 10,
      'test/tools/desktop_identity_invalidation_test.dart': 9,
      'test/tools/desktop_launcher_routing_test.dart': 10,
      'test/tools/desktop_publication_recovery_test.dart': 10,
      'test/tools/desktop_source_invalidation_test.dart': 15,
      'test/tools/desktop_tool_cache_test.dart': 11,
      'test/tools/stock_installation_publication_test.dart': 6,
    },
  ),
  TestTarget(
    name: 'adele_contract',
    path: 'packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'contract_codegen',
    path: 'packages/contract_codegen',
    executable: 'dart',
    arguments: <String>['test'],
    testConcurrency: 2,
    ciTestConcurrency: 4,
  ),
  TestTarget(
    name: 'adele_plugin_api',
    path: 'packages/plugin_api',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_plugin_backend_support',
    path: 'packages/plugin_backend_support',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_product',
    path: 'packages/product',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_core_extensions',
    path: 'packages/core_extensions',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_project_storage',
    path: 'packages/project_storage',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_platform_storage',
    path: 'packages/platform_storage',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_credential_store',
    path: 'packages/credential_store',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_credential_store_native',
    path: '.',
    executable: 'dart',
    arguments: <String>['tools/adele.dart', 'test-credential-store-native'],
  ),
  TestTarget(
    name: 'adele_toml_document',
    path: 'packages/toml_document',
    executable: 'dart',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'adele_configuration_store',
    path: 'packages/configuration_store',
    executable: 'dart',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'adele_settings',
    path: 'packages/settings',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_settings_host',
    path: 'packages/settings_host',
    executable: 'dart',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'adele_ui',
    path: 'packages/ui',
    executable: 'flutter',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_orchestration',
    path: 'packages/orchestration',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_environment',
    path: 'packages/environment',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_model_tool',
    path: 'packages/model_tool',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_model_provider',
    path: 'packages/model_provider',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_capabilities',
    path: 'packages/capabilities',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'agent_kernel',
    path: 'packages/agent_kernel',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'plugin_builder',
    path: 'packages/plugin_builder',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'plugin_runtime',
    path: 'packages/plugin_runtime',
    executable: 'dart',
    arguments: <String>['test', '--timeout', '10s'],
  ),
  TestTarget(
    name: 'plugin_backend_host',
    path: 'packages/plugin_backend_host',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'resource_inspector_contract',
    path: 'plugins/resource_inspector/packages/contract',
    executable: 'dart',
    arguments: <String>['test', '--timeout', '4m'],
  ),
  TestTarget(
    name: 'resource_inspector_consumer',
    path: 'plugins/resource_inspector/packages/consumer',
    executable: 'flutter',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'git_backend',
    path: 'plugins/git/packages/backend',
    executable: 'dart',
    arguments: <String>['test', '--timeout', '4m'],
    ciTestConcurrency: 1,
    ciShards: 7,
    linuxPtyDeps: true,
    // Rounded 10-second allocation hints from GitHub run 40231647341, with
    // review cases regrouped by suite. Not a discovery allowlist or timeouts.
    // New *_test.dart files are included automatically with cost 1 (~10s).
    ciTestFileCosts: <String, int>{
      'test/backend_host_integration_test.dart': 2,
      'test/buffered_process_test.dart': 3,
      'test/git_hunk_apply_feasibility_test.dart': 3,
      'test/git_portable_review_approval_test.dart': 17,
      'test/git_portable_review_deletion_safety_test.dart': 13,
      'test/git_portable_review_deletion_transitions_test.dart': 13,
      'test/git_portable_review_layer_safety_test.dart': 19,
      'test/git_portable_review_layer_transitions_test.dart': 6,
      'test/git_portable_review_new_file_test.dart': 15,
      'test/git_portable_review_tracked_file_test.dart': 6,
      'test/git_portable_unstaged_snapshot_test.dart': 13,
      'test/git_worktree_environment_provider_test.dart': 3,
      'test/pty_host_test.dart': 2,
      'test/terminal_resources_test.dart': 2,
    },
  ),
  TestTarget(
    name: 'git_desktop_tests',
    path: 'plugins/git/packages/desktop_tests',
    executable: 'flutter',
    arguments: <String>['test'],
    ciTestConcurrency: 1,
    nativeToml: true,
  ),
  TestTarget(
    name: 'filesystem_tools_plugin',
    path: 'plugins/filesystem_tools',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'filesystem_tools_backend',
    path: 'plugins/filesystem_tools/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'filesystem_tools_frontend',
    path: 'plugins/filesystem_tools/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'search_tools_plugin',
    path: 'plugins/search_tools',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'search_tools_backend',
    path: 'plugins/search_tools/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    // The desktop test dependency runs its native TOML hook even under Dart.
    nativeToml: true,
  ),
  TestTarget(
    name: 'mcp_backend',
    path: 'plugins/mcp/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'command_tools_plugin',
    path: 'plugins/command_tools',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'command_tools_backend',
    path: 'plugins/command_tools/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    // The hosted Command suite's desktop dev dependency brings native hooks.
    nativeToml: true,
  ),
  TestTarget(
    name: 'command_tools_contract',
    path: 'plugins/command_tools/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'command_tools_frontend',
    path: 'plugins/command_tools/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'agents_md_plugin',
    path: 'plugins/agents_md',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'agents_md_backend',
    path: 'plugins/agents_md/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    // The desktop adapter used by the integration test brings the TOML hook.
    nativeToml: true,
  ),
  TestTarget(
    name: 'agent_configuration_contract',
    path: 'plugins/agent_configuration/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'agent_configuration_backend',
    path: 'plugins/agent_configuration/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'agent_configuration_frontend',
    path: 'plugins/agent_configuration/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'model_configuration_contract',
    path: 'plugins/model_configuration/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'model_configuration_backend',
    path: 'plugins/model_configuration/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'model_configuration_frontend',
    path: 'plugins/model_configuration/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'conservative_tool_policy_backend',
    path: 'plugins/conservative_tool_policy/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    // The prepared policy suite's desktop dev dependency brings native hooks.
    nativeToml: true,
  ),
  TestTarget(
    name: 'chat_strategy_contract',
    path: 'plugins/chat_strategy/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'chat_strategy_backend',
    path: 'plugins/chat_strategy/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
    // Hosted Chat tests use the desktop dev dependency and its native hooks.
    nativeToml: true,
  ),
  TestTarget(
    name: 'chat_strategy_frontend',
    path: 'plugins/chat_strategy/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'session_evaluator_contract',
    path: 'plugins/session_evaluator/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'session_evaluator_backend',
    path: 'plugins/session_evaluator/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'session_evaluator_frontend',
    path: 'plugins/session_evaluator/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'local_directory_project_backend',
    path: 'plugins/local_directory_project/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'local_directory_project_frontend',
    path: 'plugins/local_directory_project/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'task_browser_frontend',
    path: 'plugins/task_browser/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'terminal_frontend',
    path: 'plugins/terminal/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'diff_viewer_contract',
    path: 'plugins/diff_viewer/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'diff_viewer_backend',
    path: 'plugins/diff_viewer/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'diff_viewer_frontend',
    path: 'plugins/diff_viewer/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'source_editor_frontend',
    path: 'plugins/source_editor/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeCodeEditor: true,
    nativeToml: true,
  ),
  TestTarget(
    name: 'scripted_model_contract',
    path: 'plugins/scripted_model/packages/contract',
    executable: 'dart',
    arguments: <String>['test', '--timeout', '4m'],
  ),
  TestTarget(
    name: 'scripted_model_backend',
    path: 'plugins/scripted_model/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'openai_model_provider_backend',
    path: 'plugins/openai/packages/backend',
    executable: 'dart',
    arguments: <String>['test', '--timeout', '4m'],
  ),
  TestTarget(
    name: 'openai_contract',
    path: 'plugins/openai/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'openai_frontend',
    path: 'plugins/openai/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
    nativeToml: true,
  ),
  TestTarget(
    name: 'workspace_demo_contract',
    path: 'plugins/workspace_demo/packages/contract',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'workspace_demo_backend',
    path: 'plugins/workspace_demo/packages/backend',
    executable: 'dart',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'workspace_demo_frontend',
    path: 'plugins/workspace_demo/packages/frontend',
    executable: 'flutter',
    arguments: <String>['test'],
  ),
  TestTarget(
    name: 'adele_desktop',
    path: 'app',
    executable: 'flutter',
    arguments: <String>['test'],
    ciTestConcurrency: 1,
    ciShards: 4,
    // Approximate 10-second allocation hints from CI runs 800/801, replayed
    // against 802/803. Unlisted files are still discovered and cost 1.
    ciTestFileCosts: <String, int>{
      // Retained Settings and startup authority: 11s for three AOTs, 13s for
      // the five cases in a focused run (excludes Flutter load/native hooks).
      'test/core/openai_record_startup_integration_test.dart': 2,
      'test/prepared_environment_buffered_process_integration_test.dart': 3,
      'test/prepared_environment_capability_integration_test.dart': 2,
      // Host-only portable Git cases: serial case intervals plus probe setup.
      'test/prepared_portable_git_integration_test.dart': 4,
      'test/record_credential_settings_dialog_test.dart': 3,
      'test/record_settings_dialog_test.dart': 5,
    },
    linuxDesktopDeps: true,
    linuxPtyDeps: true,
    nativeCodeEditor: true,
    nativeToml: true,
  ),
  TestTarget(
    name: 'adele_plugin_interactions',
    path: 'app',
    executable: 'flutter',
    arguments: <String>['test'],
    testDirectory: 'plugin_interactions_test',
    ciTestConcurrency: 1,
    ciShards: 3,
    // Run 867 serial file-completion intervals in roughly 10-second units.
    // Exclude worker startup through the reporter spacer; the first file still
    // includes suite loading. Unlisted files cost 1.
    ciTestFileCosts: <String, int>{
      'plugin_interactions_test/configuration/openai_model_browser_interaction_test.dart':
          2,
      'plugin_interactions_test/evidence/session_evaluator_interaction_test.dart':
          3,
      'plugin_interactions_test/execution/command_output_capture_integration_test.dart':
          7,
      'plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart':
          2,
      // Fresh host and four backend AOTs plus execution: ~24s locally.
      'plugin_interactions_test/execution/remote_model_tool_interaction_test.dart':
          2,
      'plugin_interactions_test/review/prepared_diff_git_integration_test.dart':
          25,
      'plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart':
          8,
      // Add one unit for the five shutdown cases: 10s on desktop in CI 876,
      // including a Review compile the workbench no longer needs to repeat.
      'plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart':
          16,
    },
    linuxPtyDeps: true,
    nativeCodeEditor: true,
    // Preparation only. Re-audit if a suite or its fixtures start an editor.
    nativeCodeEditorExemptFiles: {
      'plugin_interactions_test/agent/environment_read_agent_integration_test.dart',
      'plugin_interactions_test/agent/live/openai_source_coding_live_test.dart',
      'plugin_interactions_test/agent/live/openai_source_mutation_live_test.dart',
      'plugin_interactions_test/agent/live/openai_source_validation_live_test.dart',
      'plugin_interactions_test/agent/openai_provider_integration_test.dart',
      'plugin_interactions_test/agent/phase_iv_agent_integration_test.dart',
      'plugin_interactions_test/agent/support/resource_inspector_tool_executable_test.dart',
      'plugin_interactions_test/agent/support/source_read_evidence_test.dart',
      'plugin_interactions_test/configuration/model_preset_selector_interaction_test.dart',
      'plugin_interactions_test/configuration/openai_model_browser_interaction_test.dart',
      'plugin_interactions_test/console/prepared_console_residency_interaction_test.dart',
      'plugin_interactions_test/evidence/session_evaluator_interaction_test.dart',
      'plugin_interactions_test/execution/command_output_capture_integration_test.dart',
      'plugin_interactions_test/execution/configured_chatgpt_execution_interaction_test.dart',
      'plugin_interactions_test/execution/conservative_tool_policy_chat_interaction_test.dart',
      'plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart',
      'plugin_interactions_test/execution/native_model_tool_composition_interaction_test.dart',
      'plugin_interactions_test/execution/remote_model_tool_interaction_test.dart',
      'plugin_interactions_test/inspection/tool_inspection_interaction_test.dart',
      'plugin_interactions_test/project/durable_project_git_interaction_test.dart',
      'plugin_interactions_test/review/durable_review_feedback_interaction_test.dart',
      'plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart',
      'plugin_interactions_test/startup/git_openai_startup_interaction_test.dart',
    },
    nativeToml: true,
  ),
];

const List<({String name, String path, bool flutter})>
analysisTargets = <({String name, String path, bool flutter})>[
  (name: 'adele_desktop', path: 'app', flutter: true),
  (name: 'adele_plugin_api', path: 'packages/plugin_api', flutter: false),
  (
    name: 'adele_plugin_backend_support',
    path: 'packages/plugin_backend_support',
    flutter: false,
  ),
  (name: 'adele_product', path: 'packages/product', flutter: false),
  (
    name: 'adele_project_storage',
    path: 'packages/project_storage',
    flutter: false,
  ),
  (
    name: 'adele_platform_storage',
    path: 'packages/platform_storage',
    flutter: false,
  ),
  (name: 'adele_toml_document', path: 'packages/toml_document', flutter: false),
  (
    name: 'adele_credential_store',
    path: 'packages/credential_store',
    flutter: false,
  ),
  (
    name: 'adele_configuration_store',
    path: 'packages/configuration_store',
    flutter: false,
  ),
  (name: 'adele_settings', path: 'packages/settings', flutter: false),
  (name: 'adele_settings_host', path: 'packages/settings_host', flutter: false),
  (
    name: 'adele_core_extensions',
    path: 'packages/core_extensions',
    flutter: false,
  ),
  (name: 'adele_ui', path: 'packages/ui', flutter: true),
  (name: 'adele_orchestration', path: 'packages/orchestration', flutter: false),
  (name: 'adele_environment', path: 'packages/environment', flutter: false),
  (name: 'adele_model_tool', path: 'packages/model_tool', flutter: false),
  (name: 'adele_contract', path: 'packages/contract', flutter: false),
  (
    name: 'adele_model_provider',
    path: 'packages/model_provider',
    flutter: false,
  ),
  (name: 'contract_codegen', path: 'packages/contract_codegen', flutter: false),
  (name: 'adele_capabilities', path: 'packages/capabilities', flutter: false),
  (name: 'plugin_runtime', path: 'packages/plugin_runtime', flutter: false),
  (
    name: 'plugin_backend_host',
    path: 'packages/plugin_backend_host',
    flutter: false,
  ),
  (name: 'plugin_builder', path: 'packages/plugin_builder', flutter: false),
  (name: 'agent_kernel', path: 'packages/agent_kernel', flutter: false),
  (name: 'scripted_model', path: 'plugins/scripted_model', flutter: false),
  (name: 'openai_plugin', path: 'plugins/openai', flutter: false),
  (
    name: 'openai_contract',
    path: 'plugins/openai/packages/contract',
    flutter: false,
  ),
  (
    name: 'openai_frontend',
    path: 'plugins/openai/packages/frontend',
    flutter: true,
  ),
  (name: 'git', path: 'plugins/git', flutter: false),
  (
    name: 'filesystem_tools_plugin',
    path: 'plugins/filesystem_tools',
    flutter: false,
  ),
  (name: 'search_tools_plugin', path: 'plugins/search_tools', flutter: false),
  (
    name: 'filesystem_tools_backend',
    path: 'plugins/filesystem_tools/packages/backend',
    flutter: false,
  ),
  (
    name: 'search_tools_backend',
    path: 'plugins/search_tools/packages/backend',
    flutter: false,
  ),
  (name: 'mcp_backend', path: 'plugins/mcp/packages/backend', flutter: false),
  (name: 'command_tools_plugin', path: 'plugins/command_tools', flutter: false),
  (
    name: 'command_tools_contract',
    path: 'plugins/command_tools/packages/contract',
    flutter: false,
  ),
  (
    name: 'command_tools_backend',
    path: 'plugins/command_tools/packages/backend',
    flutter: false,
  ),
  (
    name: 'filesystem_tools_frontend',
    path: 'plugins/filesystem_tools/packages/frontend',
    flutter: true,
  ),
  (
    name: 'command_tools_frontend',
    path: 'plugins/command_tools/packages/frontend',
    flutter: true,
  ),
  (name: 'agents_md_plugin', path: 'plugins/agents_md', flutter: false),
  (
    name: 'agents_md_backend',
    path: 'plugins/agents_md/packages/backend',
    flutter: false,
  ),
  (
    name: 'agent_configuration_contract',
    path: 'plugins/agent_configuration/packages/contract',
    flutter: false,
  ),
  (
    name: 'agent_configuration_backend',
    path: 'plugins/agent_configuration/packages/backend',
    flutter: false,
  ),
  (
    name: 'agent_configuration_frontend',
    path: 'plugins/agent_configuration/packages/frontend',
    flutter: true,
  ),
  (
    name: 'model_configuration_contract',
    path: 'plugins/model_configuration/packages/contract',
    flutter: false,
  ),
  (
    name: 'model_configuration_backend',
    path: 'plugins/model_configuration/packages/backend',
    flutter: false,
  ),
  (
    name: 'model_configuration_frontend',
    path: 'plugins/model_configuration/packages/frontend',
    flutter: true,
  ),
  (
    name: 'conservative_tool_policy_backend',
    path: 'plugins/conservative_tool_policy/packages/backend',
    flutter: false,
  ),
  (
    name: 'chat_strategy_contract',
    path: 'plugins/chat_strategy/packages/contract',
    flutter: false,
  ),
  (
    name: 'chat_strategy_backend',
    path: 'plugins/chat_strategy/packages/backend',
    flutter: false,
  ),
  (
    name: 'chat_strategy_frontend',
    path: 'plugins/chat_strategy/packages/frontend',
    flutter: true,
  ),
  (
    name: 'session_evaluator_contract',
    path: 'plugins/session_evaluator/packages/contract',
    flutter: false,
  ),
  (
    name: 'session_evaluator_backend',
    path: 'plugins/session_evaluator/packages/backend',
    flutter: false,
  ),
  (
    name: 'session_evaluator_frontend',
    path: 'plugins/session_evaluator/packages/frontend',
    flutter: true,
  ),
  (
    name: 'local_directory_project_backend',
    path: 'plugins/local_directory_project/packages/backend',
    flutter: false,
  ),
  (
    name: 'local_directory_project_frontend',
    path: 'plugins/local_directory_project/packages/frontend',
    flutter: true,
  ),
  (
    name: 'task_browser_frontend',
    path: 'plugins/task_browser/packages/frontend',
    flutter: true,
  ),
  (
    name: 'terminal_frontend',
    path: 'plugins/terminal/packages/frontend',
    flutter: true,
  ),
  (
    name: 'diff_viewer_contract',
    path: 'plugins/diff_viewer/packages/contract',
    flutter: false,
  ),
  (
    name: 'diff_viewer_backend',
    path: 'plugins/diff_viewer/packages/backend',
    flutter: false,
  ),
  (
    name: 'diff_viewer_frontend',
    path: 'plugins/diff_viewer/packages/frontend',
    flutter: true,
  ),
  (
    name: 'source_editor_frontend',
    path: 'plugins/source_editor/packages/frontend',
    flutter: true,
  ),
  (name: 'git_backend', path: 'plugins/git/packages/backend', flutter: false),
  (
    name: 'git_desktop_tests',
    path: 'plugins/git/packages/desktop_tests',
    flutter: true,
  ),
  (
    name: 'openai_model_provider_backend',
    path: 'plugins/openai/packages/backend',
    flutter: false,
  ),
  (
    name: 'scripted_model_contract',
    path: 'plugins/scripted_model/packages/contract',
    flutter: false,
  ),
  (
    name: 'scripted_model_backend',
    path: 'plugins/scripted_model/packages/backend',
    flutter: false,
  ),
  (name: 'workspace_demo', path: 'plugins/workspace_demo', flutter: false),
  (
    name: 'resource_inspector',
    path: 'plugins/resource_inspector',
    flutter: false,
  ),
  (
    name: 'resource_inspector_contract',
    path: 'plugins/resource_inspector/packages/contract',
    flutter: false,
  ),
  (
    name: 'resource_inspector_basic_backend',
    path: 'plugins/resource_inspector/packages/basic_backend',
    flutter: false,
  ),
  (
    name: 'resource_inspector_alternate_backend',
    path: 'plugins/resource_inspector/packages/alternate_backend',
    flutter: false,
  ),
  (
    name: 'resource_inspector_consumer',
    path: 'plugins/resource_inspector/packages/consumer',
    flutter: true,
  ),
  (
    name: 'workspace_demo_contract',
    path: 'plugins/workspace_demo/packages/contract',
    flutter: false,
  ),
  (
    name: 'workspace_demo_backend',
    path: 'plugins/workspace_demo/packages/backend',
    flutter: false,
  ),
  (
    name: 'workspace_demo_frontend',
    path: 'plugins/workspace_demo/packages/frontend',
    flutter: true,
  ),
];

final class AnalysisTarget {
  const AnalysisTarget._(
    this.name,
    this.runner,
    this.checks, {
    this.fromRoot = false,
  });

  final String name;
  final String runner;
  final List<({String label, String path})> checks;
  final bool fromRoot;

  String get listing =>
      [name, runner, for (final check in checks) check.path].join('\t');
}

// The two root checks are not packages with their own pubspecs.
const _toolsAnalysis = AnalysisTarget._('adele_tools', 'dart', [
  (label: 'repository tools', path: 'tools'),
  (label: 'repository tool tests', path: 'test/tools'),
], fromRoot: true);

final _analysisByName = {
  _toolsAnalysis.name: _toolsAnalysis,
  for (final package in analysisTargets)
    package.name: AnalysisTarget._(
      package.name,
      package.flutter ? 'flutter' : 'dart',
      [(label: package.name, path: package.path)],
    ),
};

String? _parseListFilter(String command, List<String> arguments) {
  if (arguments.length == 1) return null;
  final filter = switch (arguments) {
    ['--list', '--filter', final value] ||
    ['--filter', final value, '--list'] when !value.startsWith('--') => value,
    ['--list', final option] || [final option, '--list']
        when option.startsWith('--filter=') =>
      option.substring('--filter='.length),
    _ => null,
  };
  if (filter == null || filter.trim().isEmpty) {
    throw TestUsageException(
      '$command --list accepts only one optional --filter with a nonblank substring.',
    );
  }
  return filter;
}

void _printListing(Iterable<String> rows) {
  var found = false;
  for (final row in rows) {
    stdout.writeln(row);
    found = true;
  }
  if (!found) stdout.writeln('No targets matched the filter.');
}

({bool list, Iterable<AnalysisTarget> targets}) parseAnalysisOptions(
  List<String> arguments,
) {
  Never invalid(String message) => throw TestUsageException(
    '$message See `dart tools/adele.dart analyze --list` for available targets.',
  );

  if (arguments.contains('--list')) {
    final filter = _parseListFilter('analyze', arguments);
    return (
      list: true,
      targets: _analysisByName.values.where(
        (target) =>
            filter == null ||
            target.name.contains(filter) ||
            target.checks.any((check) => check.path.contains(filter)),
      ),
    );
  }
  if (arguments.isEmpty) return (list: false, targets: _analysisByName.values);

  final selected = <AnalysisTarget>{};
  for (var index = 0; index < arguments.length; index++) {
    final argument = arguments[index];
    final String name;
    if (argument == '--target') {
      if (++index == arguments.length) invalid('--target requires a name.');
      name = arguments[index];
    } else if (argument.startsWith('--target=')) {
      name = argument.substring('--target='.length);
    } else if (argument == '--filter' || argument.startsWith('--filter=')) {
      invalid('--filter requires --list.');
    } else {
      invalid('Unexpected analyze argument: "$argument".');
    }
    if (name.trim().isEmpty || name.startsWith('-')) {
      invalid('--target requires a name, got "$name".');
    }
    final target = _analysisByName[name];
    if (target == null) invalid('Unknown analysis target: "$name".');
    selected.add(target);
  }
  return (list: false, targets: selected);
}

Future<void> main(List<String> arguments) async {
  final launcherTimer = Stopwatch()..start();
  var launcherSucceeded = false;
  if (arguments.isEmpty) {
    _usage();
    exitCode = 64;
    return;
  }

  try {
    switch (arguments.first) {
      case 'help':
      case '--help':
        _usage();
        return;
      case 'prepare-code-editor':
      case 'prepare-rich-editor':
        var reprepare = false;
        File? archive;
        for (var index = 1; index < arguments.length; index++) {
          final option = arguments[index];
          if (option == '--reprepare' && !reprepare) {
            reprepare = true;
          } else if (option == '--archive' &&
              archive == null &&
              index + 1 < arguments.length &&
              !arguments[index + 1].startsWith('--')) {
            archive = File(arguments[++index]);
          } else {
            throw TestUsageException(
              '${arguments.first} takes only [--reprepare] [--archive FILE].',
            );
          }
        }
        await (arguments.first == 'prepare-code-editor'
            ? prepareCodeEditorSource
            : prepareRichEditorSource)(
          Directory.current,
          archive: archive,
          reprepare: reprepare,
        );
        return;
      case 'build-code-editor-tests':
        if (arguments.length != 1) {
          throw const TestUsageException(
            'build-code-editor-tests takes no options.',
          );
        }
        stdout.writeln(
          (await buildNativeCodeEditorForTests(Directory.current)).path,
        );
        return;
      case 'editor-smoke':
        if (arguments.length < 2 ||
            arguments.length > 4 ||
            arguments[1] != 'linux' ||
            arguments.skip(2).toSet().length != arguments.length - 2 ||
            arguments
                .skip(2)
                .any(
                  (option) =>
                      option != '--prepare-only' && option != '--workspace',
                )) {
          throw const TestUsageException(
            'editor-smoke requires linux [--workspace] [--prepare-only].',
          );
        }
        final workspace = arguments.contains('--workspace');
        final toolStats = workspace
            ? await desktopPreparationToolStats(Directory.current)
            : null;
        final sdk = await resolveFlutterSdk(
          Directory.current,
          requireAot: workspace,
        );
        await withRichEditorSource(
          Directory.current,
          (_) => runCodeEditorSmoke(
            Directory.current,
            prepareOnly: arguments.contains('--prepare-only'),
            sdk: sdk,
            workspace: workspace,
            initialToolStats: toolStats,
          ),
        );
        return;
      case 'bootstrap':
      case 'resolve-workspace':
        if (arguments.length != 1) {
          throw TestUsageException('${arguments.first} takes no options.');
        }
        final sdk = await resolveFlutterSdk(Directory.current);
        await _withEditorSources(Directory.current, (_) async {
          await _run(
            'workspace dependency resolution',
            sdk.flutter,
            <String>['pub', 'get'],
            environment: sdk.environment,
          );
          await _run('workspace package listing', sdk.dart, <String>[
            'pub',
            'workspace',
            'list',
          ], environment: sdk.environment);
          if (arguments.first == 'bootstrap') {
            await _generate(sdk);
          }
        });
        return;
      case 'format':
      case 'generate':
        if (arguments.length > 2 ||
            arguments.length == 2 && arguments.last != '--check') {
          throw TestUsageException('${arguments.first} takes only [--check].');
        }
        final sdk = await resolveFlutterSdk(Directory.current);
        if (arguments.first == 'format') {
          await _format(sdk, check: arguments.length == 2);
        } else {
          await _generate(sdk, arguments.sublist(1));
        }
        return;
      case 'clean-contracts':
        if (arguments.length != 1) {
          throw const TestUsageException('clean-contracts takes no options.');
        }
        await _generate(await resolveFlutterSdk(Directory.current), [
          '--clean',
        ]);
        return;
      case 'analyze':
        final options = parseAnalysisOptions(arguments.sublist(1));
        if (options.list) {
          _printListing(options.targets.map((target) => target.listing));
          return;
        }
        final incremental = _localValidation;
        await _analyze(
          await resolveFlutterSdk(Directory.current, requireAot: incremental),
          options.targets,
          launcherTimer,
          incremental: incremental,
        );
        return;
      case 'check':
      case 'test':
        final check = arguments.first == 'check';
        if (check && arguments.length != 1) {
          throw const TestUsageException('check takes no options.');
        }
        final options = parseTestOptions(arguments.sublist(1));
        if (options.listing case final targets?) {
          _printListing(
            targets.map(
              (target) =>
                  '${target.name}\t${target.executable}\t${target.path}',
            ),
          );
          return;
        }
        final testFiles = _discoverTestFiles(options);
        final incremental = !check && !options.ci && _localValidation;
        final sdk = await resolveFlutterSdk(
          Directory.current,
          requireAot: incremental,
        );
        if (check) {
          await _generate(sdk, ['--check']);
          await _format(sdk, check: true);
          // Each validation phase reports its own time, not earlier checks.
          launcherTimer.reset();
          await _analyze(sdk, _analysisByName.values, launcherTimer);
          launcherTimer.reset();
        }
        exitCode = await _runTests(
          sdk,
          options,
          testFiles,
          launcherTimer,
          incremental: incremental,
        );
        return;
      case 'test-credential-store-native':
        if (arguments.length != 1) {
          throw const TestUsageException(
            'test-credential-store-native takes no options.',
          );
        }
        for (final command in <List<String>>[
          ['test', '--locked'],
          [
            'clippy',
            '--locked',
            '--all-targets',
            '--features',
            'fixture-probe',
            '--',
            '-D',
            'warnings',
          ],
        ]) {
          await _run(
            'credential store native ${command.first}',
            'rustup',
            ['run', '1.93.0', 'cargo', ...command],
            workingDirectory: 'packages/credential_store/native',
            environment: Map.of(Platform.environment)..remove(editorTestLoader),
          );
        }
        return;
      case 'test-plan':
        if (arguments.length != 2 || arguments[1] != '--json') {
          throw const TestUsageException('test-plan requires exactly --json.');
        }
        stdout.writeln(testPlanJson());
        return;
      case 'run':
      case 'build':
        _validateDesktopArguments(arguments);
        final String target = arguments.length > 1
            ? arguments[1]
            : _defaultDesktopDevice();
        final String mode = _mode(arguments);
        final toolStats = target == 'linux'
            ? await desktopPreparationToolStats(Directory.current)
            : null;
        final sdk = await timeBuildStage(
          'flutter-sdk-inspection',
          () => resolveFlutterSdk(
            Directory.current,
            requireAot: target == 'linux',
          ),
        );
        final sourceTimer = Stopwatch()..start();
        await _withEditorSources(Directory.current, (_) async {
          reportBuildTiming('editor-source-preparation', sourceTimer);
          if (target != 'linux') {
            await _generate(sdk);
          }
          final List<String> defines = target == 'linux'
              ? await prepareDesktopPluginDefines(
                  repositoryRoot: Directory.current,
                  sdk: sdk,
                  initialToolStats: toolStats,
                  incrementalContracts: true,
                )
              : const <String>[];
          await timeBuildStage(
            'flutter-${arguments.first}',
            () => _run(
              'adele_desktop $target ${arguments.first}',
              sdk.flutter,
              <String>[
                arguments.first,
                if (arguments.first == 'run') '-d',
                target,
                '--$mode',
                if (target == 'linux') '--target=lib/main.dart',
                ...defines,
              ],
              workingDirectory: 'app',
              environment: {...sdk.environment, 'RUST_MIN_STACK': '16777216'},
            ),
          );
        });
        launcherSucceeded = true;
        return;
      case 'smoke':
        _validateDesktopArguments(arguments);
        final String target = arguments.length > 1
            ? arguments[1]
            : _defaultDesktopDevice();
        if (target != 'linux') {
          throw UnsupportedError(
            'Development runtime smoke is currently implemented for Linux only.',
          );
        }
        final String mode = _mode(arguments) == 'debug'
            ? 'profile'
            : _mode(arguments);
        if (!_developmentInputs.every(Platform.environment.containsKey)) {
          throw StateError(
            'Development smoke requires repository, plugin, and development directories.',
          );
        }
        final sdk = await resolveFlutterSdk(
          Directory.current,
          requireAot: true,
        );
        await _withEditorSources(Directory.current, (_) async {
          await _generate(sdk);
          await _run(
            'adele_desktop $target $mode build',
            sdk.flutter,
            <String>[
              'build',
              target,
              '--$mode',
              '--target=tool/development_runtime_smoke/main.dart',
              ..._developmentDefines(sdk),
            ],
            workingDirectory: 'app',
            environment: {...sdk.environment, 'RUST_MIN_STACK': '16777216'},
          );
          await _run(
            'adele_desktop $target $mode runtime smoke',
            'app/build/linux/x64/$mode/bundle/adele_desktop',
            const <String>[],
            environment: sdk.environment,
          );
        });
        return;
      default:
        _usage();
        exitCode = 64;
        return;
    }
  } on TestUsageException catch (failure) {
    stderr.writeln('ERROR: ${failure.message}');
    _usage();
    exitCode = 64;
  } on _CommandFailure catch (failure) {
    stderr.writeln(
      'FAILED: ${failure.label} exited with code ${failure.exitCode}.',
    );
    exitCode = failure.exitCode;
  } on PluginBuildFailure catch (failure) {
    stderr.writeln('FAILED: $failure');
    final int? compilerExitCode = failure.diagnostic?.exitCode;
    exitCode = compilerExitCode != null && compilerExitCode != 0
        ? compilerExitCode
        : 1;
  } on StateError catch (failure) {
    stderr.writeln('FAILED: ${failure.message}');
    exitCode = 1;
  } finally {
    if (arguments.first == 'run' || arguments.first == 'build') {
      reportBuildTiming(
        'launcher-total',
        launcherTimer,
        launcherSucceeded ? 'done' : 'failed',
      );
    }
  }
}

int defaultTestJobs([int? numberOfProcessors]) {
  return math.min(
    _maximumDefaultTestJobs,
    math.max(1, numberOfProcessors ?? Platform.numberOfProcessors),
  );
}

int parseTestJobs(List<String> arguments, {int? numberOfProcessors}) {
  return parseTestOptions(
    arguments,
    numberOfProcessors: numberOfProcessors,
  ).jobs;
}

final class TestOptions {
  const TestOptions({
    required this.jobs,
    required this.ci,
    this.listing,
    this.targets = const [],
    this.shard,
    this.files = const [],
    this.nameFilter,
  });

  final bool ci;
  final int jobs;
  final Iterable<TestTarget>? listing;
  final List<TestTarget> targets;
  final int? shard;
  final List<String> files;
  final TestNameFilter? nameFilter;

  bool get focused => files.isNotEmpty || nameFilter != null;
}

TestOptions parseTestOptions(
  List<String> arguments, {
  int? numberOfProcessors,
}) {
  if (arguments.contains('--list')) {
    final filter = _parseListFilter('test', arguments);
    return TestOptions(
      jobs: defaultTestJobs(numberOfProcessors),
      ci: false,
      listing: testTargets.where(
        (target) =>
            filter == null ||
            target.name.contains(filter) ||
            target.path.contains(filter),
      ),
    );
  }
  int? jobs;
  final selected = <TestTarget>[];
  int? shard;
  final files = <String>{};
  TestNameFilter? nameFilter;
  bool ci = false;
  for (int index = 0; index < arguments.length; index++) {
    final String argument = arguments[index];
    final option = argument.split('=').first;
    String readValue(String description) {
      if (argument != option) return argument.substring(option.length + 1);
      if (++index == arguments.length || arguments[index].startsWith('--')) {
        throw TestUsageException('$option requires $description.');
      }
      return arguments[index];
    }

    if (option == '--filter') {
      throw const TestUsageException('--filter requires test --list.');
    } else if (option == '--jobs') {
      if (jobs != null) {
        throw const TestUsageException('--jobs may only be specified once.');
      }
      jobs = _parseTestJobsValue(readValue('a positive integer'));
    } else if (option == '--target') {
      final value = readValue('a target name');
      if (value.trim().isEmpty || value.startsWith('-')) {
        throw const TestUsageException('--target requires a target name.');
      }
      selected.add(lookupTestTarget(value));
    } else if (option == '--file') {
      final value = readValue('a repository-relative test file');
      if (value.trim().isEmpty) {
        throw const TestUsageException('--file requires a nonblank path.');
      }
      files.add(value);
    } else if (option == '--name' || option == '--plain-name') {
      if (nameFilter != null) {
        throw const TestUsageException(
          'Specify at most one --name or --plain-name filter.',
        );
      }
      final value = readValue('a test name filter');
      if (value.trim().isEmpty) {
        throw TestUsageException('$option requires a nonblank value.');
      }
      if (option == '--name') {
        try {
          RegExp(value);
        } on FormatException catch (error) {
          throw TestUsageException('Invalid --name regular expression: $error');
        }
        nameFilter = TestNameFilter.regex(value);
      } else {
        nameFilter = TestNameFilter.plain(value);
      }
    } else if (option == '--shard') {
      if (shard != null) {
        throw const TestUsageException('--shard may only be specified once.');
      }
      final value = readValue('a positive integer');
      shard = RegExp(r'^[1-9][0-9]*$').hasMatch(value)
          ? int.tryParse(value)
          : null;
      if (shard == null) {
        throw TestUsageException(
          'Invalid --shard value "$value"; expected a positive integer.',
        );
      }
    } else if (argument == '--ci') {
      if (ci) {
        throw const TestUsageException('--ci may only be specified once.');
      }
      ci = true;
    } else {
      throw TestUsageException('Unknown test option: $argument');
    }
  }
  if (jobs != null && selected.isNotEmpty) {
    throw const TestUsageException('--target and --jobs cannot be combined.');
  }
  // Check single-selector options before deduplicating local targets.
  final target = selected.singleOrNull;
  if (files.isNotEmpty || nameFilter != null) {
    if (target == null) {
      throw const TestUsageException('Test filters require one --target.');
    }
    if (shard != null) {
      throw const TestUsageException(
        'Test filters cannot be used with --shard.',
      );
    }
    if (!target.supportsTestFilters) {
      throw TestUsageException(
        'Target ${target.name} does not run dart test or flutter test; filters are not supported.',
      );
    }
  }
  if (ci && target == null) {
    throw const TestUsageException('--ci requires one --target.');
  }
  if (shard != null) {
    if (target == null || !ci) {
      throw const TestUsageException('--shard requires --target and --ci.');
    }
    if (target.ciShards <= 1) {
      throw TestUsageException(
        'Target ${target.name} does not support --shard.',
      );
    }
    if (shard > target.ciShards) {
      throw TestUsageException(
        'Invalid --shard $shard for ${target.name}; expected 1..${target.ciShards}.',
      );
    }
  }
  return TestOptions(
    jobs: jobs ?? (selected.isEmpty ? defaultTestJobs(numberOfProcessors) : 1),
    ci: ci,
    targets: selected.isEmpty ? testTargets : {...selected}.toList(),
    shard: shard,
    files: files.toList(),
    nameFilter: nameFilter,
  );
}

int _parseTestJobsValue(String value) {
  final int? jobs = RegExp(r'^[1-9][0-9]*$').hasMatch(value)
      ? int.tryParse(value)
      : null;
  if (jobs == null) {
    throw TestUsageException(
      'Invalid --jobs value "$value"; expected a positive integer.',
    );
  }
  return jobs;
}

TestTarget lookupTestTarget(
  String name, [
  List<TestTarget> targets = testTargets,
]) {
  for (final TestTarget target in targets) {
    if (target.name == name) return target;
  }
  throw TestUsageException(
    'Unknown test target: $name. See `dart tools/adele.dart test --list` for available targets.',
  );
}

String testPlanJson([List<TestTarget> targets = testTargets]) {
  return jsonEncode(<String, Object>{
    'include': <Map<String, Object?>>[
      // Prefer early admission of long-running shards without reordering the
      // local registry. GitHub runner launch order is not guaranteed.
      for (final TestTarget target in [
        ...targets.where((target) => target.ciShards > 1),
        ...targets.where((target) => target.ciShards == 1),
      ])
        for (var shard = 1; shard <= target.ciShards; shard++)
          <String, Object?>{
            'name': target.name,
            'displayName': target.ciShards > 1
                ? '${target.name} ($shard/${target.ciShards})'
                : target.name,
            'shard': target.ciShards > 1 ? shard : null,
            'shardCount': target.ciShards,
            'linuxDesktopDeps': target.linuxDesktopDeps,
            'linuxPtyDeps': target.linuxPtyDeps,
            'nativeCodeEditor': target.nativeCodeEditor,
            'nativeToml': target.nativeToml,
            'ciTestConcurrency': target.ciTestConcurrency,
          },
    ],
  });
}

Future<T> _withEditorSources<T>(
  Directory repository,
  Future<T> Function(Directory codeEditorSource) consume,
) => withCodeEditorSource(
  repository,
  (codeEditorSource) =>
      withRichEditorSource(repository, (_) => consume(codeEditorSource)),
);

Future<void> _generate(FlutterSdk sdk, [List<String> options = const []]) =>
    timeBuildStage(
      'contract-generation',
      () => runContractCodegen(
        repositoryRoot: Directory.current,
        dartExecutable: sdk.dart,
        environment: sdk.environment,
        options: options,
      ),
    );

// CI (including the unflagged analysis job) prepares a checkout just once.
// Keep fresh generation there, without building an AOT for a single use.
bool get _localValidation =>
    Platform.isLinux &&
    !Platform.environment.containsKey('CI') &&
    !Platform.environment.containsKey('GITHUB_ACTIONS');

Future<void> _validationContracts(FlutterSdk sdk, bool incremental) =>
    incremental
    ? timeBuildStage(
        'contract-generation',
        () => prepareValidationContracts(Directory.current, sdk),
      )
    : _generate(sdk);

Future<void> _format(FlutterSdk sdk, {required bool check}) =>
    _run('repository formatting', sdk.dart, [
      'format',
      if (check) ...['--output=none', '--set-exit-if-changed'],
      '.',
    ], environment: sdk.environment);

Future<void> _analyze(
  FlutterSdk sdk,
  Iterable<AnalysisTarget> targets,
  Stopwatch timer, {
  bool incremental = false,
}) => _withEditorSources(Directory.current, (_) async {
  await _validationContracts(sdk, incremental);
  final execution = Stopwatch()..start();
  try {
    for (final target in targets) {
      for (final check in target.checks) {
        await _run(
          check.label,
          sdk.runner(target.runner),
          ['analyze', '--fatal-infos', if (target.fromRoot) check.path],
          workingDirectory: target.fromRoot ? null : check.path,
          environment: sdk.environment,
        );
      }
    }
  } finally {
    execution.stop();
    final timing = formatValidationTiming(
      elapsed: timer.elapsed,
      execution: execution.elapsed,
    );
    stdout.writeln('ANALYZE TIMING: $timing');
  }
});

List<String>? _discoverTestFiles(TestOptions options) {
  // Validate discovery before source preparation, generation, or native builds.
  if (options.files.isNotEmpty) {
    final target = options.targets.single;
    final prefix = target.path == '.' ? '' : '${target.path}/';
    final List<String> discovered;
    try {
      discovered = discoverTestFiles(
        Directory(target.path),
        testDirectory: target.testDirectory,
      );
    } on FileSystemException catch (error) {
      throw TestUsageException(
        'Cannot discover --file for ${target.name}: $error',
      );
    }
    // Match exact repository paths. The runner parses paths as URIs, so even
    // a real filename must not introduce a query, fragment or encoded alias.
    final byPath = {for (final file in discovered) '$prefix$file': file};
    final uriSyntax = RegExp(r'[?#\\]|%[0-9a-fA-F]{2}');
    final selected = <String>[];
    for (final path in options.files) {
      final file = byPath[path];
      if (file == null || uriSyntax.hasMatch(path)) {
        throw TestUsageException(
          'Invalid --file "$path" for ${target.name}; expected an exact '
          'repository-relative *_test.dart path under $prefix${target.testDirectory}/.',
        );
      }
      selected.add(file);
    }
    return selected;
  }
  List<String>? testFiles;
  for (final target in options.targets) {
    if (target.ciShards == 1 && target.testDirectory == defaultTestDirectory) {
      continue; // Ordinary package runner discovery (or a native command).
    }
    final shard = options.shard;
    try {
      final partitions = partitionTestFiles(
        Directory(target.path),
        shard == null ? 1 : target.ciShards,
        testDirectory: target.testDirectory,
        costs: shard == null ? null : target.ciTestFileCosts,
      );
      if (shard != null) testFiles = partitions[shard - 1];
    } on FileSystemException catch (error) {
      throw StateError('Cannot discover tests for ${target.name}: $error');
    }
  }
  return testFiles;
}

Future<int> _runTests(
  FlutterSdk sdk,
  TestOptions options,
  List<String>? testFiles,
  Stopwatch timer, {
  required bool incremental,
}) async {
  final targets = options.targets;
  String label(TestTarget target) {
    if (options.focused) return '${target.name} (focused)';
    if (options.shard == null) return target.name;
    return '${target.name} (${options.shard}/${target.ciShards})';
  }

  if (testFiles != null || options.nameFilter != null) {
    final count = switch (testFiles?.length) {
      null => '',
      1 when options.focused => ' (1 file)',
      final length => ' ($length files)',
    };
    stdout.writeln('==> SELECT test: ${label(targets.single)}$count');
    for (final file in testFiles ?? const <String>[]) {
      stdout.writeln('  $file');
    }
    if (options.nameFilter case final filter?) {
      stdout.writeln('  ${filter.option} ${jsonEncode(filter.value)}');
    }
  }
  await prepareCodeEditorSource(Directory.current);
  await prepareRichEditorSource(Directory.current);
  await _validationContracts(sdk, incremental);
  final editorTargets = targets
      .where((target) => target.requiresNativeCodeEditor(testFiles))
      .toSet();
  final Directory? codeEditorLibrary = editorTargets.isNotEmpty
      ? await buildNativeCodeEditorForTests(
          Directory.current,
          environment: sdk.environment,
        )
      : null;
  return _withEditorSources(Directory.current, (source) async {
    if (codeEditorLibrary != null) {
      final prepared =
          jsonDecode(
                await File(
                  '${source.path}/.adele-preparation.json',
                ).readAsString(),
              )
              as Map;
      if (codeEditorLibrary.parent.parent.uri.pathSegments
              .where((part) => part.isNotEmpty)
              .last !=
          prepared['identity']) {
        throw StateError(
          'Native editor inputs changed between compilation and test admission.',
        );
      }
    }
    if (!options.focused) {
      stdout.writeln(
        'Running ${targets.length} test targets with up to ${options.jobs} jobs.',
      );
    }
    final TestRunSummary summary = await runTestTargets(
      targets: targets,
      jobs: options.jobs,
      execute: (TestTarget target) async {
        final Process process = await Process.start(
          sdk.runner(target.executable),
          target.argumentsFor(
            ci: options.ci,
            testFiles: testFiles,
            nameFilter: options.nameFilter,
          ),
          mode: ProcessStartMode.inheritStdio,
          runInShell: Platform.isWindows,
          workingDirectory: target.path,
          includeParentEnvironment: false,
          environment: {
            ...sdk.environment,
            if (editorTargets.contains(target))
              editorTestLoader: codeEditorLibrary!.path,
          },
        );
        return process.exitCode;
      },
      onStart: (TestTarget target) {
        stdout.writeln('==> START test: ${label(target)}');
      },
      onComplete: (TestTargetResult result) {
        final String elapsed = formatTestDuration(result.elapsed);
        if (result.passed) {
          stdout.writeln('==> PASS test: ${label(result.target)} ($elapsed)');
        } else {
          stdout.writeln(
            '==> FAIL test: ${label(result.target)} '
            '($elapsed, exit ${result.exitCode})',
          );
          if (result.error case final Object error) stderr.writeln(error);
        }
      },
    );

    final timing = formatValidationTiming(
      elapsed: timer.elapsed,
      execution: summary.elapsed,
    );
    if (summary.failures.isNotEmpty) {
      stderr.writeln('FAILED TEST TARGETS:');
      for (final TestTargetResult failure in summary.failures) {
        stderr.writeln('  ${label(failure.target)} (exit ${failure.exitCode})');
      }
    }
    stdout.writeln(
      '${options.focused ? 'FOCUSED ' : ''}TEST SUMMARY: '
      'total ${summary.results.length}, passed ${summary.passed}, '
      'failed ${summary.failures.length}, $timing',
    );
    return summary.succeeded ? 0 : summary.failures.first.exitCode;
  });
}

Future<void> _run(
  String label,
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  required Map<String, String> environment,
}) async {
  stdout.writeln('==> $label');
  final Process process = await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.inheritStdio,
    runInShell: Platform.isWindows,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
  );
  final int result = await process.exitCode;
  if (result != 0) {
    throw _CommandFailure(label, result);
  }
}

String _defaultDesktopDevice() {
  if (Platform.isLinux) return 'linux';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  throw UnsupportedError('ADELE Phase 0 supports desktop hosts only.');
}

String _mode(List<String> arguments) {
  if (arguments.contains('--release')) return 'release';
  if (arguments.contains('--profile')) return 'profile';
  if (arguments.contains('--debug')) return 'debug';
  return 'debug';
}

void _validateDesktopArguments(List<String> arguments) {
  if (arguments.length > 3 ||
      (arguments.length > 1 &&
          !const ['linux', 'macos', 'windows'].contains(arguments[1])) ||
      (arguments.length > 2 &&
          !const [
            '--debug',
            '--profile',
            '--release',
          ].contains(arguments[2]))) {
    throw const TestUsageException(
      'Expected [linux|macos|windows] [--debug|--profile|--release].',
    );
  }
}

const _developmentInputs = [
  'ADELE_DEVELOPMENT_REPOSITORY_ROOT',
  'ADELE_DEVELOPMENT_PLUGIN_DIRECTORY',
  'ADELE_DEVELOPMENT_DIRECTORY',
];

List<String> _developmentDefines(FlutterSdk sdk) => [
  for (final name in _developmentInputs)
    '--dart-define=$name=${sdk.environment[name]}',
  '--dart-define=ADELE_DEVELOPMENT_DART_EXECUTABLE=${sdk.dart}',
  '--dart-define=ADELE_DEVELOPMENT_DARTAOTRUNTIME_EXECUTABLE=${sdk.runtime}',
  '--dart-define=ADELE_DEVELOPMENT_FLUTTER_EXECUTABLE=${sdk.flutter}',
];

void _usage() {
  stdout.writeln('''
Usage: dart tools/adele.dart <command>

Commands:
  bootstrap          Prepare editor sources, resolve pub, and generate contracts.
  resolve-workspace  Prepare editor sources and resolve/list packages without generating contracts.
  prepare-code-editor [--reprepare] [--archive FILE]
                     Verify or prepare pinned source without invoking Rust or pub.
                     --reprepare explicitly replaces source under its exclusive lease.
  prepare-rich-editor [--reprepare] [--archive FILE]
                     Verify or prepare patched AppFlowy source without invoking pub.
                     --reprepare requires all consumers to be stopped first.
  build-code-editor-tests
                     Build locked native test library and print its directory.
  format [--check]   Format or verify formatting for all Dart files.
  generate [--check] Generate afresh; --check verifies without writing or using receipts.
  clean-contracts    Remove ADELE native contract outputs, including marked orphans.
  analyze --list [--filter SUBSTRING]
  test --list [--filter SUBSTRING]
                     List target names, runners and paths before bootstrap.
                     Match a literal, case-sensitive substring of a name or path.
                     --filter=SUBSTRING is also supported. Listing never runs targets.
  analyze [--target NAME]...
                     Analyze tools and all packages, or only named targets.
                     Repeat --target NAME or --target=NAME to run each once in order.
                     Local Linux analyze/test verify all contracts incrementally;
                     CI and test --ci generate afresh.
  test [--jobs N]    Run tests with at most N package processes (default: up to 2).
  test --target NAME [--target NAME]...
                      Repeat --target NAME or --target=NAME for exact local targets.
                      Prepare once, then run each once in order, without --jobs.
  test --target NAME --ci [--shard N]
                      Apply CI policy to exactly one named test target.
                      --shard N (or --shard=N) selects a 1-based CI shard;
                      requires --ci and a target declaring multiple CI shards.
  test --target NAME [--ci] [--file PATH]... [--plain-name TEXT | --name REGEX]
                      Focus one dart test or flutter test target, without --shard or --jobs.
                      Repeat --file for exact repository-relative *_test.dart paths.
                      Match a literal substring or Dart regex across those files
                      or the normal target scope. Filters also accept --option=value.
  test-plan --json   Print the CI test matrix without resolving dependencies.
  test-credential-store-native
                     Run pinned locked Rust credential tests and Clippy.
  check              Verify formatting, analysis, and tests.
  run [device] [--debug|--profile|--release]
                     Run the desktop app in an explicit mode.
  build [target] [--debug|--profile|--release]
                     Build the desktop app in an explicit mode.
  smoke linux [--profile|--release]
                     Build and run the internal development runtime smoke path.
  editor-smoke linux [--workspace] [--prepare-only]
                     Package editor smoke; optionally include the real app workspace or skip execution.
''');
}

final class _CommandFailure implements Exception {
  const _CommandFailure(this.label, this.exitCode);

  final String label;
  final int exitCode;
}

final class TestUsageException implements Exception {
  const TestUsageException(this.message);

  final String message;
}
