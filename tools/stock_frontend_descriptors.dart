/// Build-time stock presentation metadata, keyed by owning PluginId.
/// Keep this SDK-only so the launcher and prepared-installation fixtures share it.
const Map<String, List<Map<String, Object?>>> stockFrontendDescriptors = {
  'dev.adele.plugin.agent-configuration': [
    {
      'role': 'sessionAccessory',
      'extensionId': 'dev.adele.plugin.agent-configuration.selector',
      'location': 'execution-configuration',
      'order': 100,
      'library':
          'package:agent_configuration_frontend/agent_configuration_frontend.dart',
      'entrypoint': 'buildAgentSelector',
      'backendServices': ['agentSelection'],
      'observesRecordTypes': ['dev.adele.plugin.agent-configuration.agent'],
    },
  ],
  'dev.adele.plugin.model-configuration': [
    {
      'role': 'sessionAccessory',
      'extensionId': 'dev.adele.plugin.model-configuration.selector',
      'location': 'execution-configuration',
      'order': 200,
      'library':
          'package:model_configuration_frontend/model_configuration_frontend.dart',
      'entrypoint': 'buildModelPresetSelector',
      'backendServices': ['modelPresetSelection'],
    },
    {
      'role': 'settingsFieldEditor',
      'extensionId': 'dev.adele.plugin.model-configuration.model-reference',
      'library':
          'package:model_configuration_frontend/model_reference_editor.dart',
      'entrypoint': 'buildModelReferenceEditor',
      'associatedAccess': [
        {
          'observe': {
            'id': 'dev.adele.model.provider',
            'majorVersion': 1,
            'serviceId': 'modelProvider',
          },
          'invokeAssociated': {
            'id': 'dev.adele.model.catalog',
            'majorVersion': 1,
            'serviceId': 'modelCatalog',
          },
        },
      ],
    },
  ],
  'dev.adele.diff-viewer': [
    {
      'role': 'mainContent',
      'extensionId': 'dev.adele.diff-viewer.main-content',
      'library': 'package:diff_viewer_frontend/main.dart',
      'rememberedVisibility': {
        'paneId': 'diff',
        'title': 'Diff',
        'defaultVisible': false,
      },
      'entrypoint': 'buildDiffPane',
      'order': 200,
      'optionalBackendServices': ['diff.reviewDraft'],
      'sessionFeedback': true,
      'canRequestSourceDisplay': true,
      'environmentBufferedProcessCapabilities': [
        {'id': 'adele.diff.change-set-source', 'majorVersion': 1},
        {'id': 'adele.diff.review-approval', 'majorVersion': 1},
      ],
    },
  ],
  'dev.adele.source-editor': [
    {
      'role': 'mainContent',
      'extensionId': 'dev.adele.source-editor.main-content',
      'library': 'package:source_editor_frontend/main.dart',
      'initialize': 'initializeSource',
      'entrypoint': 'sourcePane',
      'order': 300,
      'actions': [
        {
          'id': 'open',
          'label': 'Open Source...',
          'entrypoint': 'openSourceInput',
        },
      ],
      'operations': {
        'display': 'displaySource',
        'save': 'saveSource',
        'close': 'closeSource',
        'exit': 'closeSources',
      },
      'closeOperation': 'close',
      'exitOperation': 'exit',
      'displaySourceFileOperation': 'display',
      'retainedData': true,
      'nativeCodeEditor': true,
      'environmentTextFiles': true,
    },
  ],
  'dev.adele.plugin.terminal': [
    {
      'role': 'console',
      'extensionId': 'dev.adele.plugin.terminal.console',
      'library': 'package:terminal_frontend/terminal_frontend.dart',
      'entrypoint': 'buildTerminal',
      'actions': [
        {
          'id': 'new-terminal',
          'label': 'New Terminal',
          'entrypoint': 'newTerminal',
        },
      ],
    },
  ],
  'dev.adele.plugin.task-browser': [
    {
      'role': 'taskBrowser',
      'library': 'package:task_browser_frontend/task_browser_frontend.dart',
      'extensionId': 'dev.adele.plugin.task-browser.task-browser',
      'displayName': 'Task Browser',
      'entrypoint': 'createTaskBrowser',
    },
  ],
  'dev.adele.plugin.chat-strategy': [
    {
      'role': 'mainContent',
      'library': 'package:chat_strategy_frontend/chat_strategy_frontend.dart',
      'extensionId': 'dev.adele.plugin.chat-strategy.presentation',
      'order': 100,
      'initialize': 'initializeChatMainContent',
      'entrypoint': 'buildChat',
      'richDocumentEditor': true,
      'sessionExecution': true,
      'canInspectSessionContent': true,
      'backendServices': ['chat.session'],
      'strategyAffinity': 'owningBackend',
    },
    {
      'role': 'sessionContentInspection',
      'library': 'package:chat_strategy_frontend/chat_strategy_frontend.dart',
      'extensionId': 'dev.adele.plugin.chat-strategy.feedback-inspection',
      'contentKind': 'dev.adele.chat.review-feedback',
      'entrypoint': 'buildChatFeedbackInspection',
      'backendServices': ['chat.feedbackInspection'],
    },
  ],
  'dev.adele.plugin.filesystem-tools': [
    {
      'role': 'toolActivity',
      'library':
          'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
      'inspectionExtensionId':
          'dev.adele.plugin.filesystem-tools.create-file-inspection',
      'compactExtensionId':
          'dev.adele.plugin.filesystem-tools.create-file-compact',
      'toolId': 'dev.adele.plugin.filesystem-tools.create-file',
      'inspectionEntrypoint': 'buildCreateFileInspection',
      'compactEntrypoint': 'buildCreateFileCompact',
    },
    {
      'role': 'toolActivity',
      'library':
          'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
      'inspectionExtensionId':
          'dev.adele.plugin.filesystem-tools.read-file-inspection',
      'compactExtensionId':
          'dev.adele.plugin.filesystem-tools.read-file-compact',
      'toolId': 'dev.adele.plugin.filesystem-tools.read-file',
      'inspectionEntrypoint': 'buildReadFileInspection',
      'compactEntrypoint': 'buildReadFileCompact',
    },
    {
      'role': 'toolActivity',
      'library':
          'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
      'inspectionExtensionId': 'dev.adele.plugin.filesystem-tools.inspection',
      'compactExtensionId': 'dev.adele.plugin.filesystem-tools.compact',
      'toolId': 'dev.adele.plugin.filesystem-tools.apply-patch',
      'inspectionEntrypoint': 'buildApplyPatchInspection',
      'compactEntrypoint': 'buildApplyPatchCompact',
    },
  ],
  'dev.adele.plugin.command-tools': [
    {
      'role': 'toolActivity',
      'library': 'package:command_tools_frontend/command_tools_frontend.dart',
      'inspectionExtensionId': 'dev.adele.plugin.command-tools.inspection',
      'compactExtensionId': 'dev.adele.plugin.command-tools.compact',
      'toolId': 'dev.adele.plugin.command-tools.run-command',
      'inspectionEntrypoint': 'buildRunCommandInspection',
      'compactEntrypoint': 'buildRunCommandCompact',
      'backendServices': ['command.output'],
      'consoleExtensions': ['dev.adele.plugin.command-tools.output'],
    },
    {
      'role': 'console',
      'extensionId': 'dev.adele.plugin.command-tools.output',
      'library': 'package:command_tools_frontend/command_output_view.dart',
      'entrypoint': 'buildRunCommandOutput',
      'readOnly': true,
      'keepAlive': true,
      'backendServices': ['command.output'],
      'actions': [],
    },
  ],
  'dev.adele.openai': [
    {
      'role': 'modelNativeActivity',
      'library': 'package:openai_frontend/openai_frontend.dart',
      'inspectionExtensionId': 'dev.adele.plugin.openai.activity-presentation',
      'compactExtensionId': 'dev.adele.plugin.openai.activity-compact',
      'presentationKind': 'openai.responses.reasoning-summary.v1',
      'inspectionEntrypoint': 'buildOpenAiReasoningInspection',
      'compactEntrypoint': 'buildOpenAiReasoningCompact',
    },
    {
      'role': 'settingsCredentialPresentation',
      'extensionId': 'dev.adele.openai.authentication',
      'library': 'package:openai_frontend/authentication_status.dart',
      'entrypoint': 'buildAuthenticationStatus',
      'service': 'dev.adele.openai.authentication',
      'unary': ['readStatus', 'change'],
      'stream': ['authorize'],
      'mutating': ['authorize', 'change'],
    },
  ],
};

/// Build-time non-presentation extension metadata, keyed by owning PluginId.
const Map<String, List<Map<String, Object?>>>
stockFrontendExtensionDescriptors = {
  'dev.adele.diff-viewer': [
    {
      'kind': 'mainContentVisibilityCommand',
      'extensionId': 'dev.adele.diff-viewer.command.toggle',
      'commandId': 'dev.adele.diff-viewer.toggle',
      'label': 'Toggle Diff Viewer',
      'mainContentExtensionId': 'dev.adele.diff-viewer.main-content',
    },
  ],
  'dev.adele.plugin.model-configuration': [
    {
      'kind': 'settingsFormBehavior',
      'extensionId': 'dev.adele.plugin.model-configuration.preset-form',
      'library': 'package:model_configuration_frontend/preset_form.dart',
      'entrypoint': 'configurePresetForm',
    },
  ],
  'dev.adele.plugin.session-evaluator': [
    {
      'kind': 'sessionCommand',
      'extensionId':
          'dev.adele.plugin.session-evaluator.command.prepare-handoff',
      'commandId': 'dev.adele.session-evaluator.export-session-evidence',
      'label': 'Prepare Evaluation Handoff...',
      'library':
          'package:session_evaluator_frontend/session_evaluator_frontend.dart',
      'entrypoint': 'prepareEvaluationHandoff',
      'backendServices': ['dev.adele.session-evaluation-handoff'],
      'clipboardWrite': true,
      'feedback': true,
    },
  ],
  'dev.adele.source-editor': [
    {
      'kind': 'mainContentActionCommand',
      'extensionId': 'dev.adele.source-editor.command.open-source',
      'commandId': 'dev.adele.source-editor.open-source',
      'mainContentExtensionId': 'dev.adele.source-editor.main-content',
      'actionId': 'open',
    },
  ],
  'dev.adele.plugin.terminal': [
    {
      'kind': 'consoleActionCommand',
      'extensionId': 'dev.adele.plugin.terminal.command.new-terminal',
      'commandId': 'dev.adele.plugin.terminal.new-terminal',
      'consoleExtensionId': 'dev.adele.plugin.terminal.console',
      'actionId': 'new-terminal',
    },
  ],
  'dev.adele.plugin.local-directory-project': [
    {
      'kind': 'projectSelector',
      'extensionId':
          'dev.adele.plugin.local-directory-project.project-selector',
      'projectProviderId': 'dev.adele.project.local-directory',
      'displayName': 'Open Local Directory...',
      'library':
          'package:local_directory_project_frontend/local_directory_project_frontend.dart',
      'entrypoint': 'selectProject',
    },
  ],
};
