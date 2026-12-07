# ADELE Desktop

Role: Local application/composition map

`adele_desktop` is ADELE's private Flutter desktop composition root. It owns
integration and hosting that require application authority or Flutter/native
composition, not the semantic definitions of plugins, product identities,
strategies, tools, providers, or canonical plugin-owned state.

Source/tests define current behavior. This README maps local ownership,
entrypoints, important invariants, and focused validation; it is not another
canonical architecture document. Start with the [documentation policy](../docs/README.md)
and [architecture overview](../docs/architecture/overview.md) for cross-system context.

## Ownership

| Application owns | Deliberately does not own / follow the owner |
| --- | --- |
| Construction of the shared `AdeleRuntime` and its registries/store/coordinators | Generic Extension Point semantics: [plugin system](../docs/architecture/plugin-system.md), [plugin API](../packages/plugin_api/README.md). |
| Normal prepared backend bootstrap and window-owned frontend activation | Source preparation/build semantics: [plugin layout](../docs/architecture/plugin-layout.md), [plugin builder](../packages/plugin_builder/README.md); backend hosting: [plugin runtime](../packages/plugin_runtime/README.md). |
| Shared startup settings projection and Global Settings I/O/UI | Scalar/record semantics: [settings](../packages/settings/README.md); configuration ownership and apply boundaries: [profiles and configuration](../docs/architecture/profiles-and-configuration.md). |
| App-native implementations of public bridges, including the directory picker | Public presentation/bridge contracts: [UI](../packages/ui/README.md); local-path selection semantics: [Local Directory Project](../plugins/local_directory_project/README.md). |
| Product lifecycle composition and publication | Product identity definitions: [product model](../docs/architecture/product-model.md), [product package](../packages/product/README.md); provider behavior: [Environment](../packages/environment/README.md), [Git](../plugins/git/README.md). |
| Private per-Project SQLite hosting, confinement, migrations, and connection lifetime | Source semantics/backing placement: [Project provider contract](../packages/core_extensions/README.md#project-provider) and [Local Directory Project backend](../plugins/local_directory_project/packages/backend/README.md). |
| Exact-generation mediation of Session- or Environment-addressed relational storage | Public [Project storage contract](../packages/project_storage/lib/adele_project_storage.dart); plugin schema/state semantics: [plugin persistence](../docs/architecture/plugin-system.md#plugin-owned-state-and-persistence). |
| Declared backend Capability consumption and exact-generation handles | Public [backend consumer API](../packages/plugin_backend_support/README.md#capability-consumption); provider selection: [capabilities](../packages/capabilities/README.md); semantic generated contracts remain plugin-owned. |
| Session execution hosting and provider/tool/context adaptation | Public [orchestration](../packages/orchestration/README.md), [model-tool](../packages/model_tool/), and [model-provider](../packages/model_provider/) contracts; generic mechanics in [agent kernel](../packages/agent_kernel/README.md). |
| Tool policy composition, exact-invocation approval, Run activity projection, incremental evidence storage, and read-only recovery | Stock policy decisions: [Conservative](../plugins/conservative_tool_policy/README.md#decisions). Concrete strategy sequencing, conversation state/history, and grouping: [Chat](../plugins/chat_strategy/README.md). |
| Generic shell, Task Browser/Session/Inspection hosting, grouped Main Content, shared console chrome, and application-local window state | Browser presentation: [Task Browser](../plugins/task_browser/README.md); console content: [Terminal](../plugins/terminal/README.md); tool behavior and bespoke cards: [Filesystem](../plugins/filesystem_tools/README.md), [Command](../plugins/command_tools/README.md), and [Search](../plugins/search_tools/README.md). |
| Global Command Palette and application-owned Commands | Presentation-independent Command contract, composition, and dispatch admission: [core extensions](../packages/core_extensions/README.md#commands). |
| Trusted host credential identity and lifecycle | Internal OS storage binding: [credential store](../packages/credential_store/README.md); authorization and configuration separation: [profiles and configuration](../docs/architecture/profiles-and-configuration.md#credentials-and-secrets). |
| Temporary source-checkout provider/model selection | OpenAI protocol, credentials, and provider algorithms: [OpenAI backend](../plugins/openai/packages/backend/README.md). |
| Live in-memory product graph and fixed startup participation | General installation/Profile management and complete runtime restoration remain unimplemented: [profiles and configuration](../docs/architecture/profiles-and-configuration.md), [storage scope](../docs/architecture/product-model.md#storage-scope-and-limits). |

## Normal startup

[`main.dart`](lib/main.dart) launches `AdeleApplication` in
[`application.dart`](lib/application.dart). Application State constructs one
`NativeAdeleRuntime` synchronously, retains it across rebuilds, and explicitly starts
asynchronous plugin bootstrap.

The maintained Linux checkout launcher also selects `lib/main.dart`, including
debug/profile/release builds. Session Evaluator participates through an ordinary
combined backend/frontend installation; there is no evaluator-specific native
adapter, launcher, or application attachment. Its prepared Session Command uses
generic capture, owning-backend routing, and opted-in clipboard/feedback bridges.
The [plugin](../plugins/session_evaluator/README.md#ownership) owns preparation,
strict completion validation, automatic README-path copying, and safe outcome
messages. The generic host retains its path-only `BackendLocalStateService`,
delegating to existing local-state policy without granting filesystem-writing
authority. See the [handoff procedure](../plugins/session_evaluator/README.md#desktop-handoff)
for immediate sensitive-data export, directory semantics, and limitations.

```text
Flutter application
    -> construct NativeAdeleRuntime
    -> discover shared prepared installation catalog
         +-> notify window -> activate prepared frontends -> ExtensionRegistry
         +-> start valid prepared backends
                  -> ready advertisements
                  -> existing capability/extension registries
    -> window / product / Session interaction
```

`AdeleRuntime` is the pure-Dart host graph.
[`NativeAdeleRuntime`](lib/terminal/native_adele_runtime.dart) adds desktop-owned
terminal resources without putting Flutter in that shared import graph.
Both runtimes statically activate zero stock plugins. Construction is
provider-free: it starts no backend host or compiler, loads no credentials, and
creates no Project, Task, Environment, Session, or Run.

The runtime owns one `CapabilityRegistry`, one `ExtensionRegistry`, one
`InMemoryProductStore`, and the shared `RunIdSource` used by default execution
controllers. Run ID allocation and injection follow the
[terminal history model](../docs/architecture/product-model.md#terminal-run-history).
`ProductLifecycleCoordinator.generated` receives the registries and store;
`InferenceContextComposer` uses only the shared extension registry; and
`ApplicationPluginBootstrap` uses the shared capability and extension registries.
Lifecycle additionally owns private `ProjectDatabase` instances for durable opens
and separate immutable terminal and recovered-evidence views; constructing the runtime does
not open a database. Lifecycle is constructed before
bootstrap so the runtime can supply the generic
`projectStorageServices(lifecycle, connection)` infrastructure factory to every
backend connection without importing stock plugins.

Normal startup consumes prepared artifacts, never plugin source. Backend and
frontend availability are independent, but both owners consume the same catalog
and resolved settings snapshots. Missing plugin functionality remains unavailable
without app-native stock substitutes. Backend registrations enter the same generic
registries used by lifecycle and execution composition; installation presence alone
grants none.

### Normal backend startup

[`ApplicationPluginBootstrap`](lib/core/application_plugin_bootstrap.dart)
discovers installations through `PreparedPluginCatalog.discover` and publishes the
catalog before starting backends. It needs a shared `PluginBackendHost` only when
at least one valid backend component exists. Empty/unconfigured composition can
settle without a child process, including with frontend-only installations.

The bootstrap accepts generic deployment locations and an optional PluginId-to-argv
file. It forwards opaque arguments with `startupArgumentsOnly: true`; neither the
bootstrap nor shared host interprets provider credentials or stock configuration.
Separately, it projects declared scalar values from the shared
[startup settings snapshot](#prepared-settings) and passes them to each
`startPlugin(settings: ...)` call before that backend advertises readiness.
Backends opting into owned record types also receive a separately validated
nonsecret `records` projection through the same startup call, not scalar Settings
or a mutable record service. Separately authorized runtime reads are described in
[live record observations](#live-record-observations).
Ready advertisements are adapted by `PluginBackendActivation.registerAdvertised`
and `createRemoteExtensionAdapters` into existing registries, not an app-specific
stock activation table.

`PluginBackendHost.startPlugin` invokes `createInfrastructureServices` with the
actual connection. The resulting storage dispatcher captures connection-owned
plugin identity and exact-generation validation, not caller-selected ownership.
Bootstrap supplies the distinct infrastructure context; operation tokens do not
grant this storage service. See [infrastructure access](../docs/architecture/contracts-and-capabilities.md#generation-scoped-infrastructure-access).

For installations with nonempty `backendConsumedCapabilities`, normal bootstrap
also appends the generated Capability-consumer mediator to that connection's
infrastructure map. It preserves the supplied services, including Project storage,
and rejects a collision with the mediation service ID rather than replacing a
dispatcher. Bootstrap adds no consumer service for undeclared backends. Missing
providers do not prevent consumer startup; declarations are not activation
dependencies.

The bootstrap owns per-backend startup rollback, termination observation, and
registration retirement. Local startup failures are isolated to that attempt;
shared-host failure affects all its backends. `ready` means bootstrap settled,
not that every component or a model is usable. Close waits for startup, retires
owned registrations before closing connections, then closes the shared host.
Accepted application exit first calls `stopStarting` synchronously, so a pending
configuration read cannot spawn a backend while admitted application work drains.
Already active generations remain available during cooperative settlement, until
normal runtime retirement or the accepted application-exit deadline.
Infrastructure access is revoked on retirement/rollback before asynchronous
cleanup, as well as on stop/close/termination. The bootstrap does not retire
registrations owned by external callers.

| Compile-time define | Deployment location |
| --- | --- |
| `ADELE_DARTAOTRUNTIME_EXECUTABLE` | Matched SDK runtime executable. |
| `ADELE_BACKEND_HOST_ARTIFACT` | Prepared shared-host AOT snapshot. |
| `ADELE_PLUGIN_INSTALLATION_ROOT` | Prepared installation root. |
| `ADELE_PLUGIN_STARTUP_ARGUMENTS_FILE` | Optional generic startup-argv file. |

Exact formats and transport belong to [plugin layout](../docs/architecture/plugin-layout.md),
[runtime catalog/startup documentation](../packages/plugin_runtime/README.md), and
[contracts and capabilities](../docs/architecture/contracts-and-capabilities.md).
The [bootstrap tests](test/core/application_plugin_bootstrap_test.dart) and
[real-host lifecycle suite](test/core/normal_task_git_integration_test.dart) in
`adele_desktop` cover generic startup failures, registration rollback, shared-host
loss and ordered shutdown, including close during startup. For Git's Task and
buffered-process behavior or Git remaining usable when OpenAI fails or stops,
see the [Git-hosted and interaction suites](../docs/development/testing.md#focused-normal-git-task-and-startup-checks).

### Backend Capability consumption

[`BackendCapabilityHost`](lib/core/backend_capability_host.dart) implements the
public `BackendCapabilityConsumerService` for one actual consumer connection and
its prepared Capability allowlist. It uses the existing `CapabilityRegistry`, then
checks the selected service and actual `PluginBackendActivation.ownsProvider`
provenance. That activation owns the configured channel built from its exact
provider connection; matching endpoint or PluginId metadata cannot substitute for
it. Owner lookup includes already active peers while bootstrap is still starting.
The application supplies routing and lifetime policy only; the independent AOT
consumer owns its semantic generated client and the app imports no plugin-specific
service contract.

`BackendCapabilityHost.maxHandles` bounds retention to 64 handles per consumer
generation without reselection or per-target retirement observers. Retired target
handles stay in the bounded table until release or consumer close, so release can
still fence an admitted result. Each call checks the captured binding at admission;
provider registration retirement does not generically invalidate an admitted unary
completion. One detachable `connection.onInfrastructureRevoked(close)` observation
clears the table synchronously. The mediation dispatcher admits requests concurrently
so release is not queued behind a pending invocation. This path has no streams or
operation-scoped host grants and does not propagate an enclosing operation's
authority. The [canonical boundary](../docs/architecture/contracts-and-capabilities.md#prepared-backend-capability-consumption)
owns these selection, lifetime, and authority rules; the [public facade](../packages/plugin_backend_support/README.md#capability-consumption)
owns plugin usage and generated mediation transport.

The [AOT integration suite](test/core/backend_capability_integration_test.dart)
owns independent prepared consumer/provider composition through normal
catalog/bootstrap and the public generated contract. The [host suite](test/core/backend_capability_host_test.dart)
owns lower-level exact-binding and handle lifetime cases using a scripted transport
peer with real connections and advertised activations. These are validation
owners, not claims of passing results; use the [focused checks](../docs/development/testing.md#focused-backend-capability-checks).

### Backend Capability publication

[`BackendCapabilityPublicationHost`](lib/core/backend_capability_publication_host.dart)
binds one actual connection to its successful composite activation. Bootstrap adds
the reserved infrastructure service independently of consumption, configuration,
and credential declarations, then attaches it only after ready registration succeeds.
The service continues existing advertisement authority; it never accepts a plugin
or generation selector. It serializes bounded requests and retains only live exact
group handles. The activation, not this table, owns initial and dynamic registrations
and their generation cleanup. Reserved-service collisions fail rather than overwrite
caller-provided services.

The [host tests](test/core/backend_capability_publication_host_test.dart) own request
bounds, exact attachment, foreign/stale handles, safe failure adaptation, and pending
shutdown. The [independent AOT proof](test/core/backend_capability_publication_integration_test.dart)
uses normal bootstrap, public inference/catalog contracts, and an unchanged peer
consumer to exercise same-generation add/replace/retire with held requests/streams
and unchanged sibling/Command bindings. The publication host imports no concrete
provider plugin and does not initiate refresh. Public usage belongs to
[backend support](../packages/plugin_backend_support/README.md#capability-publication);
ownership and replacement guarantees belong to the
[canonical lifecycle](../docs/architecture/contracts-and-capabilities.md#dynamic-capability-publication).

### Prepared frontend activation

Window-owned [`ApplicationFrontendBootstrap`](lib/frontend/application_frontend_bootstrap.dart)
uses that same catalog and the runtime's existing `ExtensionRegistry`, without
waiting for backend readiness. Data-only prepared descriptors identify supported
presentation and behavioral entrypoints. `InstalledFrontendActivation` owns each
independent generation's registrations; [`PreparedFrontend`](lib/frontend/prepared_frontend.dart)
retains prepared bytes and supplies interpreted execution/presentation.

The [prepared activation suite](test/prepared_frontend_activation_test.dart) in
`adele_desktop` checks additive frontend discovery and Source display ambiguity
with a probe EVC, independently of any stock plugin. For the required stock
registrations at application startup, use the [normal product workbench interaction](../docs/development/testing.md#focused-normal-product-workbench-checks).

`PreparedCommandExtension` is adapted here into an ordinary `CommandContribution`,
independently of presentations and backends. Activation validates the declared EVC
operation before registration. Availability reads only the exact registration's
local liveness; invocation captures that generation and uses `PreparedFrontend.invoke`
with a fresh evaluator, no arguments, an empty `PreparedFrontendBridges`, and strict
void/null decoding. No native authority or owning-backend lookup is supplied.
Registration retirement fences new admission; retiring the frontend generation
also invalidates its active operations through existing evaluator lifetime rules.
Captured bindings/callbacks never retarget a replacement, even when IDs are reused.

`PreparedSessionCommandExtension` uses the same point through
[`PreparedSessionCommand`](lib/frontend/prepared_session_command.dart). The window
supplies its existing `WindowSessionContext` to `ApplicationFrontendBootstrap`;
the adapter observes committed selection and backend readiness for synchronous
availability invalidation. Admission passes one captured Session ID string to a
fresh finite evaluator. Optional services use `backendForInstallation` and
`openPresentationChannel` with the existing `OwningBackendBridge`, not a strategy
binding or another plugin's backend. No backend is needed for an empty allowlist.
The registration is disabled while its finite operation is pending, preventing
duplicate admission until settlement. Independently declared `clipboardWrite` and
`feedback` opt into [`CommandBridge`](lib/frontend/command_bridge.dart); neither is
implied by Session identity or backend access. The bridge validates the operation
and captured backend before clipboard submission and after OS acknowledgement,
with write-only access and safe platform-failure results. The application renders
bounded feedback through `_showCommandFeedback` as a selectable 15-second SnackBar
with a close control, not a retained callback or plugin-specific action. Public
signatures/bounds belong to [UI](../packages/ui/README.md#interpreted-bridges).
`stopStarting` synchronously fences these operations during shutdown before the
window awaits other cleanup; exact backend retirement also ends pending native
waits. Registration-only retirement stops discovery observation without cancelling
admitted work. See the [Command lifecycle](../docs/architecture/plugin-system.md#commands-and-input)
and [authority boundary](../docs/architecture/contracts-and-capabilities.md#frontend-behavioral-operations).
The neutral [Session Command integration fixture](test/prepared_session_command_test.dart)
exercises actual catalog activation, interpreted execution, and generated AOT
unary/stream transport; `application_test.dart` checks window selection and palette
composition through the normal application.

`PreparedConsoleActionCommandExtension` and
`PreparedMainContentActionCommandExtension` instead declare one exact sibling
Console creation action or Main Content input action. Activation validates the
same-component target before publication, then captures its registered binding
through `ExtensionRegistration.owns`. The corresponding prepared host's
`createActionCommand` checks installation/generation metadata and captures the actual
action, including its label; it does not evaluate a second operation or resolve
another contribution by global IDs. Shared owner/dependent registration tracking
retires Commands when their exact target retires, including raw registration
closure. Command-only retirement leaves the target contribution intact.

The app implements native bridges when authority is required, while public
presentation semantics remain in [UI](../packages/ui/README.md) and Commands in
[core extensions](../packages/core_extensions/README.md#commands). Component
activation and per-view failures have different scopes: successful registration
is not proof that every view will render. A missing/failed frontend does not
invalidate canonical product objects or its sibling backend.

Retirement closes exact owned registrations and revokes captured factories and
bridges, never removing or retargeting a replacement generation. Hosts observe
binding liveness and dispose ordinary retired views. During application exit,
inert display subtrees can remain mounted while work drains; detach/dispose
releases them. This is window cleanup behavior, not plugin state persistence.
Descriptor details belong to [plugin layout](../docs/architecture/plugin-layout.md#prepared-frontend-descriptors)
and [plugin runtime](../packages/plugin_runtime/README.md#prepared-catalog);
concrete frontend behavior belongs to each plugin.

### Prepared settings

[`PreparedSettingsSnapshot`](lib/core/prepared_settings.dart) assembles the
catalog's validated declarations and resolves them through `GlobalSettingsStore`
for both independently activated frontends and backends.
`ApplicationPluginBootstrap.settingsForCatalog` memoizes the resolution for the
exact discovered catalog. `AdeleApplication` configures its loader before startup
and gives the same accessor to `ApplicationFrontendBootstrap`; frontend activation
does not depend on backend readiness. Normal application startup uses
[`GlobalSettingsService`](lib/core/global_settings_service.dart), the same retained
I/O owner as the Settings dialog, with roots captured at application mount. Only
immutable scalar results, provenance, and errors return to the UI isolate. No store
reads occur in widget builds or bridge calls. Startup with no declarations does not
read configuration. The standalone read-only `load` uses a short-lived isolate;
`resolve(catalog, globalOverrides: ...)` supports explicit default/override
resolution for isolated hosts and fixtures without reading user configuration.

The host binds `readPluginSetting` in the public contribution bridge to the exact
prepared installation and its validated declarations, not a caller-supplied owner
or a namespace-prefix guess. Main Content initialization, input/pane presentations,
and fresh finite operations receive the same startup values with their existing
liveness checks. Other presentation roles have no settings bridge. For backends,
`valuesForInstallation` validates the exact installation and projects only its
declared values. `PluginBackendHost.startPlugin(settings: ...)` copies the scalar
map for that generation, and plugin code reads it with public
`AdeleBackendSettings.fromBootstrap`. The delivery paths export no filesystem
paths, TOML, mutation, credentials, or other owners' settings. There is no backend
settings RPC or subscription; declaration/default/override semantics remain in the
existing Settings resolver rather than the transport.

Invalid known overrides fail each owning component's activation and retain an
attributable error in `InstalledFrontendActivation.failure` or
`InstalledBackendActivation.failure`; healthy unrelated components remain usable.
Whole-file load or catalog aggregation failures remain errors for components
declaring settings, without disabling settings-free frontends or backends. An
invalid schema is a settings-specific catalog issue, not an automatic executable
failure. A backend that consumes a missing required setting still fails explicitly
before readiness; a frontend read of an undeclared setting also fails.
Startup never creates or rewrites `settings.toml` or materializes defaults.

Consumer scalar settings are captured at startup, without watching or live refresh.
Edit global `settings.toml` manually or through Global Settings and restart ADELE
to apply changes, including to later Chat Runs and subsequently opened Source
editors. For Chat, use **Agents / Execution / Maximum Model Invocations per Run**;
its [declaration and Run boundary](../docs/architecture/profiles-and-configuration.md#chat-invocation-budget)
are plugin-owned, not Session configuration or an application hardcoded default.
See [configuration architecture](../docs/architecture/profiles-and-configuration.md)
for persistence/provenance and [prepared schema format](../packages/plugin_runtime/README.md)
for declaration ownership, bounds, and diagnostics.

### Host credentials

`AdeleApplication` constructs one app-private
[`CredentialService`](lib/core/credential_service.dart) at mount and retains it
across widget rebuilds. Its injectable factory defaults to
[`createNativeCredentialService`](lib/core/native_credential_storage_adapter.dart).
Construction does not access the vault. The lazily created Settings owner is paired
with one `RecordCredentialService` through the mount-captured
`createCredentialAssociations` factory. Accepted exit synchronously fences the
coordinator and Settings public admission, then cooperatively drains admitted
workflows before releasing the Settings worker and closing the credential service.
Canceled exit preflight leaves all owners usable. Widget disposal starts the same
drain but cannot await.

The adapter runs synchronous native calls in background Dart isolates, using the
internal `adele_credential_store` code asset. Linux x64 uses the OS Secret Service;
other platforms explicitly remain unavailable pending qualification. Credential
references use the internal [pure identity entrypoint](../packages/credential_store/lib/credential_reference.dart),
not plugin authorization grants. Trusted host values are validated opaque text of
at most 65,536 UTF-8 bytes. Presence returns no secret material, though the native
backend reads the one entry internally. Failures carry only fixed categories;
mutation uncertainty requires explicit reconciliation before retry.

OS prompts can keep an admitted call and service close pending, but not the
accepted application-exit response beyond its total budget. An isolate is not
cancellation, and no timeout implies rollback. The service does not cache secrets,
modify Settings/TOML, or provide cross-process CAS. It is not passed to plugins,
OAuth, or Session execution.

[`RecordCredentialService`](lib/core/record_credential_service.dart) is a part of
`global_settings_service.dart`, keeping association authority with private record
handles. Its `inspect`, `reconcile`, `attach`, `replace`, `establishLocal`, and
`forget` operations accept owner-bound views and declared slot IDs; writes also
accept `CredentialSecret`. These operations require a manual slot. Manual input
and its complete binding envelope are limited to 2,560 UTF-8 bytes; manual backend
credential reads have their own 2,560-byte limit. Results expose only a record
view and local-storage status, not references or protected payloads. Failures have
fixed categories and, when available, the latest acknowledged record handle. The existing Settings worker
owns validation and reference persistence; a shared admission gate spans OS waits.
[`ManagedRecordCredentials`](lib/core/managed_record_credentials.dart) extends
the same coordinator with trusted local reads and conditional updates. All pass
through the [managed mutation coordinator](lib/core/managed_mutation_coordinator.dart),
which also admits one-use reservations after confirmed pending publication.
Only per-association exclusion spans the caller's external work. Ready observations
and interrupted recovery observations are distinct; neither can settle a live
reservation. Same-reference transitions neither republish a record view nor
request provider apply. Only the [backend credential host](#backend-credentials)
bridges explicitly declared managed slots into this coordinator.
`AdeleApplication` supplies a callback for this retained coordinator through
`GlobalSettingsDialog` to `RecordCollectionPanel`; presentation creates neither a
second coordinator nor a credential storage adapter.
See the canonical [association lifecycle](../docs/architecture/profiles-and-configuration.md#record-association-lifecycle)
for exact binding, mutation ordering, partial failure, reconciliation and shutdown
rules. Settings hosts the owning plugin's saved credential presentation; it does
not implement provider authentication or interpret its publication outcome. See
[connecting a ChatGPT provider](../plugins/openai/packages/frontend/README.md#configured-chatgpt-authentication)
for the account workflow and release prerequisites.

Focused checks are `test/core/credential_service_test.dart`,
`test/core/record_credential_service_test.dart`,
`test/credential_application_lifecycle_test.dart`, and
`test/record_credential_application_lifecycle_test.dart`. Generic Settings controls
are covered by `test/record_credential_settings_dialog_test.dart`, with actual
OpenAI declaration/application composition in `test/application_test.dart`. The opt-in
[`credential storage smoke`](../tools/credential_storage_smoke.dart) provisions a
disposable real keyring and exercises the production adapter plus the gated
`test/credential_storage_responsiveness_test.dart` and the process/daemon-restart
association fixture `test/credential_association_smoke_test.dart`; see the maintained
[testing procedure](../docs/development/testing.md).

### Global Settings

The header Settings icon opens
[`GlobalSettingsDialog`](lib/ui/settings/global_settings_dialog.dart), before a
Project is open, in Task Browser, or over an active Session. It uses the existing
application Navigator's dialog route without replacing Main Content or changing
workbench ownership. Missing or failed plugin frontends do not remove Settings.
The dialog discovers its structure from the startup-prepared catalog, without
running plugin UI or scanning again. Preferences is the default view; declared record
collections appear alongside it using their catalog labels. Switching views retains
scalar controls and unsaved scalar/record drafts, with hidden controls excluded from
keyboard focus. Declaration metadata supplies categories, sections, labels,
descriptions, scalar controls, and search terms.

The dialog loads current persisted configuration on each opening, independently
of the immutable shared startup snapshot. Effective values and Default/Global
provenance remain visible while drafts are edited. Save is deliberate and per
setting; Reset removes an override instead of copying its default. Text input
does not write on each keystroke, enum labels are not serialized, and ordinary
strings accept multiple lines. Preferences Reload discards scalar drafts and reads
the current file.
Conflicts require this explicit reload rather than automatic merge or retry.
Other failures also require Reload to confirm disk state; a cleanup or lost-response
failure can follow publication and is not reported as proof that nothing was saved.

Collection views list readable records in stable ID order. Each row shows the
record's title and type label. When titles repeat, filenames distinguish those
rows before you expand them. Expand a record to see its actual filename (for
example, `openai-work.toml`) as a read-only detail. The collection directory
appears beside **Reload**. To create a record, choose **Add** and enter
the declared fields; the panel manages the record ID. See
[creating and editing records](../docs/architecture/profiles-and-configuration.md#creating-and-editing-records)
for direct optional inputs, authored empty values and recovery after an unconfirmed
Create. When a declaration selects a `filenameField`, the draft checks its name
against observed filenames (including diagnostic entries) as the user edits. An
unconfirmed Create retains the attempted location and ID, independent of later
input. Creation and editing share `RecordTypeDefinition.validate`; the worker
and host adapter validate again before persistence. Edits preserve unknown data
and comments within the native document API's limits.

[`RecordFieldEditorHost`](lib/ui/settings/record_field_editor_host.dart) mounts
explicitly requested plugin controls through `ApplicationFrontendBootstrap` and
`PreparedFrontend`, only for visible fields, including unset optional scalars. Its bridge carries one
field draft, not the Settings service. A contributed editor can propose one
scalar or one complete, bounded structure at its observed revision. The desktop
does not implement a model picker. See [record editor authority](../docs/architecture/profiles-and-configuration.md#record-field-editors)
and the [compiled form fixture](test/prepared_settings_field_editor_test.dart).

For a string field declared with `editor: "markdown"`, the draft owns a
[native rich-document editor](#native-rich-document-editor). Hiding the form
does not discard the document or its undo history. Create and Save use the
current safe Markdown snapshot, preserving the original string when unedited.
Unsupported restored Markdown is shown read-only; unfinished input composition
or unrepresentable edits block saving, rather than saving an older value or
treating the field as absent. Explicit removal of an optional document retires
its owner; callbacks for discarded input do not target the new blank document.

After a valid external rename within the collection, **Reload** shows the new
filename, including in the title when there is no usable display name. An existing
edit handle or backend credential capture stays tied to its original observation.
Files with malformed records, unavailable types or duplicate IDs appear alongside
healthy records as filename diagnostics, without Edit/Delete actions. Each existing
record's draft survives details collapse and section navigation. Cancel editing
discards only that draft. Collection Reload confirms discarding dirty existing-record
drafts, keeps creation drafts, and replaces the list and edit baselines only on a
successful read. A failed read retains the prior display and drafts with an actionable
diagnostic, not an empty collection.
Duplicate IDs, including malformed or unknown-type occupants, are never overwritten.
Create and Save publish presented values only after worker acknowledgement. The
**Delete** dialog identifies the record by title, type label and actual filename;
**Cancel** is the default. Deletion cannot be undone: it removes the entire file,
including unknown data, and discards any unsaved edits to that record. The host
rejects deletion while any credential entry remains, including unknown entries.
Declared associations must be explicitly forgotten first; unknown entries require
safe manual correction and Reload, not automatic cleanup. No automatic collection
refresh invalidates unrelated edits. Conflicts and uncertain update/delete outcomes
retain drafts and fence that record until explicit Reload; no retry or field merging
occurs. Known pre-write validation failures remain correctable without Reload.

After record creation, [`RecordCollectionPanel`](lib/ui/settings/record_collection_panel.dart)
generates manual controls and managed-slot details from the type declaration,
independently of scalar editing. An expanded saved managed slot can select an
exact prepared presentation. The [frontend owner](lib/frontend/prepared_settings_credential_presentation.dart)
retains its registration, saved-view authority, and owning backend; only the
record ID enters the widget. No presentation is mounted for creation drafts.
An unselected managed slot is informational, and a failed selection remains
unavailable. Manual slots begin unchecked;
opening Settings or navigating records does not read the vault. Explicit actions
check storage, set or replace a secret, establish a missing local value, forget an
association, or reconcile an uncertain outcome. Masked secret input is transient,
not a retained scalar draft. The [credential UI boundary](../docs/architecture/profiles-and-configuration.md#record-credential-management)
defines input clearing, returned-handle replacement, recovery and confidentiality
rules; a stored credential never implies provider authentication.

`GlobalSettingsService` keeps native TOML operations and conditional persistence
off the UI isolate. Main-isolate service owners lease one serial worker, with an
ownership guard against independent Flutter-engine writers. Each owner retains
its own scalar whole-document baseline and per-record snapshots. Immutable record
views carry private owner-bound revision handles, not native documents or persistence
baselines. Handles identify one collection, record ID, type, and observed revision;
Reload revokes the affected collection's handles, update replaces only its record's
handle, and deletion retires it. Awaited record CRUD and scalar operations settle
serially across all owners. Closing the dialog does not cancel a transaction.
Application shutdown fences and drains admitted requests before
releasing its lease.
`AdeleApplication.configurationRoots` injects the same temporary config/state roots
for startup and editing tests. See the
[canonical configuration ownership](../docs/architecture/profiles-and-configuration.md#configuration-persistence)
for process coordination and Linux-versus-other-platform write limits.

Malformed TOML and inaccessible files display diagnostics and the file path without
being overwritten. Invalid scalar overrides are not defaulted; Reset can recover
them through the existing settings API. Unsupported structures require manual repair
and Reload. Scalar and record declaration failures appear in their respective areas
without hiding a healthy independent catalog; installation-wide issues appear in
both. Missing/invalid schemas remain visible, and duplicate declarations or conflicting
collection labels reject aggregation. Repairing declarations requires restart.

The app's [`RecordApplyCoordinator`](lib/core/record_apply_coordinator.dart) tracks
runtime apply separately from storage, by collection, type and record ID. It runs
after the write gate is released and survives dialog dismissal. Overlapping saves
for one record coalesce; a late reply cannot overwrite the newer result. Settings
shows the latest result for the record, including the most recent deletion in a
collection. **Retry application** sends only the record ID to its declared live
owner; it never repeats Save, Delete or a credential mutation. Restart ADELE if
publication is unknown. See the [trigger and recovery rules](../docs/architecture/profiles-and-configuration.md#applying-confirmed-record-changes).

All configuration still uses one global layer. OpenAI applies its own configured
record changes without a vault read or network request during refresh. Applied
does not mean authenticated or selected for Chat. If the backend's [eight capture
slots](../plugins/openai/packages/backend/README.md#explicit-configured-refresh)
are occupied, retry after old work drains, or restart if all slots are still in
use. Without a declared control, editing remains persistence only. Scalar changes
still require restart.

### Startup records

`AdeleApplication` binds `ApplicationPluginBootstrap.configureRecordsLoader` to
`GlobalSettingsService.loadStartupRecords`, using the same captured configuration
roots and retained serialized worker as editing. `StartupRecordsView` in
[`prepared_records.dart`](lib/core/prepared_records.dart) validates and binds the
projection to the exact catalog and installation objects and their declaration
snapshot. Only `backendConsumedRecordTypes` are projected; namespaced strings alone
cannot grant access. Standalone bootstrap users must supply a record loader when
opting in. An undeclared backend receives `[]` without invoking a loader.

The separate worker operation uses `ConfigurationRecordStore` enumeration and
validation, not `loadRecords`: it neither publishes edit revisions nor replaces or
revokes Settings baselines/drafts. Native documents and file baselines stay in the
worker. Healthy records are ordered by collection, type and stable record ID;
optional absence remains omission from `values`. Malformed siblings remain
attributable host diagnostics and are omitted, while a whole-collection failure
fails the affected backend attempt, never appearing as an empty collection.
No startup read creates or repairs files or contacts the credential service.

Only immutable `{collection, type, id, values}` entries cross the backend boundary.
The projection excludes unknown TOML content, credential references, protected
values, host paths, document/baseline objects and handles. Bootstrap checks the
snapshot's exact owner and startup admission fence before `startPlugin(records: ...)`;
the runtime, shared host and public `AdeleBackendRecords` decoder each validate
and defensively copy the bounded payload. It lasts for one backend generation,
without retroactive updates, file watching or automatic restart. Explicit live
observations are separate from this startup capture.

The stock OpenAI backend materializes valid API-key and managed Sign in with ChatGPT
records into independent provider/context routes in that single backend generation.
The plugin owns both [API-key](../plugins/openai/packages/backend/README.md#configured-api-key-instances)
and [managed](../plugins/openai/packages/backend/README.md#configured-siwc-instances)
record-to-provider mappings; the app neither derives OpenAI IDs nor inspects
endpoints. Record IDs remain configuration identities, not credentials or host
authorization. These advertisements
do not prove local key availability or successful authentication. The separately
configured ChatGPT route remains the explicit source-checkout direct selection.
See the [configuration lifecycle](../docs/architecture/profiles-and-configuration.md#configured-openai-providers)
for revision and no-fallback rules.

### Live record observations

`AdeleApplication` binds `configureCurrentRecordsLoader` to the same retained
`GlobalSettingsService.loadCurrentRecords`. `ApplicationPluginBootstrap` installs
[`BackendConfigurationHost`](lib/core/backend_configuration_host.dart) only for
nonempty exact `consumesRecordTypes`, alongside the existing infrastructure services.
Standalone composition must explicitly supply the live loader; a startup loader
alone is not substituted. The caller sends no scope selectors. The host captures the
actual connection, catalog and installation, rechecks generation access before and
after the read, and validates the returned view's exact ownership.

The worker shares startup projection's enumeration and schema validation, but never
captures a startup credential batch or strict credential file identity. It does not
call editable collection Reload or replace draft/save baselines. Worker serialization
orders live reads with ordinary Settings CRUD across owners. Closing Settings fences
admission and late successful live results while draining admitted work; backend
retirement settles reverse requests without waiting for that drain.

The public `AdeleConfigurationClient.currentRecords()` returns independently
immutable records and a safe completeness flag, never raw host diagnostics. Invalid
entries are omitted with host diagnostics retained; collection-wide or transport-bound
failures remain failures, not empty snapshots. See the
[public facade](../packages/plugin_backend_support/README.md#current-records) for the
wire grammar and safe failures. The AOT
[`backend_record_startup_integration_test.dart`](test/core/backend_record_startup_integration_test.dart)
also exercises repeated persisted create/update/delete observations on one connection.

This is observation only. It does not update scalar startup settings, UI subscriptions,
OpenAI registrations, credentials, or existing provider/Run bindings. Startup credential
authority below remains bound to its original capture, even after a backend observes
new or edited records. Fresh credential authority requires the separate explicit
capture below; dynamic provider application is not supplied by either operation.

### Backend credentials

`AdeleApplication` also binds `configureCredentialAssociations` to its retained
`RecordCredentialService`. Bootstrap appends
[`BackendCredentialHost`](lib/core/backend_credential_host.dart) only when the exact
installation requests manual read or managed lifecycle access to at least one slot.
A standalone bootstrap must explicitly supply the matching coordinator. The
app-private `StartupCredentialReader` and `CapturedManagedCredentialReader` seams
keep the Flutter worker out of `AdeleRuntime`'s pure-Dart graph. Registration
performs no vault access.

The Settings worker retains a separate authority batch alongside its record
projection, never replacing editable record handles. The coordinator accepts only
genuine captures owned by that worker. The dispatcher binds startup authority and
independently releasable live captures to the actual connection, permitting only
captured records and declared slots through the existing reverse infrastructure
transport. `RecordCredentialService.captureCurrentConfiguration` reuses the
startup projection's Settings worker for a fresh batch without vault access;
it never upgrades `loadCurrentRecords` observations. The backend chooses four read
selectors, never a credential reference or native key; live handles remain private
to the public capture facade.

Before sending a backend's start command, bootstrap checks for a nonempty managed
slot grant. Only then does its actual starting connection reserve one of the same
eight capture slots and request an independent worker observation. The returned
records and completeness flag describe that batch, not the ordinary startup scan.
Its handle permits managed operations only; the ordinary startup manual-read
scope survives its release. Pending captures and releases still draining count
toward the bound. A failed start or revoked connection retires the batch through
the same cleanup path as an explicit capture, including late worker completion.

`readStartupCredential` reuses protected-envelope decoding and P1 nonreconciling
reads, with worker checks before/after storage and generation checks after waits.
Separate drain tracking allows ordinary Settings operations while a backend read
waits for OS unlock. Same-reference manual replacement and ordinary configuration changes
invalidate old authority instead of rebinding it. Explicit release revokes only its
live scope; close revokes all scopes and pending publication synchronously, then
drains captures and batch cleanup without pretending to cancel native operations.
The application drains admitted operations before owner disposal.

Managed reads and mutation admission require a genuine **handle-bound** capture.
The host retains bounded mappings to trusted observations and one-use reservations;
neither a revision nor a caller's copy of a record is an access grant. Capture
release or disconnect retires these mappings without closing the shared owners.
An invoked local write may still settle. Recovery retains association exclusion
while an authorized backend uses the interrupted payload; abandoning it leaves
the earlier external outcome unresolved.

A managed reference write uses the worker's original conditional baseline and
checks the live scope before invocation. A successful Attach may finish its initial protected write
using a private receipt for that write, discarded when the local workflow ends.
The original capture never follows a changed reference.

The [canonical credential model](../docs/architecture/profiles-and-configuration.md#backend-credential-delivery)
owns capture, staleness, external-writer limits and the inability to revoke a secret
already delivered in memory. OpenAI reads lazily against the selected revision's
scope (startup or live capture); it does not receive the app-private
service or native storage access. Failure remains with that selected instance, never
an account fallback. The [public contract](../packages/plugin_backend_support/README.md)
owns usage and fixed failures. Local test ownership is split between
[`backend_credential_host_test.dart`](test/core/backend_credential_host_test.dart),
[`startup_credential_authority_test.dart`](test/core/startup_credential_authority_test.dart)
and the real compiled
[`backend_credential_integration_test.dart`](test/core/backend_credential_integration_test.dart).

### Prepared Capability access

[`CapabilityAccessBridge`](lib/frontend/capability_access_bridge.dart) mediates
public callable Capability discovery/resolution for mounted Main Content panes.
`ApplicationFrontendBootstrap` passes the existing backend bootstrap's registry
to `PreparedMainContentHost`; each presentation receives a fresh bridge constrained
by its descriptor's Capability ID/major allowlist. No owning backend or Session
execution service is needed. Initializers and finite operations receive no bridge.

An opted-in Settings field editor gets its own `CapabilityAccessBridge` with an
**empty** direct allowlist. `ApplicationFrontendBootstrap` injects exact backend
ownership lookup and only the editor descriptor's `associatedAccess` pairs. Its
modal and handles are scoped to the editor presentation, not the Settings dialog
as a whole. The application neither decodes catalog entries nor proposes a model
reference for the plugin.

The bridge captures `ProviderBinding.requestChannel`, rather than looking up
connections or configuration by transported IDs. Its bounded local handle table
owns release and exact registration-retirement observers. Shared
[`BackendInvocationBridge`](lib/frontend/backend_invocation_bridge.dart) supplies
structured copying, lazy streams, cancellation/backpressure, and safe eval
settlement for this and `OwningBackendBridge`, with separate admission/settlement
policies. Production hosting contains no plugin contract adapter. Public APIs
belong to [UI](../packages/ui/README.md#interpreted-bridges); lifecycle and authority
belong to [Capability architecture](../docs/architecture/contracts-and-capabilities.md#prepared-frontend-capability-consumption).

[`prepared_capability_integration_test.dart`](test/prepared_capability_integration_test.dart)
prepares one authoritative synthetic plugin contract's native/eval projections,
separate backend AOT and frontend EVC artifacts, and ordinary installation metadata.
It uses catalog discovery, backend-ready advertisements, frontend activation, and
Main Content hosting, not a test-only native service adapter. The companion
[`capability_access_bridge_test.dart`](test/capability_access_bridge_test.dart)
isolates exact binding, bounded scope, admission/settlement, and stream lifetime.

[`EnvironmentCapabilityAccessBridge`](lib/frontend/environment_capability_access_bridge.dart)
is the separate contextual policy over the same `BackendInvocationBridge` transport.
`PreparedMainContentHost` supplies the actual mounted pane's Session and the
descriptor's separate `environmentReadCapabilities` and
`environmentBufferedProcessCapabilities`, independently of ordinary `capabilities`.
Explicit resolution freshly captures canonical Environment eligibility; handles
retain the selected registrations without re-resolution. Each request calls the
native helper below for its own read-only or buffered-process-only grant, according
to the resolver used. Process resolution checks the already-selected provider's
explicit permission; it never substitutes another provider. The request-only
public channel cannot open a contextual stream. Handle release and bridge
invalidation synchronously notify all outstanding operations; the host also revokes contextual access before
asynchronous frontend retirement cleanup. An exact `ExtensionBinding.onRetire`
subscription covers direct registration closure too, without requiring a frame or
registry-change delivery.

For native development diagnosis of contextual requests (including stock Diff
snapshots), close any existing checkout launcher, then run from the repository:

```sh
ADELE_ENVIRONMENT_CAPABILITY_DIAGNOSTICS=1 dart tools/adele.dart run linux
```

[`EnvironmentCapabilityDiagnostics`](lib/frontend/environment_capability_diagnostics.dart)
is enabled only in debug builds with that exact local flag. Bounded single-line
records identify the semantic service/method, captured callable and Environment
provider categories, grant kind, operation sequence, elapsed milliseconds, and
admission/invocation/response outcome. Declared failures retain only their safe
code; other exceptions use fixed classifications. No handles, authority tokens,
payloads, process arguments/stdin/output, snapshot contents, exception messages or
stacks are logged. Profile/release builds and normal unflagged launches are silent.
The logger cannot grant access, retry requests, change a failure or substitute an
Environment.

Stock Diff also supplies its originating single-request handle to safe client
settlement, allowing a successful native response followed by generated-client
decoding failure to be distinguished from invocation failure. This input-only
correlation does not expose diagnostics to interpreted code: settlement remains
`[true, value]` or `[false, null]`. Reused/unknown handles are not guessed at. When
reporting a failure, retain the matching operation records, selected scope, and
whether it occurs in a new minimal Git Task as well as the development Project;
do not attach Project databases or full process/snapshot payloads.

[`prepared_environment_capability_integration_test.dart`](test/prepared_environment_capability_integration_test.dart)
uses the same authored scalar/value-DTO proof contract with independently prepared
frontend-only EVC and backend-only AOT installations. Normal catalog/activation and
Main Content attachment lead to genuine reverse reads from captured Environment
materializations, with typed decoding in the interpreted frontend. It exercises
both sibling-associated providers and three distinct installations: an Environment
backend, an independent Environment-bound Capability backend, and the EVC consumer.
The independent backend imports no Environment implementation and receives no root
path or shared provider registry. Native bridge lifetime/bounds coverage shares
the contextual AOT suite below. None of these proof
contracts is imported by production application code.

The [buffered-process host suite](test/prepared_environment_buffered_process_integration_test.dart)
uses independent Environment, callable and frontend fixtures to check separate
grants, exact routing, concurrent presentations and retirement without claiming
rollback. The [stock Git buffered-process case](../plugins/git/packages/desktop_tests/test/prepared_git_buffered_process_integration_test.dart)
runs in `git_desktop_tests`, not `adele_desktop`: it checks the bytes returned
by the selected Git worktree through the independent callable and compiled frontend.

### Environment-eligible Capability selection

[`CapturedEnvironmentCapabilities`](lib/core/environment_capability_selection.dart)
is a native selection helper used by trusted host callers and the contextual bridge.
It reuses `CapturedSessionEnvironment` from
[`product_lifecycle.dart`](lib/core/product_lifecycle.dart), also used by text-file
operations, to capture canonical authority before lazy materialization.
`ApplicationPluginBootstrap.backendForProvider` finds the actual activation owner
of that materialization's exact binding. `resolveEnvironmentCapabilityProvider`
preserves explicit sibling eligibility and ordering, or selects a unique independent
`environmentBound` provider when there are no eligible siblings. Explicit selection
never falls back. Each requested Capability/provider selection, including
failure, is retained within that capture; the result's `validate()` checks both
bindings, captured backend owners, and declaration without replacing either.
`InstalledBackendActivation.retireProvider(binding)` can retire one exact owned
registration without closing its generation or siblings; contextual grants observe
both callable and Environment registration retirement independently.

The selected `ProviderBinding` works with existing generated clients, but this
helper grants no Environment access or contextual invocation authority. See the
[association architecture](../docs/architecture/contracts-and-capabilities.md#provider-associations-and-environment-eligibility)
and the [host selection tests](test/core/environment_capability_selection_test.dart).
The [activation integration](test/core/environment_capability_integration_test.dart)
uses real shared-host/backend AOT, normal advertisements/bootstrap, and a gated
canonical nonprimary Environment restore without a stock provenance plugin.

[`invokeEnvironmentCapabilityWithRead`](lib/core/environment_capability_invocation.dart)
is the separate native host authorization point for one generated unary call over
that retained selection. The consumer supplies its generated client/method over a
single-use channel; this production adapter knows only the public authorized-read
contract. Its read implementation uses the selected materialization directly and
observes exact callable, Environment-provider, and both backend retirements before
opening the operation grant on the callable's connection. Reverse reads use the
Environment's retained provider, which can belong to another backend. Grant
revocation does not await provider cleanup.
`invokeEnvironmentCapabilityWithBufferedProcess` shares this lifecycle and checks
`allowsEnvironmentHostService` on the exact Environment-bound registration. Its
only dispatcher is `AuthorizedEnvironmentBufferedProcessServiceDispatcher`, which
forwards the existing binary DTO to the same selected materialization's optional
buffered-process facet, validating before dispatch and after settlement. The host
runs no process and grants no file, streaming, or terminal service. Revocation
fences publication but cannot undo already-started effects; neither helper retries.
The [contextual AOT integration](test/core/environment_capability_invocation_integration_test.dart)
exercises normal bootstrap and actual reverse host requests using a synthetic
implementation of a plugin-owned contract. Its optional `onRetire` observer lets
the prepared bridge synchronously revoke a handle's outstanding operations; it does
not add universal unary cancellation or change existing native callers. Authority,
backend opt-in, and unary-only limitations belong to
[contextual invocation architecture](../docs/architecture/contracts-and-capabilities.md#contextual-unary-capability-invocation).

<a id="prepared-chat-frontend"></a>
### Prepared frontend artifacts

Source-checkout EVC compiler implementations live under `tool/`, not the runtime
import graph. Their Flutter test harnesses are selected explicitly below.
[`prepareDesktopFrontendArtifacts`](../tools/frontend_artifacts.dart) chooses the
compiler harnesses; [`stock_frontend_descriptors.dart`](../tools/stock_frontend_descriptors.dart)
is the stock build-side descriptor source. Flutter/eval compilation is development
infrastructure, not on-start compilation or a plugin installer.

| Harness under `app/` | Build-time inputs in addition to `ADELE_REPOSITORY_ROOT` |
| --- | --- |
| [`tool/compile_chat_frontend.dart`](tool/compile_chat_frontend.dart) | `ADELE_CHAT_FRONTEND_OUTPUT` |
| [`tool/compile_session_evaluator_frontend.dart`](tool/compile_session_evaluator_frontend.dart) | `ADELE_SESSION_EVALUATOR_FRONTEND_OUTPUT` |
| [`tool/compile_task_browser_frontend.dart`](tool/compile_task_browser_frontend.dart) | `ADELE_TASK_BROWSER_FRONTEND_OUTPUT` |
| [`tool/compile_source_editor_frontend.dart`](tool/compile_source_editor_frontend.dart) | `ADELE_SOURCE_EDITOR_FRONTEND_OUTPUT` |
| [`tool/compile_diff_viewer_frontend.dart`](tool/compile_diff_viewer_frontend.dart) | `ADELE_DIFF_VIEWER_FRONTEND_OUTPUT` |
| [`tool/compile_terminal_frontend.dart`](tool/compile_terminal_frontend.dart) | `ADELE_TERMINAL_FRONTEND_OUTPUT` |
| [`tool/compile_local_directory_project_frontend.dart`](tool/compile_local_directory_project_frontend.dart) | `ADELE_LOCAL_DIRECTORY_PROJECT_FRONTEND_OUTPUT` |
| [`tool/compile_tool_inspection_frontends.dart`](tool/compile_tool_inspection_frontends.dart) | `ADELE_TOOL_INSPECTION_FRONTEND` (`filesystem` or `command`), `ADELE_TOOL_INSPECTION_FRONTEND_OUTPUT` |
| [`tool/compile_openai_activity_frontend.dart`](tool/compile_openai_activity_frontend.dart) | `ADELE_OPENAI_ACTIVITY_FRONTEND_OUTPUT` |

For standalone preparation, bootstrap/generate first, supply those environment
inputs and an existing output parent, then run the selected harness from `app/`
with `flutter test --no-pub --concurrency 1 <harness>`. These inputs are not runtime
artifact defines. Normally use repository `run linux` / `build linux` instead.

[`prepareDesktopPluginDefines`](../tools/backend_artifacts.dart) prepares backends,
frontends, and a fresh installation root before launching Flutter on Linux. Builds
embed provisional absolute SDK/artifact/startup-file paths and depend on those
files remaining available on the checkout machine. Other desktop launcher targets
do not provision this normal stock deployment. See the
[toolchain](../docs/development/toolchain.md) and [plugin builder](../packages/plugin_builder/README.md)
for the broader preparation model, not portable release packaging.

### Native code editor

[`native_code_editor.dart`](lib/editor/native_code_editor.dart) is the app-private
adapter over CodeForge for supplied in-memory text. The primitive itself is not a
Main Content contribution, file/save model, diff editor, or LSP integration. No
Project, Task, Session, Environment, filesystem, AI, or network authority is
configured. The host chooses `plain`, `dart`, `json`, or `python` highlighting without a file path.
Dependency preparation belongs to the
[toolchain policy](../docs/development/toolchain.md#native-editor-preparation).

`NativeCodeEditor(text:, readOnly:, language:, enableFolding:)` is a `ChangeNotifier`
owning an ordinary `CodeForgeController` and `UndoRedoController`. Read-only,
language, and folding availability are fixed for that owner. Folding defaults to
false unless the constructing consumer opts in. `initialize()` awaits memoized
native-library initialization before constructing the controller. The owner retains text and
undo independently of widget lifetime; callers close it explicitly with `dispose()`.
Use one mounted view per editor, and separate owners for independent panes.
Focus and scroll resources belong to the widget; remounting does not promise
cursor or viewport restoration.

Native editing, focus, clipboard, and composition follow the component's ordinary
behavior. There are no ADELE focus epochs or custom composition-cancel policy.
An already admitted clipboard operation may complete on its original editor after
focus changes; it does not resolve a different current document.

[`CodeEditorBridge`](lib/frontend/code_editor_bridge.dart) implements the
[interpreted public UI stubs](../packages/ui/lib/code_editor_bridge.dart).
Compile-only `CodeEditorDeclarations` neither initializes Rust nor acquires an
editor. One runtime bridge captures one host-selected owner. Guessed, foreign,
and retired handles fail closed; there is no global current-document lookup.
`PreparedFrontend` retirement, failure, and disposal end interpreted access and
observation, not the independently owned editor. Native component operations
already admitted are not a new cancellation boundary. CodeForge types, controllers,
and Rust handles are not exported. The separate opt-in contribution bridge
supports supplied-text construction and release of retained native owners; the
per-view editor bridge exposes neither controller mutation nor file authority.

`readCodeEditorState` returns cheap `ready`, `readOnly`, `language`, and `revision`
metadata, without text or selection. Revision counts component notifications,
including selection/layout changes; it is not a content version or dirty flag.
Subscriptions coalesce these invalidations without reading or transporting the
whole document. `snapshotCodeEditor` deliberately returns a synchronous
`Map<String, dynamic>` containing only `text` and `revision`. It is a text
observation, not a save transaction or selection-range API.

#### Known limitations

The small retained fixes address specific buffered-text, deletion, scalar undo,
and CRLF Backspace cases, not lossless file-saving or general IME correctness.
Snapshots do not promise uncommitted composition text. The
[deferred native reproduction](../docs/development/testing.md#deferred-selected-composition-reproduction)
observed selected-range composition losing its pending replacement after either
blur/refocus of the same widget or full unmount/remount: replacing `a` in `ab`
with composing `x` ultimately left `b`, not `xb`; undo restored `ab`. Finish
composition before Save, leaving, or closing the editor. This is an upstream
departure edge, not an ADELE cancellation policy or a human OS/IME result.
Supplementary-character Tab/Shift-Tab and double-click word selection still have
documented upstream offset edge cases; their expanded patches were not retained.
Avoid those combinations during early development and use explicit selection or
space insertion instead. Source file saving does not resolve these edges or
establish general Unicode/clipboard/IME correctness. Other retained evidence lives in
[retained correctness findings](../docs/experiments/codeforge-correctness.md).
The native primitive has no ADELE-specific fixed text cap or memory bound;
Source file access remains subject to its Environment provider's complete-text limit.

See [focused owner/EVC checks](../docs/development/testing.md#focused-editor-checks)
and the [Linux profile/manual entrypoint](../docs/development/testing.md#integrated-editor-smoke).
Those procedures are not pass claims; earlier investigation results do not
establish human checks of this integrated path or macOS/Windows execution.

### Native rich-document editor

The app privately depends on patched AppFlowy Editor 6.2.0. Source preparation,
the dependency compatibility patches, licensing, and recovery commands belong to
the [toolchain policy](../docs/development/toolchain.md#native-rich-editor-dependency).
[`NativeRichDocumentEditor`](lib/editor/native_rich_document_editor.dart) owns one
in-memory AppFlowy document, editor state, transaction observation, and undo history.
It accepts supplied Markdown and a fixed read-only ceiling, without a document ID,
file path, storage service, or Session semantics. Ordinary rebuilding and complete
native view unmount/remount preserve the document and undo; focus and viewport are
view-local. Simultaneous mounts of one owner fail explicitly rather than taking over
the first view. Independent owners have independent documents.

Disposal revokes editing and closes the input service synchronously while its widget
is mounted. Physical editor-state disposal waits until the AppFlowy subtree is
removed; focus and the upstream notifiers not covered by `EditorState.dispose`
are also released. Normal view deactivation closes input without destroying the
owner. Disposal is idempotent. This addresses the mounted-focus requirement retained
in [`appflowy_editor_smoke_test.dart`](test/appflowy_editor_smoke_test.dart).
The small maintained selection-lifecycle dependency patch makes resize refresh
timers instance-owned and cancels them on selection release/disposal. The native
resize-then-unmount regression reproduces the unpatched null-selection crash.

[`RichDocumentEditorBridge`](lib/frontend/rich_document_editor_bridge.dart) creates
owners on demand from plugin-supplied Markdown, so a frontend may load content
asynchronously before creation. Its bounded handle table belongs to one exact
presentation/runtime, not a global document registry. It survives native view
rebuilding or temporary hiding only while that presentation remains live. Explicit
handle release, presentation failure/disposal, and prepared exit retention revoke
access and dispose the owned editors. Neither old handles nor cached widgets can
acquire a replacement generation. Exit retention may keep the evaluated outer
subtree mounted, but it does not retain editing authority or a document for later
reuse. A future consumer needing navigation-independent ownership must deliberately
integrate with host retention; this primitive does not supply persistence.

The public [UI bridge](../packages/ui/lib/rich_document_editor_bridge.dart) exposes
creation, view construction, editing enablement, invalidation subscriptions,
explicit Markdown snapshots, and release. Disabling native input closes an already
focused input client without replacing the document or undo history. Re-enabling
cannot override a fixed read-only or unsupported import, disposal, or retirement.
Notifications carry no document and selection alone does
not notify. The revision is document-transaction invalidation, not a dirty flag,
plugin persistence version, or save acknowledgement. Snapshots copy scalar data
across the evaluator boundary; AppFlowy state and native controllers never cross it.
Snapshots report `isBlank` from model text rather than Markdown scaffolding.
Native composition and settling input deltas return `markdown: null` with
`composition_pending`; callers must wait for safe completion before finalizing.
Pinned AppFlowy applies composing text to the model, but input closure does not
establish a commit. The adapter retains that safety marker across blur, disabling,
and remount, and notifies on composition completion even without a text revision.
Prepared Main Content descriptors must explicitly opt into `richDocumentEditor`
(default false). `PreparedMainContentHost` installs the bridge only for the admitted
mounted pane, not initialization, input actions, finite operations, or other roles.
Retirement synchronously revokes the exact presentation and its native owners.

Only supported text block builders and editing shortcuts are installed. No slash
menu, floating formatting menu, link navigation/menu, image/file insertion, native
upload dialog, HTML paste, or document-triggered network/filesystem operation is
wired. Links display inertly. Clipboard paste accepts plain text and rechecks the
same live mounted view after the asynchronous read. Native bold, italic, inline
code, selection, clipboard, and undo/redo remain ordinary editor interactions,
not a plugin transaction API.

Fenced code uses a top-level `code_block` leaf with one plain-text Delta and an
optional `language` attribute. A configured public paragraph component supplies
AppFlowy's multiline text, caret and mouse selection, with monospace text and a
shaded block wrapper. There is no second buffer, input client, syntax engine or
dependency on the older `appflowy_editor_plugins` implementation.

At the end of a top-level paragraph containing only an opening backtick or tilde
fence (at least three markers, optionally followed immediately by a supported
language), **Enter** replaces that paragraph with an empty code block. Within
code, **Enter** inserts a literal LF and **Tab** inserts a literal tab; neither
auto-indents nor interprets Markdown. **Alt+Enter** inserts a normal paragraph
after the entire unchanged code block and moves the caret there. Ctrl/Cmd+Enter
is not assigned. Arrow navigation and mouse selection remain native; formatting
shortcuts cannot add marks to code, including through a mixed selection.
Code IME replacements use their native ranges literally. The maintained AppFlowy
patch makes composition-only backtick formatting respect the installed shortcut
allowlist, so code commits stay literal without rejecting valid IME transitions
or maintaining a separate input buffer. See the [preparation contract](../docs/development/toolchain.md#native-rich-editor-dependency).

Backspace/Delete at a code boundary do not merge blocks or discard their language.
Ranges spanning multiple blocks and touching code can be selected and copied, but
typing, deleting, cutting and pasting across those ranges are not supported;
edit within one block instead. Both keyboard commands and native text-input
replacement enforce this restriction. Code clipboard data is plain text, and cut
and paste recheck the captured selection, content revision and live focused view
after the asynchronous clipboard operation. Undo/redo uses the existing document
history, including code creation and exit, without reparenting surrounding lists.

**Ctrl/Cmd+V** imports clipboard text as Markdown when the target is an empty
top-level paragraph and the first nonblank line starts with a recognized block
marker (ATX heading, list, quote, fence, image, table or HTML opener). Supported
headings, emphasis, inline code, lists and fenced code become native blocks using
the same Markdown adapter as hydration. Unsupported imports are rejected, not
partially imported or silently retried as literal text. Import uses the documented
post-edit normalization below, including canonical paragraph spacing rather than
retaining source-only leading/trailing blank lines.

**Ctrl/Cmd+Shift+V** always pastes literal text. Ordinary paste into existing text,
headings, lists or code also stays literal; it replaces a selection within one
block, preserving surrounding text and nested list ownership. Literal multiline
paste keeps all line breaks and whitespace inside that block, with CRLF normalized
to LF. It does not infer inline formatting from Markdown-looking punctuation.
Cross-block paste is rejected with feedback; select within one block instead.

Every paste validates the complete prospective document before changing live nodes
or Undo. Rejection displays a reason and recovery guidance, leaves the clipboard
and document intact, and emits no document invalidation/save. Explicit literal
paste is the recovery path for unsupported Markdown; it is not a second editor or
an automatic read-only replacement. Unsupported *restored* source still follows
the read-only policy below. Paste also fences composition, selection/focus changes,
content revisions, disabling, unmount and retirement across the clipboard read.
A successful paste is one transaction and a separate undo step. Neither paste
path uses AppFlowy's multi-block helper, which moves original nested list children
before recording Undo. Cut requires an explicit text selection rather
than deleting the last block at a collapsed cursor. Tab indentation and conversion
of nested/container blocks to paragraphs are not enabled; those transformations
can produce structures outside the supported Markdown subset. Read-only selection
does not attach a text-input client, but selection and explicit copy remain usable.

#### Markdown boundary

[`RichDocumentMarkdown`](lib/editor/rich_document_markdown.dart) maps a closed
Markdown AST subset to AppFlowy's document tree and exports without mutating it.
The prepared 6.2.0 wrappers are not safe defaults: import preformatting can rewrite
code, missing parsers discard blocks, inline conversion can lose nested styles,
and nested export reparents live nodes. The adapter uses public Markdown and
AppFlowy document APIs instead; it does not patch those codecs or expose native
JSON as the portable representation.

| Case | Behavior |
| --- | --- |
| Import without a document mutation | Snapshot returns the exact original string, including empty input, CRLF, blank lines and trailing whitespace. Selection and rebuilding do not switch to exported Markdown. |
| Editable subset | Paragraphs, headings 1-6, bold/italic (including nested runs), inline code with backticks, inert links without titles, bulleted/numbered/nested lists, single-paragraph blockquotes, and top-level fenced code. Unicode remains text. |
| Normalization after editing | LF, ATX headings, `-` bullets, sequential list numbering from the initial number, canonical paragraph spacing, emphasis delimiters and inline link destinations. Literal prose punctuation is conservatively escaped, except single underscores between ASCII letters/digits within one text run (for example, `read_file`); numeric entities protect literal backticks, edge whitespace and otherwise ambiguous newlines. Empty paragraph spacers become blank block separation. Code exports with collision-safe backtick fences without escaping or trimming its literal contents. |
| Unsupported imports | Indented or nested code, unclosed fences, complex/unsafe fence info strings, images, tables, HTML, task lists, strikethrough, hard breaks, reference/footnote definitions, link titles, complex quote/list bodies and separate adjacent same-kind lists. Outside literal code bodies, raw Unicode/control whitespace that the block parser can trim is rejected; entity-spelled whitespace is supported. The entire original source remains visible and snapshot-readable, with an explicit read-only reason; no partially decoded document replaces it. |
| Unsupported edited state | Export fails explicitly, including styled code, invalid code language/delta, CR-bearing code text, ambiguous emphasis, multiline inline-code spans, unknown attributes, unsupported nested structure or an empty paragraph whose removal would merge separate same-kind lists. The bridge returns `markdown: null` with `error: 'unsupported_serialization'`; callers must not save this as content. The native document remains available for correction/Undo. |

Fenced imports use a Markdown block-syntax extension, accepting closed backtick and
tilde fences of three or more markers. Language identifiers match
`[A-Za-z0-9][A-Za-z0-9_+.-]*`, retaining case; surrounding ASCII spaces/tabs in an
imported info string are allowed, but metadata, escapes and entities are not.
Opening indentation of zero to three spaces follows CommonMark structural
dedenting. All remaining code indentation, tabs, trailing spaces, blank lines and
Markdown-looking text stay literal. Imported line endings normalize only in the
native tree; an untouched snapshot still returns the exact original source.

The code Delta excludes the single structural newline before the closing fence.
Serialization writes an opening line, the complete code text, one structural LF,
and the closing fence. Thus empty code and code containing a newline remain
distinct; a trailing code LF produces an additional blank line before closure.
An immediate closing fence and one empty body line both import as empty code.
The exported fence is longer than every backtick run in the actual code, so even
embedded delimiter lines cannot close it prematurely. Repeated exports never
mutate the document. No full Markdown compatibility/diff framework is involved.
The subset is intentionally conservative, not a claim of general CommonMark/GFM
round-trip fidelity or complete IME/composition semantics.

The focused native, conversion, and compiled-EVC tests are automatically discovered
by the desktop target; see [validation](../docs/development/testing.md#rich-document-editor-checks).
These are pinned Linux Flutter widget-engine checks, not human keyboard/IME
acceptance or macOS/Windows packaging evidence. Stock Chat uses this shared bridge
through normal prepared Main Content hosting; its own generated backend service
still stores a String and owns draft persistence/atomic acceptance. See the
[Chat frontend map](../plugins/chat_strategy/packages/frontend/README.md#rich-composer)
for composer lifecycle, snapshot failure handling, compact layout, and limitations.

### Native terminal surface

[`NativeTerminalSurface`](lib/terminal/native_terminal_surface.dart) is an
app-private adapter over published `xterm2 5.2.0`, not a stock Terminal plugin or
an execution resource. Native code constructs the owner, feeds ordered text with
`write`, chooses initial `readOnly` configuration and callbacks, and explicitly
calls `dispose`. It requires no Project, Task, Session, Environment, or durable ID.
The emulator and incremental escape parser survive complete view unmounts; output
while hidden updates the same buffers without transcript replay. Execution owners
may permanently revoke its outbound routes while preserving read-only display;
that transition never grants authority to an initially read-only surface.

`title` and `observeTitle` expose the parsed window title independently of view
attachment. The adapter removes unsafe formatting/bidi controls, collapses
control/whitespace runs to one space, and bounds the retained label to 160 UTF-16
code units without splitting supplementary characters. Empty titles become null.
Title changes are coalesced invalidations, not output notifications or process
lifecycle evidence; observer failures cannot interrupt parsing. Common console
metadata applies its own display bounds before showing the title. The shared tab
chrome renders lifecycle status separately from the ellipsized process title.

The default initial grid is 80 columns by 24 rows. The default `maxLines` is 2,000 lines
**including the viewport**, per emulator buffer; native callers may choose another
finite value of at least 24. Rows cannot exceed that bound, and columns are capped
at 1,000, including output-requested geometry. Older parsed lines are evicted by
the emulator, not by truncating the input stream. Zero-sized layouts leave the
previous dimensions intact. No additional output transcript is stored.

Only one mounted view may attach to an owner, including an inert exit-retained
view. A competing attachment fails unavailable rather than stealing resize/input
control. Cache the widget across ordinary rebuilds; a fresh mount gets fresh
focus, selection, scroll resources, and a permanently scoped native facade.
Deactivation retires that mount; reparenting a live mount is not supported.
Disposal of the owner is idempotent: further `write`/`buildView` calls throw,
queued view actions are inert immediately, and the mounted terminal detaches on
the next frame. Disposing a view or retiring a bridge never disposes the owner.

Outbound callbacks have distinct native responsibilities:

- `onInput` receives authorized view-originated keyboard, paste, mouse, and focus
  reports. A captured old mount cannot send through a new attachment.
- `onResponse` receives emulator-generated replies. Ordered output feeding can
  produce replies with no view mounted, independently of presentation authority.
- `onResize` receives distinct layout-generated character columns/rows while an
  interactive view is authorized. Output-requested geometry stays emulator-local.
- Read-only owners suppress **all three** execution-directed sinks, not just text
  input. They still render controls, resize locally, scroll, select, and explicitly
  copy. Clipboard escape requests and iTerm2 clipboard capture are disabled;
  no URL launch, notification, file-transfer, or other ambient host action is wired.
  Theme/color queries are deliberately declined rather than coupled to a view.

[`TerminalSurfaceBridge`](lib/frontend/terminal_surface_bridge.dart) implements
the two interpreted-only [public UI stubs](../packages/ui/lib/terminal_surface_bridge.dart).
Compile-only declarations need no owner. The native bridge issues one opaque
handle to one runtime/presentation for its host-selected owner; guessed, foreign,
retired, or reused-runtime access fails closed. No mode flag or native object is
exposed. `PreparedFrontend` disposal, failure, and exit retention revoke the
same bridge. Cached widgets check access when actions arrive, including clipboard
completion; retained display is not continuing interactive authority. A fresh
presentation can receive fresh access to the surviving owner.

The deterministic [`terminal_frontend.dart`](test/fixtures/terminal_frontend.dart)
fixture imports only Flutter and public UI. The
[prepared-EVC test](test/terminal_surface_bridge_test.dart) compiles it with
declarations, writes actual EVC bytes, and mounts through
`PreparedFrontend.load/createPresentation`. The
[native tests](test/native_terminal_surface_test.dart) inspect real buffer state.
See [focused commands](../docs/development/testing.md#focused-terminal-checks) and
[dependency/toolchain evidence](../docs/development/toolchain.md#native-terminal-dependency).
The surface alone registers no catalog role. The separately prepared stock
[Terminal](../plugins/terminal/README.md) uses it through the shared Session console
below. Interactive terminal persistence remains absent.

[`TerminalProjectionBridge`](lib/frontend/terminal_projection_bridge.dart) is a
separate read-only capability for interpreted output presentations. Each view
lazily owns its own `NativeTerminalSurface.projection`; card and console never
share one mounted attachment. The bridge exposes bounded accepted text feeds,
controlled reset, scalar render/scroll state, and coalesced observation. It grants
no interactive surface writes, execution input, clipboard reads, resize callbacks,
or resource lookup. Native explicit selection/copy and local scrolling remain
available. Fixed projection geometry, pipe LF policy, and synchronous user-scroll
freeze are separate from the unchanged interactive PTY path. See the
[public capability](../packages/ui/lib/terminal_projection_bridge.dart) and
[Command Tools replay policy](../plugins/command_tools/README.md#replay-and-history).
The projection bridge owns disposal, unlike the host-selected interactive surface
bridge; a new view reconstructs output through its plugin rather than inheriting
an emulator cursor. Scoped replay yields check the original view before resuming;
follow uses painted cursor geometry so short layouts do not follow empty screen
padding. Generic projection hide/reveal readiness suppresses paint while retaining
native layout, then reveals only after the intended scroll position has settled.
Command Tools chooses a finite restoration target and keeps the terminal concealed
during cancellable prefix reconstruction; normal live pages do not toggle readiness.
Cold restoration remains O(prefix length), not an instant seek. Warm console
selection instead preserves the resident's emulator/parser and reader position
within the bounded working set described below.
Native and actual-EVC coverage lives in
`test/native_terminal_surface_test.dart` and `test/terminal_projection_bridge_test.dart`.

### Environment terminal ownership

[`environment_terminal_owner.dart`](lib/terminal/environment_terminal_owner.dart)
connects the surface to the selected public Environment terminal facet.
`NativeAdeleRuntime.terminals` owns the application-private Environment-keyed collection;
each `EnvironmentTerminalOwner` retains a distinct process resource and emulator.
Only an explicit host-authorized open materializes canonical Environment context.
There is no Session/Run creation, model tool, public terminal registry, or frontend
Environment selector. Production app code imports no concrete PTY/provider package.

An owner captures one `EnvironmentMaterialization` and exact registration, validates
them across asynchronous opening and before subsequent operations, and observes
retirement even with no output or view. It never restores or retries an existing
resource through a replacement generation. Opened evidence precedes output; EOF
without terminal completion becomes failure rather than fabricated success.
Completion/disconnection revokes native input, layout resize, and protocol replies
while keeping the screen available for inspection. Explicit release and runtime
shutdown clean up resources independently of Flutter widget disposal.
Native runtime close fences terminals and product admission synchronously, then
grants terminal owners their bounded cleanup window before base runtime/backend
teardown. Product cleanup joins backend teardown rather than blocking it, so
connection revocation can still settle pending Project opens.

Each live owner consumes one continuous ordered stream, feeding the emulator while
hidden. View-originated input and layout callbacks carry their original native
presentation validator through deferred dispatch; fresh access never revives an old
view's queue. Emulator `onResponse` instead uses only live resource authority, so
terminal queries still receive replies with no mounted widget. Callback failures
are recorded on the owner and trigger cleanup, not unhandled evaluator/Flutter
errors. Input admission is bounded to 65,536 pending UTF-16 code units and 128
chunks, with at most 8192 code units per dispatched message; pending resize is
coalesced. Closure or retirement discards queued effects before cleanup; it does
not roll back an already admitted effect. The provider's
[pending-output bounds](../plugins/git/README.md#interactive-terminals)
remain separate from emulator scrollback.

`EnvironmentTerminalOwner.observe` reports lifecycle, cleanup, and normalized title
changes, including while hidden; ordinary output does not rebuild console chrome.
The coordinator's `observe` reports collection changes. `shellCompleted` requires
actual shell-exit evidence, while `cleanupPending`, `cleanupSettled`, and
`cleanupSucceeded` describe resource cleanup separately. Neither the surface nor
the owner chooses tab-removal policy. `launchFailedWithoutResources` is deliberately
limited to failures before a terminal request was issued: successful local stream
cancellation alone is not proof that no remote resource was created.

[`environment_terminal_owner_test.dart`](test/environment_terminal_owner_test.dart)
isolates authority, queue, and startup/retirement races. The
[real integration](test/environment_terminal_integration_test.dart) prepares the
unchanged interpreted fixture, actual shared host and Git backend AOT snapshots,
and the provider's native helper before activation. It tests native input/resize,
hidden output/query replies, complete unmount/remount without respawn, and retained
completed/disconnected display. This is Linux debug widget/evaluator plus actual
Dart AOT backend/process coverage, not a cross-platform runtime claim. Stock console
composition is covered separately by the normal integration mapped below; its
widgets consume these owners rather than creating processes themselves.

### Session console

[`ConsoleController`](lib/ui/console/console_controller.dart) is window-owned;
[`WorkbenchConsole`](lib/ui/console/workbench_console.dart) renders its common tab
strip, creation menu, selection, visibility toggle, confirmation, and warnings.
Independent `consoleContributions` compose into this host without a single-provider
resolver or native stock fallback. The public [UI contract](../packages/ui/README.md#shared-console)
and [architecture](../docs/architecture/plugin-system.md#shared-console) define the
content/access and close boundaries.

Each native close confirmation has an exact request lifetime. Tab removal or
context/view revocation withdraws its owned dialog route and settles the abandoned
request without awaiting an answer or cleanup. Metadata updates do not withdraw
it, and route withdrawal cannot pop unrelated navigation or authorize cleanup.

`AdeleApplication` observes its [Window Session Context](#window-session-context)
to set the controller's Session after activation or accepted departure, and supplies
the shell's bounded console area only while a Session is presented. Task Browser has no panel, toggle,
or console creation actions, even with a selected Task. The console is outside the
Session/Inspection scroll views; navigation settlement blocks its input/focus too.
Presentation defaults to selected-only. `ConsoleContent.keepAlive` explicitly
opts into a lazy, least-recently-selected working set while this console is
expanded for one canonical Session object. `ConsoleController.presentationLimit`
defaults to four constructed presentation slots, including initializing, failed,
and selected presentations even when selected-only. Unvisited tabs never construct
views; eviction chooses an unselected resident, not the selected tab. `residentPresentations`
provides the host's admitted resident identities; it is not a history or resource
registry.

Within that set, tab switches preserve opted-in evaluator/widget state, native
projection/parser/viewport, readers, and bounded in-flight work. Hidden content
has no paint, semantics, pointer, focus, keyboard, or selected action authority.
`ConsolePresentationAccess.isActive` follows residency; its `interaction` is a
fresh selected epoch, and earlier epochs remain invalid after reselection.
Collapse, canonical Session identity change or null, console unmount, and host
close revoke the entire set. Content close, retirement, or eviction revokes its
exact resident. Revocation and native bridge/resource invalidation are synchronous.
Whole-set revocation fences lazy presentation admission before firing callbacks,
and nested teardown cannot reopen that fence. Construction captures a working-set
identity so an attempt interrupted by teardown cannot publish afterward, even if
the Session and selection are unchanged. A later host render may admit fresh cold
content normally; ordinary selective eviction does not close admission for siblings.
Current content eligibility is part of that lifetime even while hidden. Access
use and controller collection/notification reconciliation evaluate eligibility for
the exact Session, permanently evicting only residents whose predicate returns
false or throws. There is no watcher for arbitrary callback-captured state: loss
ends access as soon as a host check observes it. Reconciliation keeps healthy
siblings warm and restores eligible selection if necessary, without changing
unaffected selection epochs or LRU recency. Pending questions for ineligible
targets withdraw; logical content and resource ownership remain intact. Eligibility
recovery permits a fresh, lazily selected cold presentation, never revival of old
access. Predicate/reconciliation guards and snapshot iteration contain reentrant
checks; eviction removes the exact entry before notifying teardown listeners.
Removed Flutter subtrees from the previous mounted set can briefly overlap the
replacement set until frame disposal. Normal reconciliation therefore has at most
one previous set plus the new set, rather than a deferred resident cleanup queue.
Already admitted transport work and cancellation cleanup may settle later without
regaining presentation authority.
The four-slot bound is on authorized residents, not an absolute instantaneous
Dart-object or RSS bound. Lightweight content, bounded checkpoints, and selection
remain independent of those resident lifetimes. Selection is remembered per
Session among its eligible tabs; removing the selected tab prefers an eligible
neighbor.

[`PreparedConsoleHost.environmentForSession`](lib/frontend/prepared_console_host.dart)
checks canonical Session identity and its published Project/Task graph, then uses
`store.sessionAuthority(session.id)` to select the same-Task Environment. It never
falls back to Task primary. Eligibility is passive and creates no Environment,
terminal, or Run. A creation action captures that association before awaiting;
navigation cannot retarget its admitted work or let a late result steal the new
context's selection. Sessions sharing that Environment can show the same terminals;
another Environment cannot.

`PreparedConsoleHost.createActionCommand` supplies synchronous contextual
availability over that existing lookup and the controller's exact owner/action
liveness and pending state. Absence of a canonical Session or live target hides
the Command; an unavailable canonical Environment association or pending action
disables it. Visibility does not affect availability.
`ConsoleController.invokeExactAction` reveals first,
obtains a fresh UI binding, then delegates to ordinary `invoke`, which captures
creation before notifying navigation-sensitive listeners. Pending creation is
matched across UI-context changes by exact registration and action identity.
The same `ConsoleCreationAccess`, operation, bridge, numbering, and normal
selection/background-result rules serve both surfaces. Creation failure remains
`The console could not be created.`; stale pre-admission targets may instead fail
through ordinary Command containment. No Command concepts enter the public Console
contract, and the application's existing global interaction gate still fences
navigation and exit.

[`EnvironmentTerminalBridge`](lib/frontend/environment_terminal_bridge.dart)
copies validated `TerminalContentPolicy` from one short-lived EVC action into
[`TerminalConsoleContent`](lib/terminal/terminal_console_content.dart). Retained
native policy handles hidden title/lifecycle changes, close advice, and cleanup;
it never calls back into a disposed operation evaluator. Every selected view uses
fresh `ConsolePresentationAccess` and `TerminalSurfaceBridge` access to the same
owner. Interactive Terminal is not opted into resident presentation: deselection
still releases its view while the separately owned shell/emulator survives. The
stock frontend's [policy map](../plugins/terminal/README.md#terminal-policy)
describes conservative confirmation, actual-exit-only automatic removal, and
failure retention. Shell selection/startup remains with the
[Environment contract](../packages/environment/README.md#interactive-terminals)
and [Git provider](../plugins/git/README.md#interactive-terminals).

Prepared read-only console descriptors use `PreparedConsoleHost` and
[`ConsoleBridge`](lib/frontend/console_bridge.dart), not Terminal creation. An
authorized presentation may open only its explicit `consoleExtensions` from the
same prepared installation/generation. `ConsoleController.openOrFocus` deduplicates
the opaque key within the exact contribution and canonical Session. It admits
bounded plugin data plus metadata, never originating evaluator callbacks. Stock
Command Output explicitly opts into residency through its prepared descriptor;
other contributions keep the selected-only default unless they opt in. Each cold
remount receives fresh resident-scoped backend/projection bridges; retained logical
state is bounded opaque data, not a rendered transcript. `ConsoleContentState`
also owns one scalar `TerminalProjectionRetention` record. Native progress and
viewport changes checkpoint synchronously without entering eval; final bridge
release copies already-owned local state before disposal, even if presentation
authority has already been revoked. Detachment retains the known viewport offset.
Each new view takes an exact-owner lease, fencing stale snapshots; content release
clears and permanently retires that record. The plugin combines this accepted
native prefix/viewport with its logical reading mode when reconstructing a fresh
emulator. After a resident ends, no evaluator/widget/controller or hidden observer
is retained in that record. Warm resident observation remains separate from
selected interaction; this adds no global `PreparedFrontend` cache or
post-revocation plugin authority.
Missing optional console
hosting does not disable factual Inspection. Read-only content closes without
confirmation and releases no process resource. Command-specific reads, status,
history, and follow behavior remain in its stock EVC.

Close fences console actions immediately and starts forced content cleanup without
waiting for plugin advice or another confirmation dialog. Accepted application exit
starts canonical terminal cleanup alongside Console and Task/Run drains, rather
than waiting for execution first. The application deadline bounds collective
waiting and requests runtime teardown even when a cleanup action stalls.
Frontend retirement also removes its exact content. Cleanup warnings do not claim
that a process stopped. Session navigation releases resident presentation/readers,
not independent execution, capture, terminal resources, or retained lightweight
tabs. No tabs, titles, selection, or terminal transcripts are persisted by the
console host.

The [prepared Console host tests](test/prepared_console_host_test.dart) in
`adele_desktop` cover canonical Session authority, action admission, eligibility
and cleanup. Stock readers make host revocation observable; the read-only tab
beside Terminal in the tab-ownership case is synthetic. For the reader's own
checkpoint behavior or Terminal's close policy, use the [plugin-owned suites and
focused commands](../docs/development/testing.md#focused-console-checks).

Two `adele_plugin_interactions` suites use both stock frontends for different
purposes. The [Console residency suite](plugin_interactions_test/console/prepared_console_residency_interaction_test.dart)
checks that Session departure or loss of the Command fixture backend retires
readers without closing Terminal. Its scripted Command service and fake terminal
provider let tests hold reads and observe cleanup without running a shell.
The [normal workbench interaction](plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
instead runs real commands in Git worktrees: T3b displays foreground pipe output
beside an interactive Terminal; T2 opens real Git PTYs from the palette and `+`
menu. See the [workbench commands and prerequisites](../docs/development/testing.md#focused-normal-product-workbench-checks).

### ChatGPT source-checkout configuration

The source-checkout direct configuration selects
`dev.adele.openai.chatgpt-experimental`; it has no API-key provider selector.
Configured API-key and managed ChatGPT records are independently advertised and
can be resolved explicitly through the ordinary capability registry, without
changing the selected ChatGPT path.
`SessionExecutionOwners` passes that explicit provider ID to every
`SessionExecutionController`. Without a contributed [Run model preference](../docs/architecture/execution-model.md#run-model-preferences),
execution uses that ID, not the registry's first provider. Adding configured records therefore does not prefer
Work or Personal, and missing ChatGPT remains unavailable even when an API-key route
exists. Default resolution elsewhere retains the registry's provisional rank/ID
ordering, not an account preference policy. This launcher/backend-startup seam and app
model choice are temporary, not the
[Profile/settings architecture](../docs/architecture/profiles-and-configuration.md).

Set backend configuration before invoking the Linux repository launcher. It
snapshots references/public options into the startup-argv file, not tokens or
credential contents. **Model selection is different:**
[`StockChatGptConfiguration.fromEnvironment`](lib/plugins/temporary_chatgpt_selection.dart)
reads only `ADELE_OPENAI_CHATGPT_MODEL` during initialization. A model override
supplied only while building is not embedded; supply it when launching the built
app too. The [product selection cases](test/plugins/stock_openai_test.dart) check
this snapshot, not whether the backend advertises the selected provider. See
[stock OpenAI activation checks](../docs/development/testing.md#stock-openai-activation-checks)
to test that boundary separately.

| Environment variable | Current use |
| --- | --- |
| `ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE` | Credential-store reference for the source-checkout route; use an absolute path. No reference means no such direct route; configured provider records remain independent. |
| `ADELE_OPENAI_CHATGPT_MODEL` | App model selection; missing/blank defaults to `gpt-6-astra`. |
| `ADELE_OPENAI_CHATGPT_CLIENT_ID` | Optional public OAuth client ID; omission selects the experimental Codex-client opt-in. |
| `ADELE_OPENAI_CHATGPT_INSTANCE_ID` | Optional configured credential instance; backend default `development-chatgpt`. |
| `ADELE_OPENAI_CHATGPT_OAUTH_ISSUER` | Optional issuer override. |
| `ADELE_OPENAI_CHATGPT_REDIRECT_URI` | Optional OAuth redirect override. |
| `ADELE_OPENAI_CHATGPT_ENDPOINT` | Optional experimental Responses endpoint override. |

The launcher supplies `--chatgpt-only` for the legacy startup-argument path; it does
not suppress independently delivered configured provider records. Normal bootstrap's
argv-only mode also prevents OpenAI from exposing an inherited environment API-key
provider when startup arguments are absent. The explicit direct/development
`OPENAI_API_KEY` / `ADELE_OPENAI_ENDPOINT` route remains separate and never supplies
a configured record's missing key. No valid selected provider context means
unavailable, not fallback.
A configured file reference does not prove usable credentials: the backend can
advertise the provider before invocation discovers credential failure. That failure
does not invalidate the Project, Task, Environment, or Session.

The OpenAI backend interprets credentials, OAuth options, and endpoints. Normal
startup performs no browser login and adds no account UI or secure-storage claim.
Manual login is available after bootstrap through
`dart run plugins/openai/packages/backend/bin/openai_chatgpt_development.dart login`
from the repository root, with the credential-file variable above. Follow the
[OpenAI backend README](../plugins/openai/packages/backend/README.md) and
[ADR 0028](../docs/adr/0028-experimental-chatgpt-openai-configured-instance.md)
for credential semantics and experimental support limits.

## Current product shell

The current, limited normal path is:

```text
open Project
    -> browse/select Task or create Task + primary Environment
    -> open retained Session or create/present Session
    -> submit/schedule Run
    -> observe / approve / inspect execution
    -> return to Task Browser after presentation settlement
```

`AdeleApplication` coordinates these actions; the light Material 3 `AdeleShell`
hosts plugin presentation and Project/Task/Session breadcrumbs. The presented
Project/Task/Environment/Session and Inspection arrangement are window-local state,
not new product identities or a final workbench architecture.
The [product model](../docs/architecture/product-model.md) owns their semantics.

### Command Palette

[`CommandPalette`](lib/ui/commands/command_palette.dart) is global shell chrome,
available before Project opening, in Task Browser, and in the Session workbench.
The AppBar button and built-in desktop shortcut, **Ctrl+Shift+P** on Linux/Windows
and **Command+Shift+P** on macOS, both use `_invokeShowCommandPalette()` to resolve
the live `dev.adele.command.show-palette` Command through `CommandResolver` and
admit it through `ResolvedCommand.invoke()`. Neither opens a separate palette
outside the Command system.

[`CommandPaletteShortcut`](lib/ui/commands/command_palette_shortcut.dart) owns
the single fixed mapping at the application's home-route shell boundary, using
Flutter `Shortcuts`/`Actions` and testable target-platform conventions. Its fallback
focus supports the initially empty shell; ordinary text fields and native editors
retain their own focus behavior. The terminal adapter yields only this scoped chord
before enhanced terminal protocol encoding and suppresses its repeat/release events
according to the initial press, even if modifiers change while P is held.
The shortcut checks live availability and application interaction gates, ignores
repeated activation, and does not consume an inadmissible Command. Dialog routes
own their input independently; even a modal that leaves focus behind fences the
underlying shortcut. Existing native IME ownership is unchanged.

[`AdeleApplication`](lib/application.dart) owns two native Command contributions
through an `ExtensionRegistrationGroup`, with Command IDs
`dev.adele.command.show-palette` and
`dev.adele.command.toggle-console`. Show is hidden while its dialog is presented,
preventing nesting. Toggle is hidden without a presented canonical Session,
enabled in an interactive Session, and disabled during navigation/exit settlement.
It uses the existing window `ConsoleController`, without separate console state
or Session/Environment authority. Registrations retire during application close;
disposal starts the same cleanup, and graceful exit awaits it. Captured bindings
never revive on remount or ID reuse.

The modal focuses search and consumes `CommandResolver.discover()`'s unique catalog.
App-local pure-Dart [search policy](lib/ui/commands/command_search.dart) ranks
case-insensitive exact labels/IDs first, then label prefixes, ordered word prefixes,
and substrings. ID prefixes/segment prefixes remain useful; ordered label fuzzy
matches prefer consecutive characters, word starts, early positions, and fewer
gaps. Weak ID substrings rank last, and IDs do not use fuzzy subsequence matching.
Whitespace is normalized; multiple terms can skip intervening words, and label
fuzzy matching ignores spaces (`nt` or `ntrm` finds New Terminal, `os` finds Open
Source...). Equal relevance retains the resolver's case-insensitive label/ID order;
empty or whitespace-only search preserves that unfiltered order. Search returns
the original resolved bindings, not new Command identities or composition decisions.

Hidden entries are omitted, disabled entries cannot be invoked, and conflicts have
no arbitrarily selected row. Availability does not affect relevance.
Up/Down and Enter work from search, ordinary Tab focus activates its own control,
and Escape dismisses the dialog. Query edits select the best result; registry
changes rerank membership while preserving only exact selections. Keyed rows
retain Tab-focus identity across reordering; a replacement requires fresh user
selection and cannot inherit the retired row's callback authority.
Availability is reevaluated on build and before invocation, not polled. The palette
also listens to optional `availabilityChanges` signals from unique live Command
registrations, including hidden and search-filtered entries, to refresh their
current callback state. It cancels subscriptions on conflict, retirement, or palette
disposal; signals never replace exact invocation admission.

Dismissal returns an exact resolved Command to application dispatch, allowing the
invoked operation to present its own input. Navigation and exit dismiss/fence the
palette; application dispatch checks interaction again and the public domain
revalidates admission. Failures use a bounded generic snackbar, not exception text.
Native/in-process, context-free remote backend, and prepared frontend
Commands share this registry and palette path.
[`RemoteCommandAdapter`](lib/core/remote_command_host.dart) adapts
backend-ready advertisements through the existing remote adapter registry, without
requiring a frontend, presentation, or open Project. Backend retirement removes
its registrations and refreshes an open palette through the existing registry stream.
Prepared frontend activation adapts behavioral descriptors through that same point;
frontend retirement refreshes membership identically. The palette has no transport
or descriptor-specific path. The Session-aware form is described in
[prepared activation](#prepared-frontend-activation); the sibling-action adapters
are described in
[Session console](#session-console) and [Grouped Main Content](#grouped-main-content);
general contextual authority,
plugin/default keybinding registration, configurable bindings and overrides,
and automatic Main Content/Console action projection
remain unimplemented.
Semantic boundaries belong to [Commands and input](../docs/architecture/plugin-system.md#commands-and-input).

<a id="b1-project-opening"></a>
### Project opening

The shell renders live `ProjectSelectorContribution` actions from the existing
registry. The stock [Local Directory Project selector](../plugins/local_directory_project/README.md)
is a prepared interpreted frontend, not an app-linked implementation. Its evaluated
`selectProject` calls the public [directory-picker bridge](../packages/ui/README.md#interpreted-bridges).
The app's [`DirectoryPickerBridge`](lib/frontend/directory_picker_bridge.dart)
owns native `file_selector.getDirectoryPath`; the evaluated frontend owns lexical
local-path normalization into a `file:` URI. The contribution also names an
explicit Project provider; its independently prepared AOT backend validates source
semantics and describes backing placement through public `ProjectProviderService`.

The app resolves the provider before invoking the picker and validates exact
selector/provider liveness and same-installation ownership before picking, after
picking, and after provider preparation. Every prepared selector requires its
exact ready owning backend, proven by owned capability registration rather than
matching semantic IDs. See [selector ownership](../docs/architecture/plugin-system.md#project-selector-ownership).

`ProductLifecycleCoordinator.openProject` accepts the selected `sourceLocation`,
exact `ProviderBinding`, and optional host `validateSelection` callback. Private
[`ProjectDatabase`](lib/core/project_database.dart) validates source/backing paths
and symlinks, hosts `sqlite3`, and coordinates explicit SQL migrations. After final
binding validation, SQLite work is synchronous. After the identity/source commit,
`loadProductGraph` reconstructs Tasks, Environments, Sessions, their semantic
Environment associations, and terminal Run records. Separate `loadExecutionRestoreSet`
reconstructs sealed terminal snapshots and unsealed execution evidence. Lifecycle validates
all restore sets before publishing the graph through `publishRestoredProject`
and retaining activity outside the product store. Stored strategies and
Environment providers are not resolved; missing Chat or an Environment provider
does not prevent these records loading or cause plugin tables to be touched. Later
provider/frontend retirement does not invalidate the published Project.
Schema, reopen/move behavior, and failure rules have one canonical home in
[Project storage](../docs/architecture/product-model.md#project-storage).

Cancellation creates nothing; failures are local and do not try another selector.
Pending selection blocks duplicate actions. Retirement or window close prevents
late results from publishing a Project, without forcibly closing an open OS dialog
or migrating the operation. Picking uses the frontend/native bridge, while backing
preparation uses generated backend RPC; neither obtains Session/Environment
authority. Opening a directory does not validate it as a Git source; that belongs
to later Environment establishment. A headless caller can open a known source
through the same provider/lifecycle path without a frontend. `createProject` is
explicitly volatile for development/deterministic fixtures, not a durable-open fallback.

Native integration requires writable access for SQLite and its sidecars. The macOS
user-selected entitlement is `com.apple.security.files.user-selected.read-write`,
replacing picker-only read access, in both
[Debug/Profile](macos/Runner/DebugProfile.entitlements) and
[Release](macos/Runner/Release.entitlements). Generated
[Linux](linux/flutter/generated_plugin_registrant.cc),
[macOS](macos/Flutter/GeneratedPluginRegistrant.swift), and
[Windows](windows/flutter/generated_plugin_registrant.cc) registrants wire the
native picker plugin. These files establish wiring, not platform feature parity.

Interactive OS picking and macOS/Windows builds are not established by these
registrants, entitlements, or path-conversion tests. Evaluated tests use a fake
native picker; Windows path-conversion cases are not Windows integration proof.
See [selector and provider authority tests](test/project_opening_test.dart),
[durable lifecycle tests](test/core/durable_project_lifecycle_test.dart),
[database tests](test/core/project_database_test.dart),
[bridge tests](test/directory_picker_bridge_test.dart), and the plugin's
[hosted normalized selection, SQLite reopen and cancellation tests](../plugins/local_directory_project/packages/frontend/test/desktop/prepared_local_directory_project_test.dart).

`AdeleRuntime.close` stops new lifecycle work and joins in-flight Project opens and
database closure with backend teardown. Starting teardown allows normal connection
revocation to settle pending remote opens. The application owns Task establishment
and Run draining, with a separate bound on accepted exit; runtime close itself is
not general cancellation. Closing rejects late Project publication without
replacing a provider or serializing its binding.

### Task Browser

After opening a Project, the window presents
[`TaskBrowserPresentationHost`](lib/ui/task_browser/task_browser_presentation_host.dart)
with no automatic Task selection, including when restored Tasks exist. The host
uses the public `TaskBrowserResolver`: missing or ambiguous contributions display
unavailability, not a native Task form. It retains the exact factory result across
unrelated rebuilds and does not repeatedly retry a failed factory. Prepared hosting
uses [`PreparedTaskBrowserHost`](lib/frontend/prepared_task_browser_host.dart)
without a strategy or owning-backend dependency.

[`WindowTaskBrowserSource`](lib/frontend/window_task_browser_source.dart) projects
the runtime's canonical live graph through the app-owned `TaskBrowserSource` and
[`TaskBrowserBridge`](lib/frontend/task_browser_bridge.dart). It does not query SQL
or maintain a second Task/Session store. `tasksFor` and immutable `sessionsForTask`
queries supply Task rows, Session counts, and the selected Task's Sessions;
Environment details expose identity/provider only. Canonical Sessions remain
visible and openable when execution or frontend support is absent. The public
[UI README](../packages/ui/README.md#task-browser-snapshot)
owns the snapshot/action shape and safe asynchronous result contract.

Read-only execution status comes from window-owned `SessionExecutionOwners`,
without creating controllers during enumeration or querying tool transcripts.
Task rows aggregate preparing/running/approval/terminal Session counts; Session
rows separate `canOpen`, `executionAvailable`, and retained `executionStatus`.
Status invalidations are coalesced and exclude ordinary evidence-only updates.

The source validates current Project/Task membership and the exact browser
registration. Opaque creation choices retain exact uniquely resolved orchestration
strategy bindings, with optional contributed `displayName` and strategy-ID fallback.
They require no frontend or dummy UI registration; submission revalidates them
rather than resolving a replacement for a stale handle. Overlapping actions are
rejected. Task establishment still uses lifecycle; browser retirement cannot undo
publication, but rejects late selection/navigation. Leaving the browser revokes its presentation-local source,
subscriptions, and choices.

New and retained Sessions enter the same `AdeleApplication._activateSession` path
for canonical membership checks and Inspection/console context. Navigation passively
reuses a retained controller when present; an opted-in pane's service capture can
request one through the existing core owner collection. Opening an existing Session
preserves its identity and Environment association; browsing/opening does not
materialize an Environment or start a Run. Missing model configuration, strategy
backend, frontend, or Main Content contributions does not prevent opening that
canonical Session. The [normal product workbench interaction](../docs/development/testing.md#focused-normal-product-workbench-checks)
checks that distinction through the stock Browser after a fresh runtime reopens
the Project, including the independent editor and empty-workspace variants.

The stock [Task Browser](../plugins/task_browser/README.md) owns local title search,
responsive list/detail presentation, and the inline new-Task Card required by the
pinned evaluator. Its local README owns richer-UX limitations and plugin identities;
the app owns neither a duplicate browser implementation nor those UI choices.
Browser selection, search, and navigation do not add persisted product fields.

<a id="b2-task-and-primary-environment"></a>
### Task and primary Environment

The browser submits a title through the host bridge. The application
trims/rejects blank input, guards pending submission, and calls
`ProductLifecycleCoordinator.createTask` without a Git-specific provider selection.
Provider resolution belongs to lifecycle and the capability registry; the selected
provider owns source suitability and establishment.

For durable Projects, establishment success is followed by one SQLite transaction
that inserts the Task and finalized primary Environment. Only a successful commit
publishes them in the live store and retains their materialization. Provisional
null provider state is never persisted, and database failure never falls back to
volatile publication. External resources created by successful establishment cannot
yet be generically rolled back if the subsequent database commit fails.
Development/fixture Projects created by `createProject` remain in memory only.

The browser presents canonical Environment/provider identities, without decoding
opaque provider state or restoring a binding just to render details. An Environment
record is not a promise of live provider readiness.
Successful publication survives later provider retirement even when its retained
materialization becomes unavailable. See [lifecycle source](lib/core/product_lifecycle.dart),
[lifecycle tests](test/core/product_lifecycle_test.dart), [host establishment and publication tests](test/task_creation_test.dart),
the stock Browser's [hosted search, form and narrow layout tests](../plugins/task_browser/packages/frontend/test/desktop/prepared_task_browser_creation_test.dart),
and the [Environment](../packages/environment/README.md) / [Git provider](../plugins/git/README.md) owners.

Reopening loads Tasks, Environment semantic records, and opaque provider-state
snapshots without materializing them. Explicit materialization resolves the recorded
provider through a fresh binding and invokes restore. Refreshed provider state is
committed before in-memory replacement and final binding-readiness validation; a
subsequently stale binding does not roll the committed snapshot back. The stock Git
provider can restore its existing checkout after moving the complete Project,
including `.git`, `.adele/data.db`, and `.adele/worktrees`.
If a refresh commit fails after provider restore bound live state, the old core
snapshot remains; recovery may require a fresh provider generation rather than a
same-generation retry. There is no generic release/rollback contract.
The browser can select restored Tasks without materializing their Environments;
new Task creation still requires available Environment support. Reopening a
Project does not automatically select a Task or resume work.
The [durable Task lifecycle tests](test/core/durable_task_environment_lifecycle_test.dart)
cover host records and materialization. The [host publication tests](test/core/durable_task_git_integration_test.dart)
check SQL failures and retired establishment results after Git has created a worktree.
The [Local Directory + Git interaction](plugin_interactions_test/project/durable_project_git_interaction_test.dart)
owns fresh-runtime restart and whole-Project move coverage. For stock Git comparison
failures and commands for each suite, see [focused durable Git Task checks](../docs/development/testing.md#focused-durable-git-task-checks).

### Session lifecycle

Host Session creation is strategy-neutral: its options come from executable
`orchestrationStrategyContributions`, not a compiled Chat choice or renderer.
The browser submits an opaque host-issued exact strategy choice;
lifecycle validates the semantic strategy and same-Task Environment relationship
before ID allocation, revalidates the exact strategy, and checks identity conflicts.
For a durable Project, Session and authority commit in one SQL transaction before
live publication. Failure publishes neither; volatile `createProject` fixtures
remain explicit rather than becoming a database-failure fallback.

Session navigation selects a canonical identity, not a renderer. Missing,
ambiguous, retired, or failed presentation does not redefine it or prevent opening
its workspace. Model availability is not a Session-creation requirement. Execution
and owning-backend affinity are validated separately when contributed panes request
services, as described [below](#grouped-main-content).

Reopen restores semantic Session/Environment associations, not presentations, live
facets, or executable bindings. Missing strategy resolution leaves execution
unavailable while the restored identity remains openable. See
[durable Session lifecycle tests](test/core/durable_session_lifecycle_test.dart).

The window presents one Session at a time, with independently active Sessions
retained by [`SessionExecutionOwners`](lib/ui/execution/session_execution_owners.dart)
outside the pure-Dart runtime graph. Its Task breadcrumb returns to the browser
with that Task selected; its Project breadcrumb clears the Task selection.
Both use `AdeleApplication._showBrowser`, which blocks input and awaits
`ApplicationFrontendBootstrap.prepareToDeactivate`, which delegates to the actual
contributed panes in `PreparedMainContentHost`, backed by the public asynchronous
[presentation lifecycle hook](../packages/ui/README.md#interpreted-bridges).
The host aggregates per-pane hooks for actual departure, not one selected renderer.
Failed draft saves or in-flight message acceptance retain live panes for retry,
but preparation, inference, tools, approvals, and history settlement do not block
navigation for the duration of a Run.

After acceptance, the app unbinds/revokes exact presentation actions, detaches
selected-view listeners and Main Content groups, and clears Inspection/console
context. Changing the presented Session does not close its execution. Reentry
reuses the same owner and live Run with a fresh presentation binding; cached native approval callbacks
and interpreted handles remain inert even when that Session is opened again.
Only the selected owner updates workbench UI; background work never selects a
Session or replaces Inspection. Owners remain until shutdown, while settled
backend executions are released through the existing terminal path.
`PreparedSessionServices` checks a retained controller's exact captured strategy
against a requesting pane's owning-backend affinity. A compatible frontend
remount does not replace execution; unavailable or retired backends remain
unavailable rather than migrating work. This is navigation settlement, not Run
cancellation, restart recovery, or a promise to flush on arbitrary widget disposal.
Explicit retained-contribution exit preflight is separate, as described
[below](#source-editor-hosting). Follow
[product semantics](../docs/architecture/product-model.md#session),
[orchestration](../packages/orchestration/README.md), and [Chat](../plugins/chat_strategy/README.md)
for the respective owners.

### Window Session Context

[`WindowSessionContextHost`](lib/core/window_session_context.dart) is the
Flutter-free publisher owned by `AdeleApplication`, not by its runtime. Application
selection reads use this sole source; there is no independently mutable selected
Session field. `_activateSession` validates canonical membership and commits the
new selection after preparing window state. `_showBrowser` keeps it during
deactivation preflight, revokes presentation after acceptance, then commits null.
The synchronous observers call `ConsoleController.setSession` and
`WindowInspection.presentSession`; `MainContentHost` receives the same canonical
Session at build, retaining its existing workbench and attachment guards.

The window supplies its read-only facade directly to normal prepared frontend
hosting; there is no external native attachment or caller-owned Navigator seam.
Shutdown closes the source and fences frontend operations synchronously before
awaiting window cleanup. Forced Flutter disposal initiates cleanup without awaiting
it. Accepted exit freezes the already-built presentation tree behind its existing
retention gate, not a second selected-Session value. Retained inert exit views cannot
keep context access alive. Public
snapshot/observer API belongs to [core extensions](../packages/core_extensions/README.md#window-session-context);
cross-system invariants and deferred transport belong to the
[canonical architecture](../docs/architecture/plugin-system.md#window-session-context).

### Grouped Main Content

[`MainContentHost`](lib/ui/main_content/main_content_host.dart) and
[`MainContentController`](lib/ui/main_content/main_content_controller.dart) own the
current-Session collection and common pane chrome. They consume the public
[`adele_ui` contract](../packages/ui/README.md#grouped-main-content), preserving
[exact registration/group lifetimes](../docs/architecture/plugin-system.md#grouped-main-content).
Every pane belongs to a real registration. There is no injected strategy renderer
or reserved order-100 slot. Stock Chat directly registers an ordinary Main Content
contribution; its initializer decides applicability. Zero panes display
`No Main Content is available for this Session.` without phantom widths or a
fallback strategy pane. Pane changes do not replace another pane's captured
binding, backend, or deactivation hook.
`AdeleShell.sessionPresented` selects Session versus Browser layout independently
of whether strategy content is available.

Each pane supplies its captured attachment to the [Session accessory host](lib/ui/main_content/session_accessory_host.dart),
but only an explicitly placed widget mounts a location. For an installed pane,
`PreparedSessionServices.bind` validates the exact owning strategy before enabling
placement. The accessory runtime is created separately by the frontend activation
that registered it, not by the placing pane. See the [public API and manifest example](../packages/ui/README.md#session-accessories).

The same live groups supply optional actions to common chrome, including when
there are no panes. Each explicit opening creates a fresh, bounded input dialog
over that attachment's access; departure/retirement closes it. The host renders
contributed labels and widgets rather than special-casing Source or creating a
dummy editor pane to expose Open.

The window-local `MainContentActionCoordinator`, defined alongside the host, is
shared by `AdeleApplication` and `PreparedMainContentHost`. It exposes only current
host presence and exact action admission, not Session objects or arbitrary widget
presentation. `MainContentController` matches both registration identity and the
actual `MainContentAction` object after attachment succeeds. Command and button
open through the same host input method, including local factory-failure text
(`Main Content input is unavailable.`), action-label chrome, and exact-route
dismissal. Invocation finishes when the dialog opens, not when the user closes it.
The Command is hidden when no current Session host exists or its target is retired;
an unavailable/unfinished attachment or occupied input route disables it. Availability
does not reconcile, run eval, or acquire providers. Returning to a Session uses a
fresh current attachment of the same captured contribution, never its replacement.

The controller sorts whole groups by ascending integer order, then lexical
ExtensionId, preserving each group's contiguous local sequence. It flattens their
panes before the widget calculates widths. Every pane, not every group, receives
an equal share with a 320-logical-pixel minimum. Simple padding and dividers frame a bounded horizontal
scroller; overflow keeps panes mounted rather than turning them into hidden tabs.
Editors receive bounded height; plugins choose their own vertical content layout.
Chat chooses `SingleChildScrollView` with local padding. The pinned evaluator
lacks that constructor, so [`ScrollViewBridge`](lib/frontend/scroll_view_bridge.dart)
supplies only its vertical child/padding form at the application bridge boundary;
it adds no product authority and does not implement Chat layout in native code.
Reveal/focus targets only the Main Content scroll position, not Inspection or
console scrolling. Those surfaces remain outside the pane row. Focus and width
changes are not Session navigation. Title/order updates preserve pane identity;
factories, including failures, are not retried on unrelated rebuilds. Manual
resizing, hide/maximize controls, and docking are not implemented by this host.

[`PreparedMainContentHost`](lib/frontend/prepared_main_content_host.dart) registers
through `ApplicationFrontendBootstrap` using the normal catalog and registry.
It invokes `initialize` in a short-lived operation runtime, then uses a fresh
`PreparedFrontend` presentation runtime per pane. The app-native
[`MainContentBridge`](lib/frontend/main_content_bridge.dart) limits collection
operations to that exact attachment and originating pane lifetime; it is not a
global pane/editor lookup. Its captured identity context comes from the canonical
Session and the store's `SessionEnvironmentAuthority`, independently of descriptor
grants and without resolving or materializing a provider. The
[public bridge map](../packages/ui/README.md#interpreted-bridges) owns context,
arguments, and pane-ID shapes. The initializer receives no execution, backend, or
file access and can choose no panes without acquiring services.
Initialization retains no evaluator; later collection updates come from pane
runtimes or declared finite operations followed by fresh reconciliation, with no
autonomous updater after all views depart.

The optional `createBinding` factory returns `PreparedMainContentPaneBinding`
with a native bridge factory, optional readiness Future, focus callback, and
release callback. It captures native resources once per admitted pane; the host
observes readiness failure and waits before creating that pane's EVC presentation.
Retirement cannot retarget the captured owner. Native resources remain private;
the generic host knows no stock editor kind or plugin implementation.

[`PreparedSessionServices`](lib/frontend/prepared_session_services.dart) extracts
existing generic execution/backend service binding, not a new privileged UI role.
Its separate `sessionFeedback` opt-in binds
[`SessionFeedbackPresentationSource`](lib/frontend/session_feedback_source.dart)
and [`SessionFeedbackBridge`](lib/frontend/session_feedback_bridge.dart) only to a
mounted interactive pane. The source uses canonical feedback decoding and
`CapturedSessionFeedbackTarget`, never a concrete Diff or Chat contract. Finite
admission records survive pane remount; fresh reconciliation does not redirect an
older request. A normal lazy execution owner schedules the exact accepted occurrence
through ordinary model/tool/policy composition, independently of Chat presentation.
`ApplicationFrontendBootstrap` passes it to prepared Main Content hosting. Only
explicit descriptor requests acquire these services, and only for an actual pane.
The binder validates exact contribution registration and metadata, canonical
Session identity, and any retained controller's captured strategy. Requested backend
access must belong to the exact prepared installation; owning-backend affinity
additionally checks actual strategy registration origin. Missing required services or a mismatched
origin fail that pane locally; semantic IDs cannot select a replacement. Service
defaults and metadata belong to the [catalog](../packages/plugin_runtime/README.md#prepared-catalog).

`optionalBackendServices` uses the existing `OwningBackendBridge` without gating
pane or execution readiness. The binder captures the exact installation's ready
backend and default context once (or the validated strategy context when affinity
already requires it). Missing/failed backends, including a missing native binder,
provide an inert bridge; missing services and operation failures safely settle as
`[false, null]`, not a substitute route or native diagnostic. Success remains
`[true, value]`. A successful semantic read, not metadata or backend readiness,
establishes usable service state. Captured absence and retired generations never
retarget. Presentation/backend retirement fences new calls and late publication
without rolling back already-admitted backend effects. Focused coverage belongs to
[`prepared_session_services_test.dart`](test/prepared_session_services_test.dart).

Navigation only looks up an existing execution owner. An explicit execution-service
request reaches `SessionExecutionOwners.getOrCreate` after affinity capture:
owning-backend affinity supplies an exact pin, while independent presentation does
not acquire a universal navigation-time pin. An owning view can also share a
compatible existing unpinned owner: its captured expectation is checked against
core's normally resolved strategy before allocating each Run, without replacing
or repinning that owner. Active captured work still cannot migrate to a replacement
registration, regardless of which contribution mounted first.

Core `SessionExecutionOwners` retains controllers independently of frontend
lifetimes. `buildSessionExecutionStatus()` exposes the existing native
`RunExecutionStatus` through the public execution bridge, letting the plugin choose
placement without taking over policy or approval decisions. Pane retirement
revokes callbacks and observation, not the Run. The generic lifecycle bridge is
attached per contributed pane; `prepareToDeactivate` aggregates hooks before
departure and `unbind` revokes them afterward. Input/approval actions are disabled
during settlement without revoking services needed to finish a draft write.
Settlement failure leaves the current workspace intact for repair and retry.
After settlement accepts departure, teardown attempts every pane and native
release, preserving the first error and stack. A cleanup failure still completes
navigation to Task Browser, shows a cleanup warning, and reports the diagnostic
through `FlutterError.reportError`; it does not imply that the revoked workspace
can be retried in place. Returning deliberately creates fresh presentation access
without replacing or cancelling the core-owned Run.
New presentations admitted during settlement require a fresh departure attempt.
After all exit confirmations accept, orderly exit establishes its admission fence
and deadline before freezing service display and revoking collection authority,
keeping inert status/activity visible behind an explicit exit indicator.

The development-only [`main_content_fixture.dart`](tool/main_content_fixture.dart)
supplies independent in-memory native editors to the interpreted
[`main_content_frontend.dart`](test/fixtures/main_content_frontend.dart), which
owns collection actions. Its simple owner-release-on-departure policy is only a
synthetic fixture lifetime, not a rule that Session navigation closes domain
Documents. Stock Source retention uses the separate hosting path below; broader
Document/view UX remains
[product direction](../docs/product/development-workflow/README.md#39-document-versus-editor-view).
Compilation stays in
[`main_content_frontend_compiler.dart`](tool/main_content_frontend_compiler.dart),
outside production startup. See [focused host checks](../docs/development/testing.md#focused-main-content-checks),
the [workbench interaction](plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
for stock Chat draft and Run continuity across pane changes and failed cleanup,
and the [normal-workspace manual route](../docs/development/testing.md#manual-grouped-workspace).

### Source Editor hosting

Stock [Source Editor](../plugins/source_editor/README.md) is a normally prepared
frontend-only package, not app-linked file policy. It uses ordinary Main Content
actions/panes and the public `DisplaySourceFile` resolver; bootstrap registers the
display adapter from the descriptor's declared operation. No Source backend, Chat
presentation, model configuration, or Run is required to open/edit/save a file in
an existing canonical Session.

Source owns the folding declaration and reads its resolved Boolean during the
finite `displaySource` operation, before editor construction. The generic
contribution bridge carries only an `enableFolding` construction option to the
retained native owner; application code does not select a Source setting ID.
Reopening or remounting an existing document preserves its controller, text, undo,
and original folding option. Folding availability is configuration; individual
folded ranges remain view interaction state. Live updates are not implemented:
CodeForge 10.14.0's flag setter does not perform all constructor-time callback and
fold-layout transitions, so existing documents are not recreated to apply changes.

The stock `Open Source...` Command and retained Main Content button present the
same `openSourceInput()` form. Opening it performs no Environment read. Only path
submission invokes the existing `display` operation, with its captured Session
Environment and normal Source document/native-editor flow; later operation errors
stay in that input UI rather than becoming Command failures.

[`ContributionBridge`](lib/frontend/contribution_bridge.dart) and
`RetainedContribution` retain copied primitive plugin data and `NativeCodeEditor`
owners per exact contribution generation, independently of attachments. Navigation
revokes view handles and clears transient attachment references, not native
text/undo or records. No evaluator/widget/access object is retained as document
state. Returning to the same Environment, including through another Session, lets
the plugin project its documents in retained order; other Environments stay hidden.
Explicit document release, frontend retirement, and final host close dispose owners.
There is no durable document/workbench restoration or cursor/viewport guarantee.

[`CapturedEnvironmentTextFiles`](lib/frontend/environment_text_files.dart)
synchronously captures canonical Session authority and memoizes lazy materialization
per capture, including failure. `PreparedMainContentHost` creates a fresh capture
for each admitted finite operation with file permission and Session context, not
an Environment- or contribution-lifetime cache. `EnvironmentRuntime` may reuse a
valid materialization; failed or stale captures never retry or migrate within the
same operation. See the
[frontend grant](../docs/architecture/contracts-and-capabilities.md#frontend-behavioral-operations)
for later explicit-operation recovery and unchanged conditional-write semantics.

Separate [`EnvironmentAccessDeclarations` / `EnvironmentAccessBridge`](lib/frontend/environment_access_bridge.dart)
implement only the public read/replace API and structured failure mapping. Views,
initializers, and operations without file permission or context receive no file
grant. `ContributionBridge` handles retained data/resources, copied arguments,
finite-operation dispatch, and generic native two-choice confirmation; the plugin
supplies all confirmation text and owns discard policy. Follow Source's
[ownership map](../plugins/source_editor/README.md#ownership) for deduplication,
provider revisions, snapshot Save, and Close/conflict policy, not a parallel host
file model. The stock provider reads/replaces complete UTF-8 files up to one MiB,
failing rather than exposing truncated editable text.

`AdeleApplication`'s `onExitRequested` awaits
`ApplicationFrontendBootstrap.prepareToExit` before retaining inert display or
starting irreversible close. `PreparedMainContentHost` fences new finite-operation
admission, drains admitted work, then invokes every declared exit hook with no
Session context or Environment grant, including hidden collections while Task
Browser is shown; no current Environment is fabricated from browser selection.
`AdeleApplication.exitPreflightThreshold` supplies the host's `waitingThreshold`
(normally five seconds) for cumulative nonhuman preflight time. Native confirmation
pauses this clock. `ExitPreflightIssue` distinguishes prolonged checks from
unavailable advice; explicit plugin refusal cancels rather than invoking recovery.
The application supplies `confirmIncomplete` with only Keep Working / Exit Anyway
and an incomplete-data/effects warning, followed by the existing `confirmActiveWork`
over canonical Session execution and terminal owners, independently of presentation.
The [preflight architecture](../docs/architecture/plugin-system.md#main-content-exit-preflight)
owns the recovery, human-wait, and retained-owner invariants.

`PreparedFrontend.invoke` revokes an abandoned check's operation bridges and closes
its wait before recovery is shown. `ContributionBridge` forwards an app-private
`Future<void> invalidated` alongside each native confirmation request; public plugin
confirmation contracts are unchanged. Late check access to retained data/native
resources is fenced without retiring its generation, disposing documents, or
rolling back admitted effects. Exit advice does not refresh panes. Ordinary admitted
Save/Close operations retain their existing semantics; their later human decisions
wait behind recovery/final confirmation and resume on cancellation. The reversible
application gate stays closed until those exit decisions settle, then cancellation
restores normal interaction without reviving abandoned checks.

Acceptance does not dispose early while another contribution or the active-work
confirmation can still reject. Only final acceptance starts the existing total
five-second cleanup budget, exposed as `AdeleApplication.exitTimeout` for
deterministic tests. The
[execution architecture](../docs/architecture/execution-model.md#accepted-application-exit)
defines cooperative ordering, forced cutoff, and uncertainty. Neither asynchronous
bound covers synchronous application-isolate blocking. Forced disposal is not this
cancellable preflight. There is no Project-switch feature.
Forced OS termination, crashes, hot plugin replacement with unsaved state, and
cross-window/restart recovery are not protected by this current-window lifetime.
See [focused Source checks](../docs/development/testing.md#focused-source-checks)
and the [disposable-worktree manual workflow](../docs/development/testing.md#manual-source-workflow).

### Plugin storage hosting

[`project_storage_host.dart`](lib/core/project_storage_host.dart) implements the
public `ProjectStorageService`. `ProjectStorageHost` uses
`ProductLifecycleCoordinator.databaseForSession` or `databaseForEnvironment` to
route through the published identity's Task and currently open Project, sharing
the same backing selector. The Environment route needs no Session or live provider.
It revalidates the captured infrastructure context
at service entry, including after generated-dispatcher queueing. Missing/closed
storage throws; only an explicitly volatile published Session reports non-durable.

`ProjectDatabase` executes bounded queries, owner-schema initialization, and atomic
statement batches on its existing connection. The app knows no Chat schema or
history algorithm. The service exposes neither arbitrary owners/paths nor raw
SQLite handles, but does not enforce SQL table-prefix or row isolation. Follow
[the canonical storage boundary](../docs/architecture/contracts-and-capabilities.md#session-scoped-relational-storage)
for value limits and security qualifications, and
[storage-host tests](test/core/project_storage_host_test.dart) for local checks.

### Normal Chat interaction

With its prepared contributions available, Chat is the current stock Session.
The Chat backend owns conversation state/history, Draft Request, Session instructions,
and strategy sequencing; its interpreted frontend owns history/composer
presentation and activity grouping.
The app owns generic scheduling, Run hosting, provider/tool/context composition,
execution status, policy, and approvals, not a second Chat implementation. Chat's
contributed pane places the native status controls through the public bridge;
the application does not wrap Chat in a privileged strategy surface.

The backend lazily loads initialized durable Chat history/instructions/draft
through the shared storage service; Project opening does not hydrate Chat. The host
Run can already be completed when plugin history storage fails; the
[terminal retention rules](../docs/architecture/execution-model.md#terminal-run-retention)
preserve that outcome while surfacing the error. Generation-local
cache, durable state, and transport-uncertainty boundaries live in
[plugin persistence](../docs/architecture/plugin-system.md#chat-participation)
and the [Chat README](../plugins/chat_strategy/README.md).

The invocation limit instead comes from [prepared startup settings](#prepared-settings)
and is captured by Chat for each Run. Session snapshots and SQL do not retain it;
`configureSession` updates instructions only. Changing Settings does not alter
active or later Runs in the same application startup, and does not change host
policy or approval behavior.

The Draft Request is a Markdown String. Chat's prepared frontend hydrates the shared
native rich editor only after canonical draft loading and
sequentially saves coalesced edits through its own backend service. Send flushes
the latest safe Markdown snapshot, atomically submits/clears the draft, then
replaces the native owner with a fresh empty undo boundary and schedules a Run.
Scheduling retry reuses the accepted entry without duplicating history. Save or
submission failure preserves the rich document and undo; refreshing history cannot
erase newer edits. Unsafe serialization or pending composition refuses saving,
submission, and ordinary departure. Unsupported imported Markdown stays unchanged
and read-only, with unchanged submission available. None of these semantics requires
app-owned Chat storage or codecs, and native editability grants no Run authority.

`SessionExecutionController` resolves the currently selected provider binding and
builds a Session-authorized tool catalog for each new Run. Continuations reuse
that provider and catalog; each inference snapshots tools. The controller passes
the retained strategy selection to `createSessionOrchestrationRun`, which captures
Run-scoped instruction material before strategy materialization. See
[inference preparation](../docs/architecture/execution-model.md#inference-preparation)
for composition with fresh per-inference context.

`SessionExecutionController` supplies the app-private
[`ToolAuthorizationPolicyComposer`](lib/core/tool_authorization_policy_composer.dart)
to the existing host/kernel policy gate. It composes only the public orchestration
contributions registered for that request. `ApplicationPluginBootstrap` derives
`expectedToolAuthorizationPolicies` from the discovered installations and their
[startup settings](#prepared-settings), not from successful backend starts.
`captureExpectedToolAuthorizationPolicies` checks readiness and exact registration
ownership and retains those origins for revalidation at composition completion.
An unresolved startup snapshot or an unavailable expected contribution fails
authorization; neither is a valid empty catalog. Precedence, failure, and capture
lifetimes belong to
[authorization composition](../docs/architecture/execution-model.md#authorization-composition).

[`RemoteToolAuthorizationPolicyAdapter`](lib/core/remote_tool_authorization_host.dart)
adapts ordinary AOT advertisements through `createRemoteExtensionAdapters()` using
the public [authorization transport](../packages/orchestration/README.md#tool-authorization).
Normal preparation includes the default-enabled [Conservative policy](../plugins/conservative_tool_policy/README.md#global-setting).
It uses the same bootstrap and adapter as any installed backend; the app has no
stock policy import, decision table, or fallback. If a backend advertises its own
explicitly disabled policy, bootstrap rejects that backend's activation before
registration; the disabled policy does not become an expectation.

The [desktop integration suite](test/core/conservative_tool_policy_integration_test.dart)
owns expected-participation failures, composition with independent policies,
and revalidation when a captured registration retires. For the stock
decision table or the outcome Chat sends to its model after a tool decision, use
the [Policy backend and Chat interaction checks](../docs/development/testing.md#focused-tool-authorization-checks).

An Ask decision creates a host-owned exact-invocation approval interruption.
Common host UI offers `Allow once` / `Deny`, rejects stale/duplicate
decisions, and applies display-safety checks without changing executed arguments.
Approval neither overrides domain preconditions nor supplies an OS sandbox.

Close blocks new owner creation, starts, and decisions and initiates closure of
all retained controllers before awaiting their collective settlement, including
hidden Sessions. Accepted Task establishment and Run advancement drain while
backend/storage services remain available for normal history persistence.
Closing a waiting Run does not resolve its approval, execute the pending
invocation, or invent a terminal record. Cleanup attempts continue after failure;
the memoized close result is stable and UI reports a failure once. This is resource
cleanup, not general cancellation or a bounded total deadline.
A failed execution release fences further starts on that owner rather than
repeatedly accepting work against a failed cleanup future; sibling Sessions remain
independent. Startup failures before a Run actually starts remain presentation
failures, not invented durable terminal records.
This does not restore live Runs/approvals or introduce a Profile system.
The [durable Chat suite](../plugins/chat_strategy/packages/frontend/test/desktop/durable_chat_session_integration_test.dart)
exercises Chat's persistence boundary without a live model. The host's own Run
retention checks remain in [`durable_run_lifecycle_test.dart`](test/core/durable_run_lifecycle_test.dart).
For replay across approvals, read-only interrupted activity after Project reopen,
and shutdown with work in a hidden Session, use the [normal product workbench interaction](../docs/development/testing.md#focused-normal-product-workbench-checks).
It drives the stock Chat frontend, backend and OpenAI provider; the Responses
server is local. Generic application exit and Session lifecycle tests remain in
`adele_desktop`. Navigation while the latest draft save is pending or rejected
belongs to the [Chat frontend suite](../docs/development/testing.md#focused-chat-draft-navigation-checks).

## Model-tool hosting

`SessionModelToolHostContext` in `lib/core/model_tool_host.dart` lazily captures
coherent facets from the canonical Session's selected Environment materialization.
Shell description and shell execution use distinct native wrapper objects over
that same authority. Description is read-only and checks exact binding liveness
through settlement; it does not create a reverse invocation grant.

`RemoteModelToolAdapter` in `lib/core/remote_model_tool_host.dart` captures only
declared dependencies. An exposure declaring `authorizedEnvironmentShellServiceId`
opts into shell discovery; the backend receives the bounded
[`RemoteModelToolMaterialization`](../packages/model_tool/README.md#remote-materialization)
snapshot before returning tool descriptors. Only declared `shell_unavailable`
becomes a null profile. The host retains the actual profile and shell facet in each
materialized binding, not a Session-global/backend-global registry. Normal Run
composition captures a new catalog; continuations retain their original binding.

Only an approved execute stream creates an operation token and a dispatcher for
the descriptor's exact `executionHostServices` subset. Shell services require
uncertain `processExecution` effects, verify the wire expected profile against
the host capture, and forward the captured identity to the selected provider.
No service selects an Environment from payload IDs. Shell-only access grants no
direct process, file, buffered-process, or terminal access. Provider retirement
synchronously revokes the operation and fails/cancels its outer stream through
`RemoteExtensionContext.invokeStream` dependency invalidation, even before or after
a reverse call. Normal stream cancellation/settlement uses the existing reverse
transport cleanup. No host-local interpreter fallback or
automatic stale-profile retry exists. Stock `run_command` keeps direct argv
distinct from an explicitly requested shell command.

[Native model-tool host tests](test/core/model_tool_host_test.dart) cover generic
Session authority, captured facets, process cancellation and shell lifecycle.
Stock activation and effect declarations belong to the individual plugin backend
targets; the [native composition test](plugin_interactions_test/execution/native_model_tool_composition_interaction_test.dart)
checks which stock registrations remain available together. See [focused native
commands](../docs/development/testing.md#focused-native-model-tool-checks). The
[remote host suite](test/core/remote_model_tool_host_test.dart) compiles only the
shared host and a synthetic probe. Its descriptor, invocation, process and shell
cases exercise generated transport, approval and revocation, not stock Command behavior.
The [desktop integration suite](test/core/remote_model_tool_integration_test.dart)
uses stock Search with controlled read facets to check exact Session authority,
retirement and cancellation. Stock Search behavior belongs to its backend target.
The [Command backend suite](../plugins/command_tools/packages/backend/test/remote_command_host_integration_test.dart)
uses the same production adapter with controlled process streams under `dart test`.
Model-facing diagnostic recovery from real Git-backed output instead belongs to
`command_tools_frontend`. Cases that depend on
Command/Git, Filesystem/Search or Search/Git together live in the
[interaction suite](plugin_interactions_test/execution/remote_model_tool_interaction_test.dart),
outside `app/test/`. See [focused commands and prerequisites](../docs/development/testing.md#focused-remote-model-tool-checks).

## Orchestration hosting

`createSessionOrchestrationRun` looks up the canonical Session, resolves its stored
strategy or validates a supplied exact selection in the lifecycle's registry,
then materializes it against `KernelOrchestrationHost`. The returned
`SessionOrchestrationRun` owns advancement, terminal record/activity retention through
`ProductLifecycleCoordinator.retainTerminalRun`, and execution cleanup. The
[product model](../docs/architecture/product-model.md#terminal-run-history) defines
the stored record; the [execution model](../docs/architecture/execution-model.md#terminal-run-retention)
defines finalization, failure precedence, and the one-attempt boundary.
Retention supplies the explicit public snapshot and commits it with the record in
one SQL transaction before in-memory publication; the kernel journal is not a
storage format. The core host checkpoints public semantic observations through
`ProductLifecycleCoordinator.checkpointRunActivity`, synchronously before further
advancement, including tool execution-start before dispatch. The private database
inserts new normalized rows and updates settlement/cursor fields rather than
replacing accumulated history. Required checkpoint failure fences that Run without
inventing a terminal outcome; the controller reports the error, not a UI-owned
Run transition. The existing forced-exit fence prevents late writes.

Lifecycle's `runActivity` and `runActivitiesForSession` remain terminal-only.
`recoveredRun` and `recoveredRunsForSession` expose immutable application-owned
`RecoveredRunEvidence` on fresh Project opening. Each carries the canonical Session,
original activity, optional terminal record, and `terminal` or `interrupted`
retention status. The last observed activity state stays unchanged; historical
waiting does not restore an approval or an active Session claim. No provider,
strategy, Environment, or Run identity is created by this read-only restoration.
`KernelOrchestrationHost.readHistoricalRun` admits eligible same-Session restored
interrupted evidence through the existing bounded public historical transport.
Stock Chat consumes that read-only projection as model context, without replay or
continuation authority. User-facing activity instead reads the application-owned
recovered evidence through `SessionExecutionController`; it does not invoke the
strategy's historical-read operation to reconstruct a UI.
The [execution evidence contract](../docs/architecture/execution-model.md#terminal-execution-history)
owns acknowledgement, partial validation, terminal sealing, and recovery limits.

| Application adapter | Local responsibility |
| --- | --- |
| `KernelOrchestrationHost` | Adapt public strategy operations to internal Run/model/tool/policy mechanics and retain exact proposal/approval provenance. |
| `ModelProviderCapabilityAdapter` | Lower provider-neutral requests and adapt generated provider transport; retain opaque native evidence without provider-specific parsing. |
| `buildModelToolCatalogForSession`, `SessionModelToolHostContext` | Compose contributed tools and lazily capture coherent facets from lifecycle-owned Session Environment authority. |
| `SessionInferenceContextSourceContext` | Supply a fresh per-inference context with read-only Environment access to the public context composer. |
| Remote strategy/tool/context adapters | Adapt advertised extension points and operation-scoped host services, without stock-plugin dispatch. |
| `SessionOrchestrationRun.close`, `closeResources` | Drain owned work and release resources; do not resolve abandoned approvals or undo external effects. |

Binding validation is boundary-specific, not an eager retirement-to-failure signal.
Native and remote paths are not fully symmetric: the native Run wrapper does not
itself enforce the remote settle-or-wait check, and native Environment read facets
do not universally postvalidate after awaiting a read. Do not infer those stronger
guarantees from remote-adapter coverage. The
[authority/host tests](../docs/development/testing.md#application-validation-map)
capture the current boundaries; this map does not redefine them.

[`orchestration_host_test.dart`](test/core/orchestration_host_test.dart) stays in
`adele_desktop` for host-owned authority, Run occupancy, checkpoints and evidence.
For the order in which Chat sends model input or processes proposals across an
approval, use the [hosted Chat sequencing checks](../docs/development/testing.md#focused-hosted-chat-sequencing-checks).
They use the same desktop Run mediation in process but belong to `chat_strategy_backend`.

The [remote inference-context suite](test/core/remote_inference_context_integration_test.dart)
uses stock AGENTS.md and a separate Run-bound probe to test host capture lifetimes,
Session-scoped read authority and retirement. The probe is not Agent Configuration.
The stock source's own advertisement, root-file material and failure behavior
are tested in `agents_md_backend` through the same production adapter. See
[focused inference-context checks](../docs/development/testing.md#focused-inference-context-checks)
for both commands and the separate multi-plugin Run scenarios.

Public semantics belong to [orchestration](../packages/orchestration/README.md),
[execution architecture](../docs/architecture/execution-model.md), and
[contracts/authority](../docs/architecture/contracts-and-capabilities.md).
Internal mechanics belong to [agent kernel](../packages/agent_kernel/README.md),
not plugin APIs. Primary application paths are in the source map below.

## Session Content Inspection

`InspectionTarget` retains only Session identity. `ActivityInspectionTarget`
adds the existing Run/model fields for group and model-output targets;
`SessionContentInspectionTarget` instead retains a validated semantic kind and
occurrence reference. The same `WindowInspection`, `InspectionCard`,
`InspectionStackHost`, and `InspectionHost` compose both paths and common chrome.
No production plugin schema or durable content store belongs to these hosts.

`PreparedMainContentHost` grants `inspectSessionContent` only to opted-in mounted
panes. Admission checks exact attachment/pane liveness and canonical store identity;
`AdeleApplication` additionally validates its current Session and window interaction
state. This path never obtains a `SessionExecutionController` or a Run. Temporary
navigation/exit preflight blocks admission without permanently retiring a pane if
departure is canceled. Committed departure clears cards through the existing
`WindowSessionContext` observer.

`SelectedSessionContentInspection` retains the exact public presenter binding and
fixed context for one opening. `SessionContentInspectionHost` contains asynchronous
factory failures and rejects late completion without rediscovery or retry.
The factory result belongs to the card, so remounting the stack cannot recapture
a backend or retry a failed factory. Accepted shutdown retires contexts and opening
access immediately while retaining inert card identity for the closing display.
`ApplicationFrontendBootstrap` adapts the prepared descriptor to the existing EVC
host and captures optional exact-installation backend access once per card.
`SessionContentInspectionBridge` freezes primitive context facts and synchronously
revokes reads, backend observation, and late interpreted entrypoint publication
when its context or presenter retires. The compact native header retains only
bounded semantic identity; all domain-specific rendering stays contributed.

The test-only independent compiled producer/renderer lives in
`test/session_content_inspection_frontend_eval_test.dart`; optional real AOT
retrieval is exercised by `test/session_content_inspection_backend_test.dart`.
Public API/ABI details belong to [UI](../packages/ui/README.md#session-content-inspection)
and the [prepared catalog](../packages/plugin_runtime/README.md#prepared-catalog).
The [architecture](../docs/architecture/plugin-system.md#session-content-inspection)
defines ownership and retirement. Stock Chat's compact review occurrence and
compiled feedback renderer consume this hosting through their own generated
retrieval-only service; no Chat schema or native fallback belongs to the generic
host. See the [Chat frontend](../plugins/chat_strategy/packages/frontend/README.md).

## Activity Inspection

`RunActivityProjection` exposes read-only public execution snapshots. The execution
controller observes live activity and can read terminal and recovered interrupted
snapshots from lifecycle; it is neither the durable store nor the owner of canonical
Chat history.
Durable retention and restore use the separate
[execution-history boundary](../docs/architecture/execution-model.md#terminal-execution-history).
The full read model retains opaque native historical evidence, while frontend
bridges expose narrower safe presentation data, never future continuation input.

The generic `openSessionRunActivity` bridge operation resolves a semantic Run ID
only within the presented Session and returns a fresh opaque read-only handle for
its accepted preparing/live/waiting Run, terminal history, or recovered interrupted
history, or null when unavailable. Restored snapshots use the existing activity
reads, compact presentation, and Inspection
paths, not a separate history renderer. Chat supplies its own durable user-entry
association and fills missing view-local handles; app composition does not query
Chat tables. A historical lookup starts no Run, resolves no approval, and requires
no live model/tool provider, executable strategy, or Environment materialization.
Independent prepared execution-service consumers can attach without resolving a
strategy; declared owning-backend affinity still requires its exact strategy/backend.
Stock Chat needs its backend for canonical Chat entries, independently of model
provider availability. No native Chat fallback is supplied when that backend is absent.

`activityStatusForRun` supplies the read-only `live`, `terminal`, or `interrupted`
classification. The bridge's `status` carries it separately from `state`, which
preserves the last observed Run state. `stateForRun`, current-Run ownership,
`canStart`, and pending approval retain live semantics. Restored waiting/running
evidence never occupies a Run slot or enables a decision. Current activity takes
precedence, terminal recovery is deduplicated by Run identity, and a scheduling
attempt cannot reuse a previously owned or restored Run identity.

`SessionExecutionController.sessionStateRevision` separately signals completed
materialization/association and terminal settlement. Chat compares it across
initial hydration and later reads, so a late user-entry Run association or a
completion during hydration triggers canonical refresh without reloading history
for every evidence packet. Chat alone associates its entries; the host does not
infer a last-message relationship.

Window-owned `WindowInspection` and `InspectionHost` own selection, card stack,
collapse/dismiss state, common chrome, and inspect interaction. Generic compact and
rich hosts resolve contributions by their public semantic identity and retain
exact presenter bindings. Retirement/failure affects the view, not execution;
replacements require fresh resolution. Compact roles can show factual host content
without a custom presenter; this is not a native implementation of plugin behavior.

`ActivityOutputPresentation` constructs the tool source with the exact occurrence's
Session/Run identity and canonical tool snapshot; historical activity follows the
same path. Prepared rich Inspection may declare owning-backend service and console
target allowlists. `ApplicationFrontendBootstrap` captures those exact counterparts
once per view, without strategy affinity or Session execution controls. Compact
presentation receives only facts and never opens output observation or rendering.
Interrupted classification also reaches `WindowInspection`, `InspectionHost`, and
`ActivityOutputPresentation`: unfinished model output remains inspectable by its
original identity/sequence, and missing decisions, execution starts, or outcomes
receive explicit historical/uncertain labels rather than active waiting text.
The ordinary presenters still receive the unchanged read-only tool or safe-native
facts. No approval controls come from these historical sources. Cards and opaque
handles remain presentation-local; frozen exit display retains classification but
not interactive access. Only committed output items are available, not raw model
deltas or reconstructed answers.

Common execution/approval UI implementation and authority remain host-owned;
contributing plugins choose its placement through the public bridge. Plugins
interpret and render tool/provider-specific fields; generic app hosts must not do
so. Follow
[UI](../packages/ui/README.md), [execution activity](../packages/orchestration/README.md#live-run-activity),
[Chat grouping](../plugins/chat_strategy/README.md), and
[Filesystem](../plugins/filesystem_tools/README.md) / [Command](../plugins/command_tools/README.md)
cards rather than duplicating their schemas here.

### Model-native activity presentation

The model adapter carries provider-supplied safe presentation separately from raw
native replay evidence. Generic hosts resolve compact/rich contributions by exact
presentation kind. `ModelNativeActivityBridge` passes safe presentation data into
the interpreted frontend, not raw/encrypted native replay or execution authority.
Missing rich presentation does not erase safe activity or alter live Run-local
replay. Retained terminal native envelopes remain historical evidence, not input
to a later Run.

For OpenAI, [Contract](../plugins/openai/packages/contract/README.md) owns shared
identities/schema, [Backend](../plugins/openai/packages/backend/README.md) owns
classification/projection, and [Frontend](../plugins/openai/packages/frontend/README.md)
owns rendering. The app does not parse OpenAI fields or recover hidden reasoning.

## Dependencies

Production `dependencies` in [`pubspec.yaml`](pubspec.yaml) and imports/exports
under `lib/` contain no package under `plugins/**`, including plugin contracts.
The app may use public ADELE APIs, internal generic host packages, Flutter, and
generic native/host libraries such as `file_selector`, `sqlite3`, and eval runtime libraries.

Plugin-aware tests, source preparation, and evaluation handoffs use development dependencies
outside the normal runtime graph. Source/build tooling is not a normal runtime
dependency. The temporary provider identity/model seam grants no plugin-import
exception. Follow [dependency rules](../docs/architecture/dependency-rules.md);
the [application boundary test](../test/tools/app_plugin_boundary_test.dart) checks
production manifest dependencies and import/export directives.

## Focused validation

From `app/`, an unqualified `flutter test` runs `test/` (`adele_desktop`) but
not [`plugin_interactions_test/`](plugin_interactions_test/). The latter is a
separate maintained target, `adele_plugin_interactions`, in this same package.
For tool Inspection, the [generic Session first-mount test](test/tool_inspection_frontend_eval_test.dart)
belongs to `adele_desktop`; the [mixed Filesystem and Command presenter tests](plugin_interactions_test/inspection/tool_inspection_interaction_test.dart)
belong to `adele_plugin_interactions`. Single-plugin rendering stays in the
respective frontend suites. See [test ownership and commands](../docs/development/testing.md#application-level-test-ownership).

The [development-runtime smoke](tool/development_runtime_smoke/main.dart) is a
separate entrypoint from `lib/main.dart`. Desktop tests cover its private bridges:
Resource Inspector resolution and cancellation with controlled registry channels,
and Workspace Demo failure propagation from an active bridge. The examples own
consumer sequencing and interpreted presentation, respectively. See the
[focused example checks](../docs/development/testing.md#focused-development-example-checks)
or run the [full Linux smoke](../docs/development/testing.md#native-build-and-runtime-smoke)
to exercise fixture build/start/stop.

Agent catalog, Session selection and Run instruction capture are tested in
[`agent_configuration_frontend`](../plugins/agent_configuration/packages/frontend/test/desktop/),
using the app as a test host. Generic record grants and Project storage remain
desktop test responsibilities. The stock Agent and Model Preset selectors
together, and Agent instructions reaching OpenAI through stock Chat, belong to
`adele_plugin_interactions`. See [configuration checks](../docs/development/testing.md#configuration-foundation-checks).

Generic Session Command capture, admission and bridge lifetime belong to
[`prepared_session_command_test.dart`](test/prepared_session_command_test.dart)
and [`command_bridge_test.dart`](test/command_bridge_test.dart). The actual
Evaluator writer, including cancellation on application exit, is tested in
`session_evaluator_frontend`. Task Browser selection and export of other plugins'
retained evidence belong to `adele_plugin_interactions`, as does the separate
Command Output capture suite. See [focused Session Evaluator checks](../docs/development/testing.md#focused-session-evaluator-checks).

The [prepared Diff/Git review suite](plugin_interactions_test/review/prepared_diff_git_integration_test.dart)
runs in `adele_plugin_interactions`, including Open in Source and Diff-to-Chat
feedback. The [stock portable review suite](plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart)
in that target pairs stock Git and Diff over an independent Environment. The
[desktop authority suite](test/prepared_portable_git_integration_test.dart)
uses real Git operations to check host admission, exact grants, and stale clients
or results after retirement, replacement or departure. It uses a synthetic EVC
consumer, not stock Diff. The [Git-hosted service suite](../plugins/git/packages/desktop_tests/test/prepared_portable_git_service_integration_test.dart)
uses the same fixture code in a separate test-only Flutter package for Git index,
snapshot and anchor behavior. That package also owns the [Git anchor store test](../plugins/git/packages/desktop_tests/test/git_task_anchor_store_test.dart):
the app supplies Project storage, but Git owns the schema and enrollment rules.
See [focused Git commands](../docs/development/testing.md#focused-buffered-process-checks).
Diff's behavior without a change source belongs to
`diff_viewer_frontend`; see [focused Diff checks](../docs/development/testing.md#focused-diff-checks).

For durable review feedback, the [Diff/Chat backend interaction](plugin_interactions_test/review/durable_review_feedback_interaction_test.dart)
checks acceptance, scheduling and retained feedback in `adele_plugin_interactions`
without a Git worktree or native editor. Diff draft persistence instead belongs to
`diff_viewer_frontend`; reading feedback before Chat state exists belongs to
`chat_strategy_frontend`. The app supplies the test host without owning either
plugin's schema. Generic Project storage grants and lifecycle remain in
`adele_desktop`. See [focused durable review checks](../docs/development/testing.md#focused-durable-review-checks)
for each suite's path, command and prerequisites.

Application changes should use the repository's
[testing and validation workflow](../docs/development/testing.md), including its
[application validation map](../docs/development/testing.md#application-validation-map)
and dependency-boundary checks. Local starting points include
[`adele_runtime_test.dart`](test/core/adele_runtime_test.dart),
[`product_lifecycle_test.dart`](test/core/product_lifecycle_test.dart),
[`durable_project_lifecycle_test.dart`](test/core/durable_project_lifecycle_test.dart),
[`durable_session_lifecycle_test.dart`](test/core/durable_session_lifecycle_test.dart),
[`durable_run_lifecycle_test.dart`](test/core/durable_run_lifecycle_test.dart),
[`execution_evidence_test.dart`](test/core/execution_evidence_test.dart),
[`project_storage_host_test.dart`](test/core/project_storage_host_test.dart), and
[`orchestration_authority_test.dart`](test/core/orchestration_authority_test.dart).

### Live tests

For agent Runs without a live account, use the [deterministic interaction checks](../docs/development/testing.md#focused-agent-interaction-checks).
The [full-stack live cases](plugin_interactions_test/agent/live/) belong to
`adele_plugin_interactions`, not `adele_desktop`. See the [live test table](../docs/development/testing.md#live-tests)
for gates and prerequisites, including the gate shared with the provider-only
[OpenAI backend suite](../plugins/openai/packages/backend/README.md#validation-scope).

## Current limits

Project identity/source, Tasks, Environment semantic records, and provider-state
snapshots, Sessions, semantic Environment associations, terminal Run records, and
committed partial/final public activity are durable; initialized Chat conversation,
instructions, plain-text Draft Request, and user-entry Run associations are
plugin-owned durable state. Environment materialization remains lazy
and runtime-only.
Active/waiting execution, claims, approval restart, live bindings, and native
continuation are not restored. Unsealed execution evidence is read-only interrupted
history, not a resumable Run. Rich Draft Request documents, conversation forks,
and concurrent editing are unimplemented. The browser supports one open Project
and one presented Session with multiple independently active Sessions, not multiple
active Runs per Session. Global scalar settings and nonsecret configuration records
are implemented, with startup-only scalar delivery to frontends and backends.
Global Settings manages host-only credential associations separately from runtime
delivery. OpenAI's configured API-key providers use that delivery lazily and
support [targeted record apply](#global-settings). Automatic selection/resume,
Profiles, Session provider/model selection, and workbench persistence remain absent.
Current model-provider selection is the source-checkout seam above, not finished
settings.
Intended UX belongs to
[product direction](../docs/product/README.md); future technical work belongs to
[technical direction](../docs/direction/README.md) and
[profiles architecture](../docs/architecture/profiles-and-configuration.md), not a
repository-wide deferred-feature ledger here.

## Source map

| Concern | Primary application anchors |
| --- | --- |
| Entry/window composition | [`lib/main.dart`](lib/main.dart), [`lib/application.dart`](lib/application.dart): `AdeleApplication` |
| Runtime construction | [`lib/core/adele_runtime.dart`](lib/core/adele_runtime.dart): `AdeleRuntime` |
| Native runtime and terminal lifetime | [`lib/terminal/native_adele_runtime.dart`](lib/terminal/native_adele_runtime.dart): `NativeAdeleRuntime` |
| Shared console state/chrome | [`lib/ui/console/console_controller.dart`](lib/ui/console/console_controller.dart), [`lib/ui/console/workbench_console.dart`](lib/ui/console/workbench_console.dart) |
| Prepared console and retained terminal content | [`lib/frontend/prepared_console_host.dart`](lib/frontend/prepared_console_host.dart), [`lib/frontend/environment_terminal_bridge.dart`](lib/frontend/environment_terminal_bridge.dart), [`lib/terminal/terminal_console_content.dart`](lib/terminal/terminal_console_content.dart) |
| Shared Run identity allocation | [`lib/core/run_id_source.dart`](lib/core/run_id_source.dart): `RunIdSource`, `MonotonicRunIdSource`; `AdeleRuntime.runIds` |
| Backend bootstrap | [`lib/core/application_plugin_bootstrap.dart`](lib/core/application_plugin_bootstrap.dart): `ApplicationPluginBootstrap` |
| Shared startup settings and configuration I/O | [`lib/core/prepared_settings.dart`](lib/core/prepared_settings.dart): `PreparedSettingsSnapshot`; [`lib/core/global_settings_service.dart`](lib/core/global_settings_service.dart): `GlobalSettingsService` |
| Backend Capability mediation | [`lib/core/backend_capability_host.dart`](lib/core/backend_capability_host.dart): `BackendCapabilityHost` |
| Frontend generations/activation | [`lib/frontend/application_frontend_bootstrap.dart`](lib/frontend/application_frontend_bootstrap.dart), [`lib/frontend/prepared_frontend.dart`](lib/frontend/prepared_frontend.dart) |
| Task Browser projection/actions | [`lib/frontend/window_task_browser_source.dart`](lib/frontend/window_task_browser_source.dart), [`lib/frontend/task_browser_bridge.dart`](lib/frontend/task_browser_bridge.dart): `WindowTaskBrowserSource`, `TaskBrowserSource`, `TaskBrowserBridge` |
| Task Browser presentation hosting | [`lib/frontend/prepared_task_browser_host.dart`](lib/frontend/prepared_task_browser_host.dart), [`lib/ui/task_browser/task_browser_presentation_host.dart`](lib/ui/task_browser/task_browser_presentation_host.dart) |
| Product lifecycle/Environment authority | [`lib/core/product_lifecycle.dart`](lib/core/product_lifecycle.dart): `ProductLifecycleCoordinator`, `EnvironmentRuntime` |
| Private Project persistence | [`lib/core/project_database.dart`](lib/core/project_database.dart): `ProjectDatabase`, `MigrationCoordinator` |
| Terminal Run retention and lookup | [`lib/core/product_lifecycle.dart`](lib/core/product_lifecycle.dart): `retainTerminalRun`, `InMemoryProductStore.runRecord`, `runsForSession`, `publishTerminalRun` |
| Execution checkpoints, terminal sealing, and recovery | [`lib/core/product_lifecycle.dart`](lib/core/product_lifecycle.dart): `checkpointRunActivity`, `runActivity`, `runActivitiesForSession`, `recoveredRun`, `recoveredRunsForSession`; [`lib/core/project_database.dart`](lib/core/project_database.dart): `loadExecutionRestoreSet`, `loadExecutionHistory`, `insertTerminalRun` |
| Execution evidence validation/schema | [`lib/core/execution_evidence.dart`](lib/core/execution_evidence.dart), [`lib/core/execution_evidence_schema.dart`](lib/core/execution_evidence_schema.dart) |
| Plugin relational storage mediation | [`lib/core/project_storage_host.dart`](lib/core/project_storage_host.dart): `projectStorageServices`, `ProjectStorageHost` |
| Main Content registration/hosting | [`lib/frontend/prepared_main_content_host.dart`](lib/frontend/prepared_main_content_host.dart), [`lib/ui/main_content/main_content_controller.dart`](lib/ui/main_content/main_content_controller.dart), [`lib/ui/main_content/main_content_host.dart`](lib/ui/main_content/main_content_host.dart) |
| Opt-in pane execution/backend services | [`lib/frontend/prepared_session_services.dart`](lib/frontend/prepared_session_services.dart): `PreparedSessionServices`; [`lib/frontend/session_execution_source.dart`](lib/frontend/session_execution_source.dart), [`lib/frontend/session_execution_bridge.dart`](lib/frontend/session_execution_bridge.dart) |
| Session navigation/settlement | [`lib/application.dart`](lib/application.dart): `_activateSession`, `_showBrowser`; [`lib/frontend/session_presentation_lifecycle_bridge.dart`](lib/frontend/session_presentation_lifecycle_bridge.dart); `ApplicationFrontendBootstrap.prepareToDeactivate`, `unbind` |
| Session execution/orchestration | [`lib/ui/execution/session_execution_controller.dart`](lib/ui/execution/session_execution_controller.dart), [`lib/core/orchestration_host.dart`](lib/core/orchestration_host.dart) |
| Model-provider adaptation | [`lib/core/model_provider_host.dart`](lib/core/model_provider_host.dart): `ModelProviderCapabilityAdapter` |
| Model-tool hosting | [`lib/core/model_tool_host.dart`](lib/core/model_tool_host.dart): `buildModelToolCatalogForSession`, `SessionModelToolHostContext` |
| Inference-context hosting | [`lib/core/inference_context_host.dart`](lib/core/inference_context_host.dart): `SessionInferenceContextSourceContext` |
| Remote extension adapters | [`lib/core/remote_command_host.dart`](lib/core/remote_command_host.dart), [`lib/core/remote_inference_context_host.dart`](lib/core/remote_inference_context_host.dart), [`lib/core/remote_model_tool_host.dart`](lib/core/remote_model_tool_host.dart), [`lib/core/remote_orchestration_host.dart`](lib/core/remote_orchestration_host.dart), [`lib/core/remote_tool_authorization_host.dart`](lib/core/remote_tool_authorization_host.dart) |
| Run activity projection | [`lib/core/run_activity_projection.dart`](lib/core/run_activity_projection.dart): `RunActivityProjection` |
| Policy composition/common execution UI | [`lib/core/tool_authorization_policy_composer.dart`](lib/core/tool_authorization_policy_composer.dart), [`lib/ui/execution/`](lib/ui/execution/) |
| Project selector/native picker and shell | [`lib/frontend/directory_picker_bridge.dart`](lib/frontend/directory_picker_bridge.dart), [`lib/ui/shell/`](lib/ui/shell/), `AdeleApplication` |
| Inspection/compact hosts | [`lib/ui/inspection/`](lib/ui/inspection/), [`lib/ui/activity/`](lib/ui/activity/) |
| Temporary provider/model choice | [`lib/plugins/temporary_chatgpt_selection.dart`](lib/plugins/temporary_chatgpt_selection.dart) |
| Source-checkout frontend compilation | [`tool/`](tool/): compiler harnesses listed [above](#prepared-chat-frontend) |
| Prepared Session Command native operations | [`lib/frontend/prepared_session_command.dart`](lib/frontend/prepared_session_command.dart), [`lib/frontend/command_bridge.dart`](lib/frontend/command_bridge.dart); stock [Session Evaluator frontend](../plugins/session_evaluator/packages/frontend/README.md) owns handoff-specific behavior |
