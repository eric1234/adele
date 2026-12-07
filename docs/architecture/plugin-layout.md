# Plugin Source and Installation Layout

Role: Canonical architecture

Implementation status: Partial

This document defines the representations a plugin passes through from authored
source to a runtime-discoverable prepared installation, and the information that
belongs at each boundary. Source organization, build/preparation, installed
artifacts, and live activation are distinct concerns.

This is not an exact manifest or parser specification. The local
[`plugin_builder`](../../packages/plugin_builder/README.md) and
[`plugin_runtime`](../../packages/plugin_runtime/README.md#prepared-catalog)
documentation maps their current formats and behavior; owning source/tests are
authoritative for exact schemas, validation, and failure rules.

## Representation pipeline

```text
authored/source plugin
    | preparation/build
    v
derived component artifacts
    | installation assembly
    v
prepared installation
    | runtime discovery (startup catalog snapshot)
    v
component activation
    v
live capability/extension registrations
```

Producing an artifact is not yet assembling an installation. Discovering an
installation is not activating it, and an activation attempt is not proof of live
contributions. The startup catalog and live registry discovery have different
lifetimes.

## Authored/source plugin

Plugin source is the canonical distribution form. It is source-controlled material
used to develop and prepare a plugin, not a runtime installation directory.
Semantic `PluginId` is independent of repository/directory names, Dart package
names, display names, and artifact locations; see
[ADR 0010](../adr/0010-plugin-identity-differs-from-dart-package-identity.md).

A source plugin may contain backend, frontend, contract/public API, or other
deliberate source packages as needed. Backend and frontend are independent roles;
not every plugin supplies either role, and neither requires the other merely to
exist. A source package is not necessarily an independently activated component.

Frontend and backend implementations must not depend on one another. Shared typed
declarations belong in a deliberate contract/public API package rather than in
either implementation. Shared transport contracts are pure Dart and depend on
neither Flutter nor the implementations. A public API dependency is not a demand
that its owning plugin implementation be active. See
[dependency rules](dependency-rules.md) and the
[recursive plugin model](plugin-system.md#recursive-typed-extension-points).
The separation recorded in [ADR 0003](../adr/0003-separate-contract-frontend-and-backend-packages.md)
does not make its historical three-package wording a requirement to supply all
three roles today.

There is no mandatory physical directory tree. Current stock plugins use varying
source arrangements, including shared public contracts and retained same-plugin
implementation packages. [`workspace_demo`](../../plugins/workspace_demo/) is a
reference fixture for the generic source-builder path, not a universal plugin
template or a requirement to use that builder or its manifest. Its name is fixture
terminology, not a first-class ADELE Workspace domain concept.

## Preparation/build

Preparation derives runtime-consumable artifacts from source. Current examples are
native backend AOT snapshots and interpreted frontend EVC artifacts. Generated
contract transport is intermediate/local build output consumed by compilation,
not another required installed executable component. Authored declarations remain
its source of truth; see [`contract_codegen`](../../packages/contract_codegen/README.md).

Derived artifacts depend on source and build/toolchain context. A plugin release
version is not an exact build identity, and neither identifies a live activation
generation. Preparing or publishing build output does not establish readiness or
register contributions. Build tooling may understand source topology; normal
runtime discovery and activation must not need plugin source or compile it on
demand.

Source preparation is partly repository/stock-aware today: maintained checkout
tooling explicitly selects some source entrypoints and frontend compilation inputs.
It does not universally discover source plugins from a common build manifest.
Prepared runtime discovery, by contrast, reads installations generically to produce
the startup catalog.
Replacing stock-aware preparation should not require merging source topology into
that runtime model. Exact commands and toolchain procedures belong in
[development documentation](../development/README.md) and the
[builder's local documentation](../../packages/plugin_builder/README.md).

## Two manifest domains

| Manifest | Boundary and purpose |
| --- | --- |
| `adele_plugin.yaml` | Source/build input where that builder path is used. It identifies source packages and entrypoints needed for preparation, not runtime availability. |
| `adele_plugin.installation.json` | Prepared/runtime-discovery input. It records plugin identity, prepared components, and the metadata needed to host their artifacts, not how to find or build their source. |

These are not interchangeable schemas. The narrow reference source builder does
not define every plugin's source layout, and producing its development build
output does not automatically produce an installed manifest. Stock preparation
can assemble the runtime representation without using that source manifest.

The installed manifest is not a source location or dependency graph, an activation
decision, Profile state, general plugin/provider/account configuration, or a
backend capability/extension exposure list. Hosting metadata belongs here;
user configuration values and live advertisements belong at their own boundaries
below. Optional data-only setting and named-record declarations describe
installation availability, not persisted configuration values.
The narrow authorization expectation below declares intended policy participation,
not an executable extension or a general inventory of backend exposures.

## Prepared installation snapshot

A prepared installation is the on-disk runtime-discoverable representation of one
plugin implementation. It supplies stable plugin identity, release/display
metadata, and independently optional prepared components. It is runtime input,
not source/build metadata or live generation state.

`PreparedPluginCatalog.discover` reads on-disk installations into one deterministic
startup catalog snapshot. The application backend and frontend owners consume
that same snapshot; discovery does not activate either component. This captures
parsed metadata, validated component locations/descriptors, and discovery issues,
not an atomic filesystem snapshot or immutable artifact bytes. Component owners
acquire their generation-bound resources later.

An installation may also reference separately versioned JSON settings and
named-record schemas, independently of each other and either executable component.
Discovery validates them into the public `SettingDefinition` and
`RecordTypeDefinition` contracts with ownership derived from the installation's
`PluginId`; a schema cannot claim another owner's namespace.
Metadata-only installations can therefore contribute declarations without starting
code. Prepared declaration availability is not plugin activation or Settings UI
visibility, and user-editable values remain global TOML.

Schema failure rejects that complete schema and records a schema-specific catalog
issue without discarding a healthy sibling schema or independent executable
components. A backend explicitly consuming types from a rejected record schema
is not independent: that backend also fails closed with a component-local issue.
Artifact references use the same installation-relative confinement as executable
artifacts. Aggregating valid schemas into `SettingsCatalog` or `RecordCatalog`
rejects identity conflicts explicitly rather than selecting by installation order.
Record collection labels must also agree across declarations; collection grouping
is product organization, not plugin ownership. Record fields retain declared order
and reuse scalar validation without becoming ordinary setting IDs. Named-record
declarations do not activate providers, route execution, or supply credentials.
Exact fields, version, bounds, and failure behavior belong to the
[runtime README](../../packages/plugin_runtime/README.md#prepared-catalog).

Current discovery examines immediate child installations without recursing or
watching for changes. An empty installation root is a valid zero-plugin
composition. Duplicate semantic plugin identities exclude the conflicting
installations rather than silently selecting a winner by version or order.
Root I/O failure is not silently converted into an empty composition.

### Independently optional components

An executable installation may provide a backend only, a frontend only, or both.
Current validation also retains metadata-only installations with neither
component; they start nothing and provide no executable support.

Backend and frontend are separate preparation and lifecycle units. Tooling may
prepare them together, but their runtime availability and readiness need not
coincide. An invalid component is omitted without automatically discarding a
healthy sibling. Installation-level identity or envelope invalidity can instead
make the installation unusable. Component-local activation failure likewise need
not retire a healthy sibling; this is not a promise to isolate shared-host failure.
An operation requiring both components still needs its exact live counterparts.

### Expected authorization participation

An installation may declare an `authorizationPolicies` array (default empty).
Each `extensionId` identifies a contribution expected from that exact backend.
Without a condition it is always expected. An optional `enabledSettingId` names
a boolean declared by the same installation: startup `true` means expected,
`false` means not expected. The declaration carries a reference, not the value.
Nonempty declarations require a backend component; duplicate IDs are invalid.

Discovery retains valid declarations even when the backend artifact is invalid
or unavailable. A component failure cannot erase an applicable expectation, nor
does a backend need to be ready to establish that its condition is false.
Malformed declarations or invalid setting references cannot establish deliberate
absence. The [runtime catalog](../../packages/plugin_runtime/README.md#authorization-policy-expectations)
owns the exact schema and diagnostics.

Expectations contain no service/route, configuration-context handle, Capability
selection, executable object, or host authority. They neither start a backend nor
register a policy. Successful ready advertisements and exact registration ownership
remain separately required. They do not predeclare unrelated extension points.
The application validates applicable expectations at the
[authorization boundary](execution-model.md#authorization-composition), using
[global startup settings](profiles-and-configuration.md#shared-context-distinct-composition).
This is policy participation, not Profile-aware activation or Project/Agent policy selection.

### Prepared backend consumption declarations

A backend component may declare `consumesCapabilities`, a default-empty list of
exact public Capability ID/major pairs. It describes requested consumption, not
the providers this backend advertises, a configured route, or an activation
dependency graph. The host supplies only the declared, generation-scoped consumer
service; neither installation nor a declaration establishes a live provider binding.
Missing providers do not invalidate preparation or consumer activation.

The declaration is backend-local and independent of all frontend descriptors.
Malformed declarations omit the backend component under the same component-local
failure policy, preserving a healthy frontend sibling. Backend-only consumers,
frontend-only installations, and metadata-only installations retain their existing
optional-component semantics. The [catalog schema](../../packages/plugin_runtime/README.md#prepared-catalog)
owns exact fields, bounds, and validation; [backend Capability consumption](contracts-and-capabilities.md#prepared-backend-capability-consumption)
owns resolution, lifetime, and the lack of operation authority.

A backend may independently declare `consumesRecordTypes`, a default-empty list of
exact record-type IDs for startup consumption. Each must be declared by the same
prepared installation's valid `recordsSchema` and owned by that installation's
`PluginId`. A namespace prefix, another installation's declaration, or shared
collection membership is insufficient, including for nested owner namespaces.
The declaration carries no configured records, provider selection, credentials,
or frontend authority, and neither schema availability nor opt-in starts code.

Invalid record opt-in omits only the backend, preserving healthy schemas and its
frontend sibling. Nonempty opt-in fails closed when the record schema is absent
or rejected; empty opt-in does not require a schema. Frontend-only and metadata-only
installations can still publish record declarations without acquiring backend
consumption. The [catalog schema](../../packages/plugin_runtime/README.md#component-declarations)
owns exact representation, limits, and constructor behavior; application startup
owns the read-only projection of configured data, not prepared discovery.

A `managed` slot may declare `presentation`, an exact extension ID directly
owned by this installation. Its corresponding `frontend.presentations` entry
has role `settingsCredentialPresentation`, not `settingsFieldEditor`. It declares
one dedicated service and explicit unary/stream method lists for that saved slot.
Its finite `mutating` list is a subset of the allowed methods, not another grant;
see the [descriptor format](../../packages/plugin_runtime/README.md#record-schemas)
and [scoped transport](contracts-and-capabilities.md#saved-credential-presentation-access).
Declaring the slot alone does not create an association or require either artifact.

The backend has two independent, default-empty credential declarations.
`consumesCredentialSlots` requests read access to manual (`secret-text`) slots.
`managesCredentialSlots` requests managed payload reads and lifecycle operations
for `managed` slots. A backend can request managed access without manual access;
neither declaration can name slots of the other kind. Both name exact local slots
on a type in that backend's `consumesRecordTypes` and in the **same installation's**
owned record schema. Ordinary record consumption, namespace prefixes, shared
collections, and another installation's declarations cannot substitute for either
opt-in. Malformed or unresolved requests omit the whole backend, preserving healthy
schemas and the independent frontend.

These are requested permissions, not credentials, references, or authority for
frontend code. Publishing the schema or declaring either permission does not read
protected storage. The host binds actual access to the exact live backend
generation and captured record authority. Managed operations require a genuine
live configuration capture supplied at startup or requested later; neither
ordinary startup records nor a manual read grant
provides that authority. See
[backend credential access](contracts-and-capabilities.md#backend-credential-access). The
[catalog schema](../../packages/plugin_runtime/README.md#component-declarations)
owns the exact representation, bounds, and immutable typed API.

`appliesRecordTypes` optionally names a private apply control for an owned,
consumed type. It is backend component metadata, independent of credential-slot
access and public advertisements. See the [prepared fields](../../packages/plugin_runtime/README.md#component-declarations)
and [runtime apply lifecycle](profiles-and-configuration.md#applying-confirmed-record-changes).

### Prepared frontend descriptors

Prepared frontend metadata tells the host which supported interpreted entrypoints
and semantic roles can be attempted. Current categories include presentation
descriptors and behavioral extension descriptors. Library/entrypoint identifiers
are executable ABI/preparation metadata for prepared code, not instructions to
locate or compile source packages at runtime.

Installed descriptors are not active registrations. They become live contributions
only through successful frontend activation. They are neither Profile/activation
policy nor general configuration or authority grants. Semantic role metadata does
not make a frontend the owner of the presented or invoked domain. Exact descriptor
schemas belong to the [runtime catalog owner](../../packages/plugin_runtime/README.md#prepared-catalog);
own-backend collaboration belongs to
[contracts and capabilities](contracts-and-capabilities.md#own-backend-frontend-requests).

Main Content descriptors can also request exact Capability ID/major pairs for
mounted panes, independently of owning-backend services or provider availability.
The default-empty `capabilities` allowlist enables context-free access; the separate
default-empty `environmentReadCapabilities` allowlist permits contextual unary
Environment reads. `environmentBufferedProcessCapabilities` separately requests
buffered-process-capable semantic invocation, requiring the selected provider's
explicit service opt-in too. None of these declarations implies another. Entries
use `id` and `majorVersion`, reject duplicates and unknown fields, and carry no
Session, Environment, backend, configuration, or host-service selectors.
These data-only allowlists do not advertise providers or capture a live route;
fresh resolution happens through the appropriate scoped consumer bridge.
An independent Environment-bound provider needs no implementation-specific declaration:
the appropriate allowlist controls the exact consumed Capability/major,
while the host independently captures the canonical Session's Environment and both
backend generations. Provider opt-in belongs to ready exposure, not this descriptor.
Other presentation roles and behavioral operations acquire no such access. See
[prepared Capability consumption](contracts-and-capabilities.md#prepared-frontend-capability-consumption).

Main Content also distinguishes source-display consumption from provision.
`canRequestSourceDisplay` requests mounted-pane access; `displaySourceFileOperation`
names a provider's finite operation. These independent declarations neither grant
direct file/editor access to consumers nor require a particular Source plugin to
be installed. The [catalog schema](../../packages/plugin_runtime/README.md#prepared-catalog)
owns defaults and strict field validation; [Main Content source display](plugin-system.md#main-content-source-display)
owns canonical authority, exact resolution, and presentation lifetime.

Task Browser is a presentation descriptor, not a behavioral extension or Session
strategy. Its frontend-only role requires no backend services or strategy affinity;
the host supplies Project-scoped browser access through the public UI bridge.
This demonstrates independently optional components without changing the
version-1 manifest envelope. The descriptor's exact fields remain with the runtime
catalog owner linked above, not a second schema here.

Context-free Commands are behavioral extensions in `frontend.extensions`, not a
presentation role or a separate manifest collection. A frontend-only installation
can declare them with zero presentations and no backend. Their descriptors select
no-argument interpreted operations without granting host authority; activation
adapts them to the shared public Command contract. Supported descriptor kinds are
additive under the version-1 envelope. See
[Commands and input](plugin-system.md#commands-and-input).

The additive `sessionCommand` behavioral variant explicitly requires current
Session selection and names its own operation, unlike the sibling-action adapters
below. It supplies the normal Command identity/label/ABI metadata, an optional
owning-backend service allowlist, and separate default-denied clipboard-write and
nonmodal-feedback opt-ins. It has no caller-selected Session, backend,
configuration route, or general authority fields. Parsing failure stays within the
frontend component boundary, preserving healthy independent components. Backend
absence does not invalidate the descriptor or frontend activation. Exact schema
and the single captured-Session-ID operation argument belong to the
[catalog owner](../../packages/plugin_runtime/README.md#prepared-catalog);
[behavioral operations](contracts-and-capabilities.md#frontend-behavioral-operations)
owns the authority boundary.

The additive `consoleActionCommand` behavioral variant instead identifies a
semantic `commandId`, its registration `extensionId`, and an exact sibling
`consoleExtensionId` / local `actionId` target. It has no library, entrypoint,
label, or contextual authority fields: the existing Console action owns those
operation details. Activation validates the same-component descriptor relationship
before registering anything, then captures the exact live sibling registration.
Catalog parsing validates the descriptor's own data, not a global registry target.
The [catalog schema](../../packages/plugin_runtime/README.md#prepared-catalog) owns
the exact shape; this is deliberate adaptation, not automatic action projection.

The additive `mainContentActionCommand` variant similarly identifies a Command
registration and an exact sibling `mainContentExtensionId` / local `actionId`.
Its target is an existing Main Content input action, not a Console creation action
or a new finite operation. It declares no label, library, entrypoint, context, or
authority: the existing action owns its display and entrypoint metadata, while
the Main Content host owns context and admission. Catalog parsing validates only
the descriptor's own fields, using the owning Main Content action-ID semantics
rather than Console's grammar.
Before publishing registrations, activation requires exactly one Main Content
presentation in the same prepared frontend component that declares the named
action. A different role, installation, or generation cannot satisfy that sibling
reference through a global ID match. The captured live registration/action stays
exact across retirement and replacement. Command invocation opens the existing
input path with Main Content-owned admission and lifetime, without projecting all
actions automatically or granting broader Command context. The
[catalog schema](../../packages/plugin_runtime/README.md#prepared-catalog) owns
the exact five-field shape.

### Artifact references and confinement

Artifact references are installation-relative and must remain confined to their
containing installation after filesystem resolution. A manifest must not direct
discovery outside that boundary. Current catalog validation requires referenced
prepared artifacts to exist as regular files and validates descriptor structure.
It does not prove that an artifact will load, its code will execute successfully,
or a backend will become ready. Loading/executable checks belong to subsequent
hosting and activation; exact path and rejection rules belong to the local
[catalog source/tests](../../packages/plugin_runtime/README.md#prepared-catalog).

## Live activation and registrations

The prepared installation describes what can be attempted. Runtime owners
separately start/load valid prepared components and establish live registrations.
Backend exposures cross a later boundary than installed metadata:

| Boundary | Information established |
| --- | --- |
| Prepared backend component | An artifact is available for a backend activation attempt, with its declared Capability and owned record-type requests, and separate exact manual-read and managed-lifecycle slot requests. |
| Installation authorization expectation | An exact installation is expected to contribute a named authorization policy when applicable, independently of activation success. No executable registration or route is established. |
| Backend ready handshake | This live backend generation advertises its current public capability/extension contributions, possibly none. |
| Host activation | Validated/adapted contributions enter the existing registries with exact-generation lifetime. |

A prepared backend does not predeclare all contributions it will expose. A ready
connection is also not itself a registry registration. The protocol and exposure
include independent `environmentBound` opt-in as well as same-activation sibling
`association`, and the closed `environmentHostServices` permission declaration.
None supplies operation authority on its own. Their selection
semantics belong to
[contracts and capabilities](contracts-and-capabilities.md#backend-ready-advertisements),
not the installation schema.

Frontend activation similarly creates registrations from prepared descriptors;
catalog presence alone creates none. Successful registration does not guarantee
every later view or behavioral operation will succeed. Retirement ends the owned
generation's registrations; a replacement does not revive captured old bindings.
See [plugin system](plugin-system.md#backend-and-frontend-composition) for component
hosting/lifecycle and [live discovery and exact bindings](plugin-system.md#live-discovery-and-exact-captured-bindings)
for runtime composition rather than installed-catalog discovery.

## Availability is not participation or configuration

Installation metadata describes prepared availability. It does not answer whether
a plugin is enabled for a Profile/context, which configured account/provider
instances exist, which provider is preferred, what ordinary settings apply, what
authority an invocation receives, or which registrations are currently live.

Normal startup currently attempts all discovered valid prepared components. That
is a fixed participation policy, not proof that installation and activation are
the same concept or that profile-aware activation exists. Configuration and
activation decisions remain separate from both prepared artifacts and their live
generations; see [profiles and configuration](profiles-and-configuration.md).
Invocation authority remains [host-owned](plugin-system.md#authority-remains-host-owned).

## Implementation scope

Current checkout preparation and startup hosting do not constitute a production
installer/updater. Generic source/build discovery, profile-aware activation,
installation watching/hot upgrade, and release packaging remain incomplete.

## Source map

| Concern | Primary anchors |
| --- | --- |
| Source manifest/build preparation | [`packages/plugin_builder/`](../../packages/plugin_builder/), [`development_plugin_builder.dart`](../../packages/plugin_builder/lib/src/development_plugin_builder.dart): `_readManifest`, `DevelopmentPluginBuilder.prepareBackend` |
| Reference source-builder fixture | [`plugins/workspace_demo/`](../../plugins/workspace_demo/) |
| Generated contract transport | [`packages/contract_codegen/`](../../packages/contract_codegen/) |
| Stock checkout preparation | [`tools/backend_artifacts.dart`](../../tools/backend_artifacts.dart): `prepareDesktopPluginDefines`; [`tools/frontend_artifacts.dart`](../../tools/frontend_artifacts.dart): `prepareDesktopFrontendArtifacts`; frontend compiler harnesses under [`app/tool/`](../../app/tool/) |
| Prepared catalog/schema implementation | [`packages/plugin_runtime/`](../../packages/plugin_runtime/), [`prepared_plugin_catalog.dart`](../../packages/plugin_runtime/lib/src/prepared_plugin_catalog.dart): `PreparedPluginCatalog`, `PreparedPluginInstallation`, component/descriptor types; [catalog tests](../../packages/plugin_runtime/test/prepared_plugin_catalog_test.dart) |
| Backend activation | [`app/lib/core/application_plugin_bootstrap.dart`](../../app/lib/core/application_plugin_bootstrap.dart): `ApplicationPluginBootstrap` |
| Frontend activation | [`app/lib/frontend/application_frontend_bootstrap.dart`](../../app/lib/frontend/application_frontend_bootstrap.dart): `ApplicationFrontendBootstrap` |
| Runtime composition architecture | [Plugin system](plugin-system.md) |
| Transport/exposure semantics | [Contracts and capabilities](contracts-and-capabilities.md) |
