# ADELE Desktop

Role: Local application and composition map.

## Ownership

`adele_desktop` is the private Flutter composition root. It hosts the live
product graph, plugin registrations, execution, window and native bridges. It
does not define [product identities](../docs/architecture/product-model.md) or
[public UI contracts](../packages/ui/README.md). Plugins own their strategies,
tools, providers, presentations and state schemas. Production `lib/` does not
depend on packages under `plugins/`, even plugin contracts. See [dependency rules](../docs/architecture/dependency-rules.md#application-composition)
and the [plugin lifecycle](../docs/architecture/plugin-system.md) for the accepted boundaries.

## Run the desktop

From the repository root with the [pinned SDK and Linux prerequisites](../docs/development/toolchain.md):

```sh
dart tools/adele.dart bootstrap   # fresh checkout
dart tools/adele.dart run linux   # prepare stock installations and launch
```

`dart tools/adele.dart build linux` produces a checkout-local build, not a
portable distribution. To inspect the workbench without a model, open a disposable
Git repository with a commit, create a Task with its primary Environment, then
create a Chat Session.

### Model selection for a Session

1. In **Global Settings > Providers** (available before opening a Project),
   [save an **OpenAI API** provider and set its key](../plugins/openai/README.md#save-an-api-provider).
   For a **ChatGPT** provider, [connect the account and enable plan access](../plugins/openai/packages/frontend/README.md#manage-a-saved-chatgpt-account);
   sign-in alone does not grant inference access.
2. In **Global Settings > Model Presets**, choose **Add**, enter a name and
   **Browse models...**. Select the model on the intended provider, choose
   **Use model**, then **Create**. For manual entry or unavailable catalogs,
   see [choosing a Model Preset](../plugins/model_configuration/README.md#choosing-a-model-preset).
3. **In the Session**, check **Model Preset**. The selector and new Run
   preparation automatically choose the first saved preset if the current one
   is unset or confirmed deleted. Use **Refresh** after editing Settings, or
   open the choices to switch. Runs need a configured model; drafts and history
   do not.

Model Configuration owns the choice. The app binds the exact provider for each
new Run; an active Run does not switch models, even across an approval wait.
There is no fallback to another provider, account or environment default.

## Runtime and activation

[`main.dart`](lib/main.dart) mounts [`AdeleApplication`](lib/application.dart),
which constructs one [`NativeAdeleRuntime`](lib/terminal/native_adele_runtime.dart)
and starts asynchronous bootstrap. Its pure-Dart base [`AdeleRuntime`](lib/core/adele_runtime.dart)
shares the registries, product store, lifecycle coordinator and Run ID source;
the native subclass adds terminals. Construction activates no plugins, starts
no backend or compiler, opens no Project and reads no credentials.

### Normal backend startup

[`ApplicationPluginBootstrap`](lib/core/application_plugin_bootstrap.dart)
publishes the prepared catalog, then starts valid backends in a shared host.
[`PluginBackendActivation.registerAdvertised`](../packages/plugin_runtime/lib/src/extension_runtime.dart)
registers advertised providers and uses the [remote extension adapters](lib/core/remote_inference_context_host.dart)
for contributed behavior. Installation alone is not registration.
A failed registration attempt rolls back its registrations; `ready` means
bootstrap settled, not that every component works.

### Backend Capability consumption

[`BackendCapabilityHost`](lib/core/backend_capability_host.dart) binds a declared
consumer to an exact provider registration and connection, not matching IDs.
The [publication host](lib/core/backend_capability_publication_host.dart) binds
updates to the advertising activation. [Retirement](../docs/architecture/plugin-system.md#live-discovery-and-exact-captured-bindings)
fences new calls; it does not retarget captured work, universally cancel it or
undo admitted effects.

### Prepared frontend activation

Window-owned [`ApplicationFrontendBootstrap`](lib/frontend/application_frontend_bootstrap.dart)
uses the same catalog without waiting for backend readiness. Each frontend
generation owns its registrations; [`PreparedFrontend`](lib/frontend/prepared_frontend.dart)
runs interpreted entrypoints. Either component may be absent. A failed pane
does not invalidate the Session or backend; missing plugins get no native
substitute. [Capability access](lib/frontend/capability_access_bridge.dart),
[owning-backend calls](lib/frontend/owning_backend_bridge.dart) and [Environment access](lib/frontend/environment_capability_access_bridge.dart)
require distinct grants, not just a mounted view. To diagnose contextual calls,
start the debug launcher with `ADELE_ENVIRONMENT_CAPABILITY_DIAGNOSTICS=1` for
[operation outcomes without request or response payloads](lib/frontend/environment_capability_diagnostics.dart).

### Prepared frontend artifacts

[`prepareDesktopFrontendArtifacts`](../tools/frontend_artifacts.dart) selects
the checkout compiler harnesses under [`tool/`](tool/). The app loads prepared
bytes, never compiles plugin source at startup. To debug a harness, [reproduce a frontend compile](../docs/development/toolchain/desktop-artifacts.md#reproduce-a-frontend-compile).

## Global Settings

| Concern | Host boundary |
| --- | --- |
| Edit settings | [`GlobalSettingsDialog`](lib/ui/settings/global_settings_dialog.dart) hosts catalog-declared controls. [`GlobalSettingsService`](lib/core/global_settings_service.dart) owns the serialized TOML worker and edit baselines. |
| Apply records | [`StartupRecordsView`](lib/core/prepared_records.dart) projects declared nonsecret records; [`BackendConfigurationHost`](lib/core/backend_configuration_host.dart) mediates fresh reads. [`RecordApplyCoordinator`](lib/core/record_apply_coordinator.dart) routes confirmed changes to declared handlers. Retrying apply does not repeat the write. |
| Manage credentials | [`RecordCredentialService`](lib/core/record_credential_service.dart) coordinates saved-record associations with the [OS storage adapter](lib/core/native_credential_storage_adapter.dart) (Linux x64 Secret Service). [`BackendCredentialHost`](lib/core/backend_credential_host.dart) authorizes declared slots against the connection's capture. A record read is not a credential grant; secrets are not ordinary settings or record values. |

### Prepared settings

[`PreparedSettingsSnapshot`](lib/core/prepared_settings.dart) captures core and
plugin scalars at startup. Plugins receive only their own settings.
Saving a record, [applying it at runtime](../docs/architecture/profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes)
and authenticating with a provider are separate outcomes.

## Project opening

The [directory picker](lib/frontend/directory_picker_bridge.dart) supplies a path
to the prepared selector. The [Project provider](../plugins/local_directory_project/README.md)
validates the source and describes backing placement. The window verifies the
prepared selector's provider belongs to its own installation;
[`ProductLifecycleCoordinator.openProject`](lib/core/product_lifecycle.dart)
revalidates the capture before opening the private [`ProjectDatabase`](lib/core/project_database.dart).
SQLite and its sidecars need writable storage; picker wiring is not macOS/Windows
validation. Durable creation commits product records before live publication;
a storage failure never selects a volatile fallback.

[`ProjectStorageHost`](lib/core/project_storage_host.dart) routes a published
Session or Environment to its Project. The backend connection identifies the
schema owner; plugins own migrations and state, not paths or database handles.
This [storage contract](../docs/architecture/contracts-and-capabilities/infrastructure-access.md#project-relational-storage)
does not isolate SQL tables or rows. Reopen restores semantic associations, not
live Environment materializations or bindings.

## Task Browser

[`WindowTaskBrowserSource`](lib/frontend/window_task_browser_source.dart) projects
the live graph, not SQL; the [stock browser](../plugins/task_browser/README.md)
owns its form and search. Creating a Session requires an executable strategy.
Opening an existing Session needs no renderer, model, or executable strategy and
neither starts a Run nor materializes an Environment.

### Window Session Context

`_activateSession` and `_showBrowser` in [`application.dart`](lib/application.dart)
publish committed selection via [`WindowSessionContextHost`](lib/core/window_session_context.dart).
Departure awaits the panes' `prepareToDeactivate` hooks, not the Run. Rejection
leaves panes live for retry; acceptance revokes view actions and clears console
and Inspection context. Reentry gets fresh handles. [`SessionExecutionOwners`](lib/ui/execution/session_execution_owners.dart)
retains background work independently of the one presented Session. The current
window hosts one Project; different Sessions can run, with at most one active Run per Session.

Window exit checks retained contributions (including hidden documents) and active
work before [bounded cleanup](../docs/architecture/execution-model/lifecycle.md#accepted-application-exit).
Canceling preflight leaves owners usable. A timeout or forced disposal is not
proof of cancellation or a successful save.

### Grouped Main Content

[`MainContentHost`](lib/ui/main_content/main_content_host.dart) lays out contributed
groups as contiguous, equal-share panes, minimum 320 logical pixels each, with
horizontal overflow. Zero panes is valid. [`PreparedMainContentHost`](lib/frontend/prepared_main_content_host.dart)
manages attachments and departure; [`PreparedSessionServices.bind`](lib/frontend/prepared_session_services.dart)
checks exact pane, Session and required backend affinity before granting services.
[Remembered singleton visibility](lib/frontend/remembered_main_content_visibility.dart)
can survive Project reopen; it does not restore a window.

### Command Palette

[`CommandPalette`](lib/ui/commands/command_palette.dart) presents the live
[Command catalog](../packages/core_extensions/README.md#commands). The toolbar
and **Ctrl+Shift+P** on Linux invoke the same app-owned Show Command Palette
command. Dispatch uses the selected registration, not a fresh lookup by label.

### Session console

[`ConsoleController.presentationLimit`](lib/ui/console/console_controller.dart)
defaults to four authorized presentations, including selected-only, initializing
and failed views. Hidden opted-in residents have no input authority. Revoked
widgets can briefly overlap replacements until Flutter disposes them; this bounds
residents, not objects or memory. [`PreparedConsoleHost`](lib/frontend/prepared_console_host.dart)
uses the Session's Environment, never a Task-primary fallback. Departure ends
presentations, not [Terminal](../plugins/terminal/README.md) content or its independent
[Environment process and emulator](lib/terminal/environment_terminal_owner.dart).

## Native presentation bridges

### Native code editor

[`NativeCodeEditor`](lib/editor/native_code_editor.dart) owns CodeForge text and
undo; [`CodeEditorBridge`](lib/frontend/code_editor_bridge.dart) grants access to
that editor, not a filesystem. **Finish IME composition before Save, blur,
navigation, Close or exit.** Snapshots need not contain uncommitted text; losing
focus or unmounting can lose a pending selection replacement. See the
[reproduction](../docs/development/testing/native.md#deferred-selected-composition-reproduction)
and [other editing limits](../docs/experiments/codeforge-correctness.md).

### Source Editor hosting

[`ContributionBridge`](lib/frontend/contribution_bridge.dart) retains native editor
owners across attachments of the same generation; [`CapturedEnvironmentTextFiles`](lib/frontend/environment_text_files.dart)
binds file access to the operation's Session Environment. [Source Editor](../plugins/source_editor/README.md#ownership)
owns conditional Save and discard policy. Returning to the same Environment can
recover window-local text and undo, not unsaved work after exit.

### Native rich-document editor

[`RichDocumentEditorBridge`](lib/frontend/rich_document_editor_bridge.dart) scopes
[`NativeRichDocumentEditor`](lib/editor/native_rich_document_editor.dart) to its
presentation. [Unsupported Markdown](lib/editor/rich_document_markdown.dart)
opens read-only; pending composition or an unrepresentable edit yields no safe
Markdown snapshot. Blur does not commit. Paste in an empty top-level paragraph
imports supported Markdown; **Ctrl+Shift+V** pastes literally. The [Chat composer](../plugins/chat_strategy/packages/frontend/README.md#rich-composer)
owns draft persistence.

### Native terminal surface

[`TerminalSurfaceBridge`](lib/frontend/terminal_surface_bridge.dart) binds a view
to a host-selected [`NativeTerminalSurface`](lib/terminal/native_terminal_surface.dart),
not process creation. The [read-only projection](lib/frontend/terminal_projection_bridge.dart)
for output cards or tabs cannot send input to a shell.

## Orchestration hosting

| Concern | Application owner and boundary |
| --- | --- |
| Advance a Run | [`SessionExecutionController`](lib/ui/execution/session_execution_controller.dart) and [`KernelOrchestrationHost`](lib/core/orchestration_host.dart) bind the strategy and adapt [public orchestration](../packages/orchestration/README.md) to internal kernel mechanics. [Chat](../plugins/chat_strategy/README.md) owns sequencing and history. |
| Model, tools and context | [`ModelProviderCapabilityAdapter`](lib/core/model_provider_host.dart) and the [Session tool catalog](lib/core/model_tool_host.dart) retain exact bindings for a Run. Tools use the Session-authorized Environment; [inference context](lib/core/inference_context_host.dart) gets fresh read-only access per inference. |
| Policy and approval | [`ToolAuthorizationPolicyComposer`](lib/core/tool_authorization_policy_composer.dart) composes registered policies. An unavailable expected policy blocks authorization. The [host approval controls](lib/ui/execution/run_execution_status.dart) act only on the exact pending invocation; plugins own policy decisions. |

If the [per-Run invocation ceiling](../docs/architecture/execution-model/inference.md#per-run-invocation-ceiling)
stops a Chat Run, send a new message such as `Continue` in the same Session.
This starts a fresh Run; it does not resume the failed Run or replay its tools.
If this happens often, raise the [Run invocation limit](../docs/architecture/profiles-and-configuration/settings.md#run-invocation-limit) and restart ADELE.

[Standalone hosts and tests](test/core/orchestration_host_test.dart) pass a
positive `maxModelInvocations` to `KernelOrchestrationHost`, not to the strategy.

[Binding validation](../docs/architecture/execution-model/lifecycle.md#generation-bound-execution)
is operation-specific. Some native Environment reads validate before, not after,
the await. Only the [remote strategy adapter](lib/core/remote_orchestration_host.dart) requires advancement to return with
the Run terminal or waiting. See the [authority tests](test/core/orchestration_authority_test.dart).

### Activity Inspection

Lifecycle's `checkpointRunActivity` and `retainTerminalRun` retain public
[execution evidence](lib/core/execution_evidence.dart). Unsealed evidence reopens
as interrupted history, not a live Run, actionable approval or replay input.
[`RunActivityProjection`](lib/core/run_activity_projection.dart) and the [Inspection hosts](lib/ui/inspection/)
present live and historical facts. The window owns card selection and chrome;
contributed presenters interpret domain content and safe model-native data.

## Focused validation

From the root, run `dart tools/adele.dart test --target NAME` for the owner:

- `adele_desktop`: [app tests](test/) for host behavior, including [credential grants](test/core/backend_credential_host_test.dart)
  and [pane hosting](test/prepared_main_content_host_test.dart).
- `adele_plugin_interactions`: [independent plugins working together](plugin_interactions_test/),
  including the [stock workbench](plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart).
  Plain `flutter test` in `app/` omits these. Single-plugin behavior stays in
  the [plugin's own target](../docs/development/testing/ownership.md#choose-the-owner).

Use [native/manual checks](../docs/development/testing/native.md) for editor
input, platform loading or disposable credentials. [Live-provider tests](../docs/development/testing/live-providers.md)
are opt-in, potentially billable and not needed for ordinary desktop validation.
