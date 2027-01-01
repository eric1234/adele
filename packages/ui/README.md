# ADELE UI

`adele_ui` is the experimental public Flutter API for contributing semantic
presentations and for calling host-provided bridges from interpreted frontends.
Use [`adele_ui.dart`](lib/adele_ui.dart) for native contribution types and
extension points. Interpreted entrypoints import the [individual bridges](#interpreted-bridges)
for their role. Neither API owns the product graph, execution, provider behavior,
native components or plugin-specific UI. The [desktop host](../../app/README.md)
implements the adapters; the [package dependencies](pubspec.yaml) are Flutter
and public ADELE contracts only.

## Choose a presentation

### Task Browser

[`TaskBrowserContribution`](lib/adele_ui.dart) builds a widget for a `Project`.
The resolver needs exactly one registration at `taskBrowserContributions`;
there is no native fallback. To **create** a Session, use the offered strategy
choice's opaque handle, not its ID. To **open** a Session, use `canOpen`:
`executionAvailable` and the latest retained execution status do not gate
navigation. See the [resolver test](test/task_browser_test.dart) and
[Task Browser ownership](../../docs/architecture/plugin-system/presentation.md#task-browser-presentation).

### Grouped Main Content

Register a [`MainContentContribution`](lib/main_content.dart) for a group, not
one registration per pane. Native `attach` receives access to the group's panes
for the presented Session. Open a new local ID or focus an existing one; a
duplicate open does not transfer the supplied pane. `onClose` is a request to
the owner; `release` is cleanup on removal. Use an action when input must remain
available with no panes. See the [contract tests](test/main_content_test.dart)
and [group composition and lifetime](../../docs/architecture/plugin-system/main-content.md).

**Adding a prepared contribution:** start with the `mainContent` entries in
[the stock descriptors](../../tools/stock_frontend_descriptors.dart). Follow
[`initializeSource`, `openSourceInput` and `sourcePane`](../../plugins/source_editor/packages/frontend/lib/main.dart)
for a dynamic group: initialize the collection, open an input view on demand,
build each pane in its own runtime. The short-lived initializer does not receive
the pane's execution or backend services. For a single pane whose visibility is
a Session preference, see Diff's `rememberedVisibility` *instead of* an initializer.
The [descriptor parser and types](../plugin_runtime/lib/src/prepared_plugin_catalog.dart)
(`_presentation`, `_extension`, `PreparedMainContentPresentation`) define the
accepted metadata; [prepared host tests](../../app/test/prepared_main_content_host_test.dart)
show what an attachment actually receives.

### Session Accessories

A placing strategy mounts `SessionAccessoryLocation.executionConfiguration` via
`MainContentAccess.buildSessionAccessoryLocation` (interpreted: the string
`'execution-configuration'`). A separate [`SessionAccessoryContribution`](lib/session_accessory.dart)
builds a **widget** for the captured Session, not options for a host-owned menu.
A prepared placing pane needs validated `owningBackend` affinity; an accessory
does not inherit the pane's services. See the [mount tests](../../app/test/session_accessory_host_test.dart)
and [Session semantic locations](../../docs/architecture/plugin-system/presentation.md#session-semantic-locations).

With a declared `observesRecordTypes` scope, call
[`subscribeSessionAccessoryRecordChanges(listener)`](lib/session_accessory_bridge.dart)
from the interpreted widget. A `false` result means no live subscription. Store
one zero-argument callback and pass the same object to
`unsubscribeSessionAccessoryRecordChanges(listener)` in `dispose`. Repeated
registration or removal is harmless. Notifications can coalesce; they supply no
initial state, replay or values. Request authoritative state separately.

### Source File Display

[`DisplaySourceFileContribution` and its resolver](lib/display_source_file.dart)
let a caller request display by relative path without acquiring an editor or file
grant. The native resolver permits explicit selection; otherwise it needs exactly
one provider. A prepared consumer pane declares `canRequestSourceDisplay` to call
[`displaySourceFile(relativePath)`](lib/main_content_bridge.dart); the provider
names a finite `displaySourceFileOperation`. Availability reserves nothing. Pass
the path unchanged; only status, not a provider result or diagnostic, comes back
to the pane. See the [resolver tests](test/display_source_file_test.dart)
and [Main Content source display](../../docs/architecture/plugin-system/main-content.md#main-content-source-display).

### Shared Console

[`ConsoleContribution`](lib/console.dart) adds creation actions and/or a factory
for prepared content, not another tab strip. Transfer `ConsoleContent` once via
the creation action's captured access; supply eligibility, metadata and release
independently of the widget. A retained logical tab is not a mounted view.
`keepAlive` permits bounded residency, not input while hidden. User callbacks
must capture the selected interaction and recheck **that** grant after an await.
See the [content and descriptor tests](test/console_test.dart) and
[Console creation, selection and cleanup](../../docs/architecture/plugin-system/presentation.md#shared-console).

### Settings Field Editors

The record declaration names contributions from its own installation. Choose by
what the frontend needs to change:

| To... | Use | Focused test and owner |
| --- | --- | --- |
| Edit one field | [`SettingsFieldEditorContribution`](lib/settings_field_editor.dart). Propose a complete scalar or map at the revision rendered. A null *result* means accepted into the draft, not saved; a null *proposal* does not remove an optional value. | [Compiled editor](../../app/test/prepared_settings_field_editor_test.dart) · [Record field editors](../../docs/architecture/profiles-and-configuration/records.md#record-field-editors) |
| Adapt the form | [`SettingsFormBehaviorContribution`](lib/settings_form_behavior.dart). Evaluate copied values and transient proposal contexts synchronously, without a widget or service. Restricting choices doesn't clear a value; request a clear separately on a real change. | [Compiled form cases](../../app/test/prepared_settings_field_editor_test.dart) · [Form behavior](../../docs/architecture/profiles-and-configuration/records.md#record-form-behavior) |

### Saved Credential Presentations

[`SettingsCredentialPresentationContribution`](lib/settings_credential_presentation.dart)
presents one saved managed slot. The prepared entrypoint receives the record ID,
not a draft or secret. Call the slot's dedicated owning service. The admission
query can disable new actions, not certify an earlier mutation. See the
[saved record and method checks](../../app/test/prepared_credential_presentation_test.dart)
and [credential management](../../docs/architecture/profiles-and-configuration/credentials.md#record-credential-management).

### Session Content Inspection

Use [`SessionContentInspectionContribution`](lib/session_content_inspection.dart)
to present a stable domain occurrence by exact content kind. No Run is required.
An opted-in pane asks to inspect an occurrence on explicit selection; `true`
means a card was admitted, not that retrieval succeeded. The presenter receives
captured facts. If it must fetch content, declare a retrieval-only service:
a service allowlist cannot enforce read-only method semantics. See the
[kind and context tests](test/session_content_inspection_test.dart) and
[card and retrieval ownership](../../docs/architecture/plugin-system/presentation.md#session-content-inspection).

### Activity Presentation

Use an activity role, rather than Session content Inspection, for public Run
evidence. Compact and rich roles resolve independently:

| Input | Declarations | Focused tests |
| --- | --- | --- |
| `ToolActivityInspectionSource` for an exact `ToolId`; listen for updated facts about the same Session, Run and invocation | [Compact](lib/tool_activity_compact_presentation.dart) · [Rich Inspection](lib/tool_activity_inspection.dart) | [Compact resolver](test/tool_activity_compact_presentation_test.dart) · [Inspection resolver](test/tool_activity_inspection_test.dart) |
| Immutable `ModelNativePresentation` for a safe presentation kind, never the provider envelope | [Compact](lib/model_native_activity_compact_presentation.dart) · [Rich Inspection](lib/model_native_activity_presentation.dart) | [Compact resolver](test/model_native_activity_compact_presentation_test.dart) · [Inspection resolver](test/model_native_activity_presentation_test.dart) |

Read-only facts do not confer execution or approval access. A rich **tool**
presenter can separately declare owning-backend reads and a Console target;
neither is part of the compact or model-native fact API. See
[Activity Inspection](../../docs/architecture/plugin-system/presentation.md#activity-inspection)
for fallback and host ownership.

## Interpreted Bridges

Plugin code imports `package:adele_ui/<library>.dart`. Bridge functions are
interpreted-only stubs: calling one natively throws `UnsupportedError`. The
[compiler harness](../../app/tool/diff_viewer_frontend_compiler.dart) supplies
Flutter eval, bridge declarations and source to the bytecode compiler. The
[app](../../app/README.md#prepared-frontend-activation) supplies the native
implementation for an admitted role and operation. Compiling a call, naming a
service or reading a semantic ID grants no runtime access. Start with the task:

- [Call a service](#call-a-service) or [diagnose a generated Future or stream](#use-a-generated-client-in-the-pinned-evaluator).
- [Find a role-specific bridge](#find-a-role-specific-bridge) for browsing, panes, Inspection, Settings or Commands.
- [Host an editor or save its contents](#host-an-editor) or [present terminal output](#show-a-terminal-or-read-only-output).

### Call a service

| Needed access | Public bridge and how to choose it |
| --- | --- |
| My installation's backend | [`owning_backend_bridge.dart`](lib/owning_backend_bridge.dart): construct the generated client with `OwningBackendRequestChannel(serviceId)` for an allowlisted sibling service on the captured configuration route. Not discovery by PluginId. [Owning-backend access](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#own-backend-frontend-requests) |
| A callable provider, without Session or Environment authority | [`capability_bridge.dart`](lib/capability_bridge.dart): in an opted-in pane, discover by ID/major, resolve against the **expected generated service**, then construct `CapabilityRequestChannel(handle)`. Empty discovery means no providers; null means unavailable or denied access. No substitute on failed selection. [Pane consumption and lifetime](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#call-a-provider-from-a-main-content-pane) |
| A provider associated with a field editor's displayed choice | Same [Capability bridge](lib/capability_bridge.dart), different grant: `observeAssociatedProviders` with capture off for labels, on for a unary handle to the unique **associate**, not the observed provider. Recheck `isCapabilityProviderCurrent` before accepting the choice. Release all captures on refresh or dismissal. [Associated access](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#capture-an-associated-provider-in-a-field-editor) |
| A Capability operation requiring this pane's Environment | [`environment_capability_bridge.dart`](lib/environment_capability_bridge.dart): use the separately declared read or buffered-process resolver and `EnvironmentCapabilityRequestChannel(handle)`. Unary only; the selected provider, not the pane, receives a fresh grant of that kind per call. No Environment selector, generic file/process API or streaming. [Contextual admission](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment) |

Release Capability handles when finished, including stale ones; they are bounded,
presentation-local and cannot follow a replacement. The [ordinary](../../app/test/prepared_capability_integration_test.dart)
and [Environment-bound](../../app/test/prepared_environment_capability_integration_test.dart)
fixtures exercise the two generated-client paths in prepared frontends.

### Use a generated client in the pinned evaluator

Use the [generated eval client](../contract_codegen/README.md#interpreted-client),
not the native dispatcher or a hand-written codec. The projection supports unary
results and server-stream items including local DTOs and simple enums, not
arbitrary Dart classes, `Uri` or `ResourceRef`. Keep the **client and decoded
values statically typed**. Compare enum constants directly; assign the chosen
enum in branches rather than using an enum-valued conditional expression.

- **Future rejection:** interpreted `try`/`await` cannot reliably unwind a
  rejected native Future. Pass the already-started Future to the matching
  `settleOwningBackendOperation`, `settleCapabilityOperation`,
  `settleEnvironmentCapabilityOperation` or `settleSessionOperation`. Check the
  success flag before assigning the value to its generated type. `[true, value]`
  retains the interpreted value; ordinary failure yields `[false, null]`, not a native
  exception. Associated unary calls can opt into matching one declared failure
  code. Settlement neither extends the grant nor proves an effect was rolled back.
- **Stream controls:** streams open on listen. The pin misdeclares the return
  type of `Stream.listen`: keep the **subscription** as `dynamic` to pause,
  resume and cancel it, not the generated client or its item. Supply a typed
  data callback. Omit unused optional callbacks, or pass a `dynamic` null where
  an actual null callback is needed; the pinned SDK rejects literal null there.
  The native adapter handles error/done dispatch. A malformed item ends that
  observation, not the frontend. Cancel the exact subscription on disposal;
  retirement fences queued callbacks, not independently owned backend work.

The [interpreted fixture](../../app/test/fixtures/owning_backend_stream_frontend.dart.txt)
shows typed assignment after settlement and the `dynamic` subscription and null
callback patterns side by side. The [compiled bridge test](../../app/test/owning_backend_stream_bridge_test.dart)
distinguishes generator/decoding issues from native delivery and cancellation.

### Find a role-specific bridge

| Task | Public entrypoint and constraint |
| --- | --- |
| Browse a Project or pick one | [`task_browser_bridge.dart`](lib/task_browser_bridge.dart) reads/subscribes to Project-scoped rows and submits browser actions. Check `isTaskBrowserActive` after awaits. [`directory_picker_bridge.dart`](lib/directory_picker_bridge.dart) is **only** for the separate Project selector operation: null means cancel; the selector converts the path to a URI. |
| Build a pane group or accessory | [`main_content_bridge.dart`](lib/main_content_bridge.dart) reads captured identities and operates on local pane IDs. It also builds selectable plain text, read-only Markdown and user-activated Copy buttons, places accessories and admits opted-in pane requests for source display or Session content Inspection. Inside an accessory, [`session_accessory_bridge.dart`](lib/session_accessory_bridge.dart) reads the captured Session ID, not a live window selection. |
| Keep contribution state or run a finite operation | [`contribution_bridge.dart`](lib/contribution_bridge.dart) retains explicitly permitted copied records/native editors in the window. Invoke only declared finite operations with copied arguments; a completion may update retained data after navigation, not the departed view. `readPluginSetting` reads the installation's startup scalar independently of retention. |
| Start a Run, display activity, or place approval controls | [`session_execution_bridge.dart`](lib/session_execution_bridge.dart): start acknowledges scheduling, not completion. Capture `sessionStateRevision` before hydration and recheck after subscribing/reading. Open historical activity by Run ID for a fresh read-only handle. An interrupted waiting state is history, not a live approval. Place the host's decision controls rather than interpreting evidence as a grant. |
| Deliver prepared feedback | [`session_feedback_bridge.dart`](lib/session_feedback_bridge.dart) separates durable acceptance from Run scheduling; reconcile uncertain outcomes explicitly, without replaying delivery or start. See [feedback ownership](../../docs/architecture/execution-model/feedback.md). |
| Settle a draft before leaving | [`session_presentation_lifecycle_bridge.dart`](lib/session_presentation_lifecycle_bridge.dart): register one asynchronous prepare-to-deactivate hook per pane presentation and unregister the **same callback**. Await local draft work, not Run completion. Focus changes aren't departure; this is not application exit or cancellation. [Departure settlement](../../docs/architecture/plugin-system/presentation.md#session-presentation-settlement) |
| Render an Inspection | [`session_content_inspection_bridge.dart`](lib/session_content_inspection_bridge.dart) reads frozen occurrence references; [`tool_activity_inspection_bridge.dart`](lib/tool_activity_inspection_bridge.dart) reads observable invocation snapshots; [`model_native_activity_bridge.dart`](lib/model_native_activity_bridge.dart) reads static approved display data. [`inspection_display.dart`](lib/inspection_display.dart) is a **helper**, not a grant: escape invisible/control text or produce a bounded compact label. |
| Build a Settings editor or modal | [`settings_field_editor_bridge.dart`](lib/settings_field_editor_bridge.dart) edits only the mounted field. To pass transient context to the form behavior, propose it with the same revision-checked replacement. [`presentation_dialog.dart`](lib/presentation_dialog.dart) shows the editor's child widget; check and dismiss the exact dialog with the **child's** context. See the [Model Reference editor](../../plugins/model_configuration/packages/frontend/lib/model_reference_editor.dart). |
| Copy text or report feedback from a Command | [`command_bridge.dart`](lib/command_bridge.dart) supplies bounded write-only clipboard and nonmodal text feedback. These are separate opt-ins for an admitted [prepared Session Command](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#prepared-session-commands); a context-free Command receives neither. |

### Host an editor

**Source text:** [`code_editor_bridge.dart`](lib/code_editor_bridge.dart) requests
and builds a view of one host-selected editor. That native owner holds text and undo;
the view has no controller, global document lookup or disposal API. Subscribe for
coalesced invalidation, keep the same listener to unsubscribe, and snapshot text
only when needed. Its revision counts notifications (even selection/layout), not
edits or file versions. Finish IME composition **before** Save, blur or departure.
View retirement releases access, not a retained text/undo owner. A contribution
that created one via `createContributionCodeEditor` explicitly releases it when
done. For file persistence, use [`environment_access_bridge.dart`](lib/environment_access_bridge.dart)
in an admitted finite operation, not a widget: replace against the **file read's
opaque provider revision**, never the editor revision. A missing write acknowledgement
is not proof the file is unchanged. See the [Source Editor implementation](../../plugins/source_editor/packages/frontend/lib/main.dart),
[code editor bridge test](../../app/test/code_editor_bridge_test.dart) and
[native input checks](../../docs/development/testing/native.md#focused-editor-checks).

**Markdown:** an opted-in mounted pane creates its own editor after hydration
using [`rich_document_editor_bridge.dart`](lib/rich_document_editor_bridge.dart).
Keep its handle across widget rebuilds. Snapshot **before** disabling input to
Send, Save or depart. `composition_pending` means wait for composition to finish
and retry after invalidation, even if the revision didn't change; blur, disabling
and unmount are not commits. Unsupported imports preserve the original source
read-only; `unsupported_serialization` supplies no safe Markdown to save.
`isBlank` tests document text, not formatting scaffolding. Release the editor
when done; unlike a retained code editor, pane retirement disposes the owner.
See the [Chat composer](../../plugins/chat_strategy/packages/frontend/README.md#rich-composer),
[bridge test](../../app/test/rich_document_editor_bridge_test.dart) and
[native adapters](../../app/README.md#native-presentation-bridges).

### Show a terminal or read-only output

- **Create a terminal:** [`environment_terminal_bridge.dart`](lib/environment_terminal_bridge.dart)
  is for an admitted Console creation action. It requests content in the captured
  Session Environment; the provider selects the shell. No process handle is
  returned. To display that retained resource, use [`terminal_surface_bridge.dart`](lib/terminal_surface_bridge.dart):
  request and build a fresh view handle, not another emulator. The host selects
  interactive/read-only behavior. The [stock Terminal](../../plugins/terminal/packages/frontend/lib/terminal_frontend.dart)
  shows both entrypoints in full.
- **Open read-only Console content:** [`console_bridge.dart`](lib/console_bridge.dart)
  lets a rich presenter open a declared same-installation, same-generation target
  with copied data, not a callback. Save bounded logical state while the resident
  is active, not at disposal. For a gesture capture `readConsoleInteraction()`;
  recheck that positive epoch after an await. Reselection is a new grant.
- **Render captured output:** [`terminal_projection_bridge.dart`](lib/terminal_projection_bridge.dart)
  creates an independent read-only parser and viewport, not a shell or transcript
  store. The reader owns the history cursor: advance only by the accepted prefix,
  pause on zero, stop on a negative result and yield between replay chunks. Choose
  always-follow or user-controlled follow explicitly. For cold reconstruction,
  keep the hidden view mounted during replay and await reveal before showing it.
  Scroll, selection and copy never grant input, paste, resize or signals. See the
  [Command Tools reader](../../plugins/command_tools/packages/frontend/lib/command_output_view.dart),
  [projection test](../../app/test/terminal_projection_bridge_test.dart) and
  [native terminal adapters](../../app/README.md#native-terminal-surface).
