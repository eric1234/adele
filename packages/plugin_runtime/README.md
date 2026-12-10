# Plugin Runtime

`plugin_runtime` is an internal, pure-Dart package for the shared backend host.
It owns the semantic process-host connection, deterministic framed
IPC, request correlation, plugin routing, structured remote failures,
exit/stderr monitoring, and shutdown cleanup. It also owns the prepared installation
catalog, active capability/extension registration adapters, and explicitly scoped
unary and server-streaming host-call routing. Process and framing objects
do not escape its API.

## Dependencies

It may depend on ADELE's public plugin-facing packages and small pure-Dart host
packages when implementation requires them. It must not depend on Flutter,
plugin implementations, `adele_desktop`, or `plugin_builder`. Plugins must never
depend on this package.

## Runtime Model

The intended default remains one plugin runtime instance per activation
context; activation-context lifecycle is not implemented. The maintained
runtime proves that one plugin generation can expose several configured
capability instances under separate configuration contexts and that
context/service routing fails closed. Additional runtimes for isolation or
concurrency may be considered after evidence exists.

The maintained semantic surface is `PluginBackendHost` plus per-plugin
`PluginBackendConnection`. It intentionally hides `Process`, framing, ports,
and request IDs.

Stopping a plugin fails its outstanding requests. Malformed host output closes
all connections and kills and reaps the child process.
`PluginBackendConnection.close()` has one supported behavior: bounded semantic
plugin shutdown.
The PluginId remains reserved until that stop completes; a concurrent same-ID
start fails explicitly instead of racing old-generation cleanup.

## Startup Arguments

[`PluginBackendHost.startPlugin`](lib/src/backend_connection.dart) forwards opaque
arguments to one backend through the shared host. The owning backend defines
their meaning. For example, [desktop preparation](../plugin_builder/README.md)
can supply a Git PTY helper path. Passing arguments neither isolates the process
environment nor grants access to credentials. See [normal backend startup](../../app/README.md#normal-backend-startup)
for the separate settings and record projections.

## Bootstrap Settings

`PluginBackendHost.startPlugin(settings: values)` accepts an already-resolved
`Map<String, Object>`, defaulting to an explicit empty map. It copies and validates
the map before any callback or await, so caller mutation cannot change an admitted
startup. Validation uses public
[`adele_plugin_backend_support`](../plugin_backend_support/README.md#bootstrap-settings)
and permits only bool, int, or String values. The runtime always sends a `settings`
field through the shared host to the new backend generation's bootstrap message.
It adds no plugin-ID policy, configuration-context lookup, defaults, or live RPC;
declaration ownership and semantic validation belong to the caller. A replacement
receives its own snapshot, never a retained prior generation's settings.

The focused connection test checks capture before callbacks/awaits and rejection
before startup dispatch. Real AOT delivery, peer isolation, replacement, and
consumer-read startup failure are covered in
[`plugin_backend_host/test/plugin_termination_test.dart`](../plugin_backend_host/test/plugin_termination_test.dart).

## Bootstrap Records

`PluginBackendHost.startPlugin(records: values)` separately accepts an already
projected list of `{collection, type, id, values}` entries, defaulting to explicit
`[]`. The host application binds the list to the exact installation's opted-in
declarations and validates required/optional fields through the Settings record
contract. Runtime does not enumerate files, resolve records, interpret plugin
fields or contact the keyring.

`adeleCopyBackendRecords` from public backend support performs bounded structural
validation and deep immutable copying before callbacks/awaits. The shared AOT host
revalidates before spawning, then supplies transferable copies to that isolate;
`AdeleBackendRecords.fromBootstrap` validates and captures them again. Native
documents, baselines, roots, credentials/references and host services are not part
of the representation. See the [backend support contract](../plugin_backend_support/README.md)
for exact limits. The startup snapshot is generation-local and never updates in
place; identity alone grants neither credential authority nor provider registration.
The application may separately install the
[live observation service](../plugin_backend_support/README.md#current-records)
through the existing infrastructure factory for declared record consumers. Runtime
remains unaware of configuration persistence and performs no provider refresh.

For a backend granted managed credential slots, the application also supplies
`createStartupManagedCapture` to `startPlugin`. After installing the exact
connection's credential dispatcher, runtime awaits this issuer, rechecks the
generation, and validates the optional `startupManagedCapture` for the start
frame. It contains only an ordinary opaque capture handle, **its own** bounded
nonsecret records, and completeness flag. It neither replaces `records` nor
grants the manual startup reader any managed authority. All startup failure and
retirement paths revoke the connection's infrastructure; the owning credential
dispatcher releases its quota-counted capture. See [capture adoption](../plugin_backend_support/README.md#live-captures).

## Prepared Catalog

This section maps the current installed schema and catalog behavior. The
[catalog parser and prepared types](lib/src/prepared_plugin_catalog.dart) define
the exact JSON fields, defaults, descriptor variants, and validation rules;
[catalog tests](test/prepared_plugin_catalog_test.dart) exercise schema, path,
identity-conflict, and failure behavior. Source/tests are authoritative for those
implementation details. The architectural source/prepared/live boundaries belong
to [plugin layout](../../docs/architecture/plugin-layout.md#prepared-installation-snapshot).

[`PreparedPluginCatalog.discover(rootPath)`](lib/src/prepared_plugin_catalog.dart)
reads a deterministic startup snapshot of immediate child directories'
`adele_plugin.installation.json` files, not source `adele_plugin.yaml` manifests.
The version-1 envelope contains `manifestVersion`, `metadata`, and `components`.
`metadata` supplies `PluginMetadata`; optional installation-level `settingsSchema`
and `recordsSchema` reference independent declarative assets. The required
`components` object may be empty, retaining a metadata-only installation. A backend component supplies
an `artifact` path and optional `consumesCapabilities`, `consumesRecordTypes`,
`consumesCredentialSlots`, `managesCredentialSlots`, and `appliesRecordTypes`;
a frontend supplies an
`artifact` path and descriptors.
The in-memory catalog captures parsed metadata, setting/record declarations, and
validated locations, not an atomic filesystem snapshot or executable artifact bytes. Later
component loading can fail even after discovery succeeds.
Discovery validates metadata, optional declaration schemas, and independently
optional backend/frontend components with confined prepared files, without starting
processes, compiling source, loading EVC, or watching for changes.
`PreparedPluginInstallation` retains optional
`backendArtifactUri` and `frontend`; `PreparedFrontendComponent` contains the
artifact URI and separate immutable presentation and behavioral extension
descriptor lists. The sealed, data-only
`PreparedPresentationDescriptor` variants are `PreparedMainContentPresentation`,
`PreparedSessionAccessoryPresentation`, `PreparedSettingsFieldEditorPresentation`,
`PreparedSettingsCredentialPresentation`, `PreparedConsolePresentation`,
`PreparedTaskBrowserPresentation`, `PreparedSessionContentInspection`,
`PreparedToolActivityPresentation`, and `PreparedModelNativeActivityPresentation`.
The separate sealed `PreparedFrontendExtension` includes
`PreparedProjectSelectorExtension`, with `kind: 'projectSelector'` and required
`extensionId`, `projectProviderId`, `displayName`, `library`, and `entrypoint`.
Its optional `frontend.extensions` list defaults to empty and can coexist with the
required, possibly empty `presentations` list. Manifest version remains 1.

### Run Model Preference Expectation

An installation may declare `"runModelPreferenceSource": {"extensionId": "org.example.model.preference"}`
at the manifest root. This single unconditional expectation names a registration,
not a service route or a Capability. It remains discoverable if the backend
artifact is missing. Consumers check both the exact installation's expected ID
and `PreparedPluginCatalogIssue.isRunModelPreferenceSourceIssue`; a known invalid
declaration is not an opt-out. See [extension composition](../../docs/architecture/plugin-system.md)
for live ownership and capture. Record schemas remain independently available.

### Authorization Policy Expectations

The optional installation-level `authorizationPolicies` array declares expected
backend policy registrations independently of startup and ready advertisements:

```json
{
  "authorizationPolicies": [
    {"extensionId": "org.example.policy.authorization",
     "enabledSettingId": "org.example.policy.enabled"}
  ]
}
```

Omission or `[]` declares no expectations. Each entry requires `extensionId`
(public `ExtensionId` grammar). The only optional field is `enabledSettingId`:
without it the expectation is unconditional. With it, the referenced setting must
be a boolean declared in **this installation's** validated settings schema. A
matching namespace prefix or a definition in another schema is insufficient.
The catalog validates the reference but neither reads the user's value nor
decides whether the policy is enabled.

`PreparedPluginInstallation.authorizationPolicies` retains the declared Extension
IDs in authored order. `authorizationPolicyEnabledSettings` maps conditional IDs
to their setting IDs. These immutable declarations are not routes or executable
registrations. The host resolves conditions from startup settings and checks exact
ownership and readiness at the [authorization boundary](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition).

Nonempty declarations require a backend component. Duplicate extension IDs,
malformed entries, unknown fields, invalid setting references, and excluded
installations with nonempty or malformed declarations surface as authorization
catalog issues (`PreparedPluginCatalogIssue.isAuthorizationPolicyIssue`). They
cannot be treated as a deliberately empty set. An explicit `[]` does not turn an
unrelated catalog issue into an authorization failure. A declared backend with a
rejected or missing artifact retains a component diagnostic and its parsed
declarations: an unconditional or enabled policy still cannot be satisfied,
while a validly disabled one need not be live.

### Settings Schemas

An optional top-level `settingsSchema: "settings.schema.json"` references a UTF-8
JSON asset in the installation. It is not a backend/frontend component, activation
declaration, executable validator, or configured value. Existing installations
without the field remain valid and contribute no settings; metadata-only,
backend-only, and frontend-only installations can all declare settings.
The asset has an explicit independent version and a strict envelope:

```json
{
  "schemaVersion": 1,
  "definitions": [
    {
      "id": "org.example.plugin.enabled",
      "type": "boolean",
      "default": true,
      "label": "Enabled",
      "category": "General",
      "section": "Output"
    }
  ]
}
```

Each definition requires `id`, `type`, `default`, `label`, `category`, and `section`;
`description` is optional. `type` is exactly `boolean`, `integer`, `string`, or
`enum`. Only integers accept optional inclusive `minimum`/`maximum`. Only enums
require `options`, a nonempty array of objects with required stable `value` and
optional display `label`. No other fields, nulls, coercions, or executable hooks
are accepted. Only `string` accepts the optional Boolean flags `nonBlank` and
`rejectAsciiControls`, a positive integer `maxLength` (UTF-16 code units), and
`format` with the literal value `"adele-public-id"`. Defaults must satisfy all
declared constraints. Omitting them leaves string content unrestricted within
the asset byte bound. Description may be empty or multiline.

Ownership is derived from `metadata.id` as `SettingOwnerId`, never accepted from
the asset. Every setting ID must be beneath that PluginId's namespace at a dot
boundary. The public [`adele_settings`](../settings/README.md) constructors own
identity, presentation, scalar constraints, and default validation;
discovery does not implement a second settings semantic model or depend on TOML
or native persistence. Categories/sections are product organization, not ownership.

`PreparedSettingsSchema` owns the prepared-input bounds: at most 1 MiB of UTF-8
bytes (the read itself is bounded), 256 definitions, and 128 options per enum.
IDs allow at most 256 UTF-16 code units; labels, categories, sections, enum values,
and enum labels allow 160 each; descriptions allow 4096. References use the same
portable relative-path, canonical confinement, symlink, and regular-file checks
as executable artifacts. Discovery reads and validates the schema without loading
either executable component. Declarations are a captured immutable snapshot;
later file edits do not change them.

`PreparedPluginInstallation.settingsSchema` is null when absent or rejected;
otherwise it contains the canonical `artifactUri` and immutable `definitions`
sorted by setting ID. Missing/unreadable assets, unsupported versions, malformed
definitions, and within-schema duplicate IDs reject the whole schema, not just
individual definitions. `PreparedPluginCatalogIssue.isSettingsSchemaIssue` marks
that failure (`component` is null), while retaining the installation and every
healthy executable component. Conversely, invalid executable components do not
discard a valid schema. Duplicate PluginIds still exclude all conflicting
installations, including their settings.

`PreparedPluginCatalog.settings` assembles an ordinary `SettingsCatalog` over
surviving schemas, in setting-ID order. Cross-installation setting-ID collisions
(possible with nested owner namespaces) throw `DuplicateSettingId` explicitly on
aggregation, preserving both owners and the prepared installations rather than
silently selecting a winner. The getter does not load user configuration, start
plugins, or imply Settings UI, Profiles, or live reconfiguration.
The [focused schema tests](test/prepared_settings_schema_test.dart) cover these
boundaries independently of executable hosting.

### Record Schemas

An optional top-level `recordsSchema: "records.schema.json"` references a separate
UTF-8 JSON asset. It is independent of `settingsSchema`, backend, and frontend;
metadata-only installations may contribute either or both declaration schemas.
The installation envelope remains version 1; the record asset has its own strict
versioned envelope:

```json
{
  "schemaVersion": 1,
  "recordTypes": [
    {
      "id": "org.example.plugin.api",
      "collection": "providers",
      "collectionLabel": "Providers",
      "label": "Example API",
      "description": "A named API configuration.",
      "displayField": "display-name",
      "credentialSlots": [
        {"id": "api-key", "label": "API key", "kind": "secret-text"}
      ],
      "fields": [
        {
          "id": "display-name",
          "label": "Name",
          "type": "string",
          "required": true
        },
        {
          "id": "endpoint",
          "label": "API endpoint",
          "type": "string",
          "required": false
        }
      ]
    }
  ]
}
```

Each record type requires `id`, `collection`, `collectionLabel`, `label`, and
`fields`; `description`, `displayField`, `filenameField`, `formBehavior`, and
`credentialSlots` are optional. `displayField` and `filenameField` each reference
a declared required `string` field, not an enum or structure. They may name the
same field or different fields. The public record constructor validates both
references during discovery; an invalid reference rejects the whole record schema.
Omitting `filenameField` preserves the record-ID basename at creation. Neither
reference changes record identity. Each field requires `id`, `label`, `type`, and
an explicit Boolean `required`; `description` is optional. Field arrays retain
authored order. Empty `recordTypes` and `fields` arrays are valid. Scalar field
types are `boolean`, `integer`, `string`, or `enum`, reusing settings' constructors
and constraint keys, including for scalar properties of a structured field.
Only integers accept inclusive optional `minimum`/`maximum` native integer bounds.
Only enums require nonempty `options`, with required stable `value` and optional
display `label` per option. No unknown fields, nulls, coercion, defaults, secret
values, validators, or executable hooks are accepted at any schema level.

`formBehavior` is an extension ID directly within the declaring plugin's
namespace, not inline code. An ordinary optional enum may specify `unsetLabel`
to label absence in its dropdown; this does not add an enum value.

Any scalar record field may reference a contributed editor with
`"editor": {"extensionId": "org.example.plugin.field-editor"}`. The object accepts
only `extensionId`, a public ID of at most 256 UTF-16 code units consisting of the
record type owner's plugin ID plus one dot-separated segment. Multiple fields may
reference the same editor. Discovery
does not require a matching frontend or live registration.

Only a `string` field may name the built-in `"markdown"` editor. Omitting `editor`
on a scalar leaves `field.editor` null; explicit null, an unknown value, or an
invalid reference rejects the whole record schema.

A record field (not a global setting) can also declare one flat structured value:

```json
{
  "id": "target",
  "label": "Target",
  "type": "struct",
  "required": true,
  "editor": {"extensionId": "org.example.plugin.target-editor"},
  "properties": [
    {"id": "provider-id", "type": "string"},
    {"id": "model-id", "type": "string"}
  ]
}
```

`properties` is an ordered array of 1 to 16 distinct local IDs. Each entry
accepts only `id`, a scalar `type`, and that type's constraints (`minimum`,
`maximum`, or `options` as applicable). Every property is required, so a
`required` flag on a property is invalid. The field itself must be required and
reference a contributed editor. Its atomic value and string-length bound belong
to the [Settings record contract](../settings/README.md#named-records). The
schema version remains 1; strict readers reject types they do not recognize.

`credentialSlots` defaults to an empty array and retains declaration order. Entries
require `id`, `label`, and `kind`. The supported kinds are
`secret-text` (manual entry) and `managed` (opaque, host-managed contents). A type
may declare both. IDs and bounded presentation labels use the public Settings slot
constructors. Duplicate slot IDs within one type reject the whole schema, even
across kinds; different types may reuse them. A `managed` slot may additionally
declare `"presentation": "org.example.plugin.authentication"`, an exact extension
ID one segment beneath the owning plugin, at most 256 UTF-16 code units. It cannot
be shared by two slots or record types. Explicit null, a reference on a manual
slot, or an unknown key rejects the schema. A missing frontend or descriptor does
not invalidate the declaration. Neither kind is a scalar field type
or an access grant. The schema contains no credential contents or references.

The installation's `PluginId` is the `RecordTypeDefinition.owner`; schemas cannot
choose it. Type IDs must belong to that namespace at a dot boundary. Local IDs,
required/optional semantics, labels, field uniqueness, enum values, and bounds use
[`adele_settings` record contracts](../settings/README.md#named-records). Collection
names are product organization, not owner names or activation selectors. These
declarations do not configure or activate a provider, select an account, or supply
credentials; persisted values and runtime consumption belong to separate owners.

`PreparedRecordsSchema` owns independent input limits: 1 MiB of UTF-8 bytes with a
bounded read, 256 record types, 128 fields and 128 credential slots per type, and
128 options per enum. Type IDs allow at most 256 UTF-16 code units; collection,
field and slot IDs follow the public 64-character bound. Credential-slot labels
allow 128 UTF-16 code units. Type/collection/field labels, enum values, and enum labels
allow 160 UTF-16 code units each; descriptions allow 4096 and preserve arbitrary
text, including empty, multiline, and control characters, unlike labels.
Asset references use the same portable relative-path, canonical
confinement, symlink, and regular-file checks as settings and executable artifacts.

`PreparedPluginInstallation.recordsSchema` is null when absent or rejected;
otherwise it holds the canonical `artifactUri` and immutable `definitions` sorted
by record-type ID, with fields and credential slots in source order. Discovery snapshots declarations
without executing code or loading user configuration. Later asset edits cannot
mutate that snapshot. Missing/unreadable assets, malformed/unsupported schemas,
duplicate type, field or slot IDs, and conflicting collection labels reject the **whole**
record schema, never a partial set. `PreparedPluginCatalogIssue.isRecordsSchemaIssue`
marks the failure (`component` is null), without discarding healthy settings or
independent executable components. A backend explicitly consuming record types
from a rejected schema is also omitted, with its own backend issue. Failure in
those siblings likewise preserves valid records.
Duplicate installation PluginIds still exclude all conflicting installations.

`PreparedPluginCatalog.records` aggregates surviving schemas into `RecordCatalog`.
Cross-installation duplicate type IDs throw `DuplicateRecordTypeId`; inconsistent
labels for one collection throw `ConflictingRecordCollectionLabel`. Neither failure
silently chooses a winner or removes prepared components. The
[focused record schema tests](test/prepared_records_schema_test.dart) cover strict
parsing, atomic schema rejection, bounded reads, confinement, and independence.

### Component Declarations

`components.backend.consumesCapabilities` is a backend-only consumption allowlist,
not a provider advertisement or dependency on an active implementation. For example,
the backend component object can be:

```json
{
  "artifact": "backend.aot",
  "consumesCapabilities": [{"id": "org.example.read", "majorVersion": 1}]
}
```

Omission means empty. Each entry accepts exactly `id` and `majorVersion`, using
public Capability identity and positive-integer major validation. Duplicate keys,
unknown fields, wrong types (including null), and more than 128 entries are rejected;
different majors of one ID are distinct keys. A malformed backend declaration
invalidates only that component, clearing its artifact and declarations while
preserving a healthy frontend. The field is not accepted at installation, metadata,
frontend, or frontend-descriptor scope. No provider lookup occurs during parsing.

`PreparedPluginInstallation.backendConsumedCapabilities` is an immutable snapshot
of those `CapabilityKey` values. Programmatic construction applies the same bound
and duplicate validation and rejects nonempty declarations without a backend.
`maxBackendConsumedCapabilities` owns the limit;
`backendConsumedCapabilitiesToJson()` serializes only that array, preserving order
and returning fresh maps/lists. It is not a complete installation serializer or a
source-builder manifest field. The app owns mediation and normal bootstrap wiring;
plugins use the [public consumer facade](../plugin_backend_support/README.md#capability-consumption),
not this internal package. See the [architectural boundary](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#call-a-peer-from-a-prepared-backend).

`components.backend.consumesRecordTypes` independently opts into startup records:

```json
{
  "artifact": "backend.aot",
  "consumesRecordTypes": ["org.example.plugin.api"]
}
```

Omission means empty. The array contains at most 128 exact public `RecordTypeId`
strings, each at most 256 UTF-16 code units. Nulls, nonstrings, malformed IDs,
duplicates, and unknown or foreign types are rejected. Every ID must match a
definition owned by `metadata.id` in **this installation's** validated
`recordsSchema`; a namespace prefix, shared collection, or another installation's
definition cannot authorize consumption. Nonempty opt-in with an absent, unreadable,
or rejected schema fails closed. Invalid opt-in omits only the backend, clearing
its artifact and all consumption lists while preserving healthy schemas and the
frontend. Empty opt-in requires no record schema.

`PreparedPluginInstallation.backendConsumedRecordTypes` is an immutable
`List<RecordTypeId>` in declared order. Construction applies the same exact-owner,
definition, duplicate, and length checks and rejects nonempty opt-in without a
backend. `maxBackendConsumedRecordTypes` owns the entry limit;
`backendConsumedRecordTypesToJson()` returns a fresh string array. The field is
backend-only, not installation/metadata/frontend/descriptor metadata. Discovery
does not read persisted records, activate code, route providers, or grant credential
access. Metadata-only and frontend-only declarations remain independently available.
The stock OpenAI backend consumes `dev.adele.openai.api-key` and
`dev.adele.openai.siwc`.

Two independent backend declarations request access to credential slots of
already-consumed record types. A backend may request either, both, or neither:

| Field in `components.backend` | Required schema slot kind | Requested access |
| --- | --- | --- |
| `consumesCredentialSlots` | `secret-text` | Manual secret reads. Never permits managed reads or mutations. |
| `managesCredentialSlots` | `managed` | Managed payload reads and lifecycle operations through a genuine live configuration capture. No manual read grant is required or implied. |

For example, this synthetic backend requests only managed access:

```json
{
  "artifact": "backend.aot",
  "consumesRecordTypes": ["org.example.plugin.api"],
  "managesCredentialSlots": [
    {"recordType": "org.example.plugin.api", "slots": ["authentication"]}
  ]
}
```

Each array defaults to empty and allows at most 128 distinct types, with up to
128 distinct slots per type. Each entry accepts exactly `recordType` and `slots`.
Types use the same bounded public record-type identity as record consumption; slots use public
`RecordCredentialSlotId` identities, bounded to 64 ASCII characters. Duplicate
type entries (even with disjoint slots), duplicate slots, nulls, malformed shapes,
unknown fields, unknown slots, and foreign or unconsumed types reject only the
backend. Every type must match an exact definition owned by this installation in
its validated `recordsSchema` and already appear in `consumesRecordTypes`. Each
slot must have the requested kind on that exact definition. One wrong-kind slot
rejects the backend, including any otherwise valid requests. The same mixed-kind
type may occur in both arrays with separate eligible slots. Wildcards, nested
owner namespaces, another installation's matching type/slot, and collection
membership cannot select slots. Nonempty declarations fail closed without a valid
schema. An empty top-level array needs no schema; an empty per-type slot array
requests no slots but still requires that exact consumed definition.

`PreparedPluginInstallation.backendConsumedCredentialSlots` and
`backendManagedCredentialSlots` are immutable `List<PreparedBackendCredentialSlots>`
values. Each entry contains `RecordTypeId recordType` and an immutable
`List<RecordCredentialSlotId> slots`. Both lists preserve authored order.
Programmatic construction uses the same bounds and exact validation and
rejects nonempty declarations without a backend. `maxBackendCredentialSlotTypes`
and `PreparedRecordsSchema.maxCredentialSlots` bound both declarations.
`backendConsumedCredentialSlotsToJson()` and `backendManagedCredentialSlotsToJson()`
return fresh nested maps/lists. `hasBackendCredentialAccess` is true only if
at least one slot is selected in either family. Invalid backend metadata clears
both lists while preserving healthy settings, records, and frontend components.
Frontend failure likewise preserves valid backend declarations. Both fields are
rejected at installation, metadata, frontend, and frontend-descriptor scope.

Schema availability and ordinary record opt-in never imply credential consumption.
Discovery neither reads credentials or references nor activates code or grants
frontend access; [generation-bound mediation](../../docs/architecture/contracts-and-capabilities/credential-access.md#which-slots-can-a-backend-use)
belongs to the application. The stock publisher requests manual reads for OpenAI's
`dev.adele.openai.api-key` / `api-key` and managed access for
`dev.adele.openai.siwc` / `session`.
The [record declaration tests](test/prepared_records_schema_test.dart) exercise
the separate opt-ins, immutable snapshots, bounds, and exact-installation checks.

`components.backend.appliesRecordTypes` optionally declares a host-callable unary
control for each record type the backend can apply. Example backend component:

```json
{
  "artifact": "backend.aot",
  "consumesRecordTypes": ["org.example.plugin.api"],
  "appliesRecordTypes": [
    {"recordType": "org.example.plugin.api", "serviceId": "org.example.configuration", "method": "refreshRecord"}
  ]
}
```

Omission or `[]` declares no control. Each entry accepts exactly `recordType`,
`serviceId`, and `method`. At most 128 entries may name types owned by this
installation's validated schema and listed in `consumesRecordTypes`. Both the
type and the `(serviceId, method)` pair must be unique: the request carries no
type selector. Service IDs use the public grammar (up to 256 code units); methods
match `[A-Za-z][A-Za-z0-9_]*` (up to 128 characters). The `plugin` service and
`shutdown` method are reserved. Invalid declarations omit only the backend.

`backendRecordApplyHandlers` is host-only metadata, not backend startup data.
The connection reserves whole service IDs against ordinary channels, including
frontend and Capability routes. `requestRecordApply` accepts the captured handler
and record ID, not an arbitrary service, method or payload. It grants no credential
permission. See
[Settings record apply](../../docs/architecture/profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes).

`PreparedCommandExtension` uses `kind: 'command'` and exactly these required fields:

| Field | Meaning |
| --- | --- |
| `extensionId` | Public `ExtensionId` registration identity. |
| `commandId` | Stable semantic `CommandId`, validated by the public Command contract. |
| `label` | Public Command display label: nonblank, at most 160 UTF-16 code units, without controls or line breaks. |
| `library` | Canonical `package:` Dart library URI, without traversal. |
| `entrypoint` | Single top-level identifier for a no-argument finite operation returning void/null. |

Unknown, missing, extra, or wrongly typed fields invalidate the frontend component,
not a healthy backend sibling. The pure-Dart `adele_core_extensions` dependency
keeps Command identity and label validation singular; descriptors contain no
executable callback or evaluator object. The catalog validates data, while the
application validates EVC operation existence before registration. Commands require
neither presentations nor an owning backend. Their invocation receives no native
bridge operations, host context, or authority; declaration is not a grant. Local
availability and generation-owned execution belong to the
[application adapter](../../app/README.md#prepared-frontend-activation), not this catalog.

`PreparedSessionCommandExtension` is a separate additive variant under the same
version-1 `frontend.extensions` list:

```json
{
  "kind": "sessionCommand",
  "extensionId": "org.example.session-command-extension",
  "commandId": "org.example.session-command",
  "label": "Run Session Command",
  "library": "package:example_frontend/command.dart",
  "entrypoint": "runSessionCommand",
  "backendServices": ["example.session"],
  "clipboardWrite": true,
  "feedback": true
}
```

It requires exactly the same `extensionId`, `commandId`, `label`, `library`, and
`entrypoint` fields and validation as `command`. Optional `backendServices` is a
string service-ID allowlist defaulting to empty. It uses the
existing public service-ID validator, rejects duplicates, and preserves authored
order in an immutable copy. `toJson()` includes an explicit `backendServices` array
and returns a fresh copy. Independent optional booleans `clipboardWrite` and
`feedback` default to false; `toJson()` includes each only when true. They request
the narrow operation-scoped [Command bridge](../ui/README.md#interpreted-bridges),
not general clipboard/UI access. Null or nonboolean opt-ins, non-array/non-string
services, malformed IDs, duplicates, and unknown fields invalidate the whole
frontend component while preserving its healthy backend and independent
installations. Other descriptor kinds do not accept these opt-ins.

The `sessionCommand` kind itself explicitly requires a selected Session; this is
not an optional context flag or a change to context-free `command`. There are no
arbitrary context, grant, Session/Environment/backend selectors, execution, or
presentation fields. Its finite operation receives one positional `String`
containing the selected Session ID and returns void/null, rather than the
context-free operation's no-argument signature. Session identity is data, not
authority. The allowlist names services on the exact owning backend, not providers
to discover. Catalog discovery requires no backend readiness or presentation and
grants no live authority. Selection and invocation admission
belong to [Commands and input](../../docs/architecture/plugin-system/commands.md#what-a-command-captures)
and [Window Session context](../../docs/architecture/plugin-system/presentation.md#window-session-context),
not a second catalog-owned context model.

`PreparedConsoleActionCommandExtension` is an additive behavioral descriptor with
exactly these required fields:

```json
{
  "kind": "consoleActionCommand",
  "extensionId": "dev.adele.plugin.terminal.command.new-terminal",
  "commandId": "dev.adele.plugin.terminal.new-terminal",
  "consoleExtensionId": "dev.adele.plugin.terminal.console",
  "actionId": "new-terminal"
}
```

The catalog validates public registration/Command identities and the same bounded
local action-ID grammar used by prepared Console actions. No `library`,
`entrypoint`, `label`, backend service, Session, or Environment field is accepted.
Unlike operation descriptors, this variant executes no independent EVC operation.
Frontend activation validates the target before publishing any registrations:
exactly one action-based Console presentation in this same prepared component must
declare that local action. A global ID match cannot authorize a foreign
installation/generation. The app captures that sibling's exact live registration
and action, derives the Command label from the action, and delegates creation to
the Console owner. Context and lifetime belong to the
[application adapter](../../app/README.md#session-console), not catalog parsing.

`PreparedMainContentActionCommandExtension` is another additive behavioral
descriptor under the same version-1 `frontend.extensions` list, with exactly these
required fields:

```json
{
  "kind": "mainContentActionCommand",
  "extensionId": "dev.adele.source-editor.command.open-source",
  "commandId": "dev.adele.source-editor.open-source",
  "mainContentExtensionId": "dev.adele.source-editor.main-content",
  "actionId": "open"
}
```

Registration and Command identities use their public identity types. `actionId`
uses the owning `PreparedMainContentAction.id` semantics: a nonblank string,
preserved without trimming, with no additional ASCII grammar or length bound.
Missing, extra, or wrongly typed fields invalidate only the frontend component.
There is no `label`, `library`, `entrypoint`, context, or authority field, including
Session, Environment, backend-service, execution, retained-data, or file grants.
The catalog validates this descriptor's own syntax, not its target relationship.
Frontend activation requires exactly one Main Content presentation in the same
prepared component with the named `mainContentExtensionId` and local `actionId`,
before publishing any registrations. Another role, installation, or generation
with a matching ID cannot satisfy the reference. The app captures the exact live
sibling registration and action, derives the label from that action, and opens its
existing input presentation rather than executing a separate operation. Input
context, admission, and lifetime remain with the
[Main Content host](../../app/README.md#grouped-main-content); declaration creates
no authority and captured targets never migrate to replacement registrations.

`mainContentVisibilityCommand` declares exactly `kind`, `extensionId`, `commandId`,
`label`, and `mainContentExtensionId`. Its static Command label uses ordinary Command
validation. At activation the target must be exactly one sibling `mainContent`
presentation declaring `rememberedVisibility`. The adapter needs no evaluator
entrypoint and acquires no preference or pane services on behalf of plugin code.

Settings field editors declare `role: 'settingsFieldEditor'` under
`frontend.presentations`. Required fields are `extensionId`,
canonical `package:` Dart `library`, and top-level `entrypoint`. The ID must be
exactly one segment beneath the installation's plugin ID and unique among
its field editor presentations. An invalid descriptor rejects the frontend, not
its independent record declarations. Optional `associatedAccess` is a list of
up to eight distinct `{observe, invokeAssociated}` pairs. Both sides must name
an `id`, positive `majorVersion`, and `serviceId`, for distinct capabilities.
Absence means no access. It is not a `backendServices` or `capabilities` grant;
see [associated access from field editors](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#capture-an-associated-provider-in-a-field-editor).

For saved managed slots, `frontend.presentations` accepts this distinct role:

```json
{
  "role": "settingsCredentialPresentation",
  "extensionId": "org.example.plugin.authentication",
  "library": "package:example_frontend/authentication.dart",
  "entrypoint": "buildStatus",
  "service": "example.authentication",
  "unary": ["readStatus", "change"],
  "stream": ["authorize"],
  "mutating": ["authorize", "change"]
}
```

Only `mutating` is optional; no other keys are accepted. Exactly one managed slot
in this installation's validated record schema must reference the descriptor ID.
The canonical `package:` library URI is bounded to 1024 UTF-16 code units and the
top-level entrypoint to 128. The owning backend `service` is a single service ID
of at most 256 code units. It cannot be the raw `plugin` service, a record apply
service, or another credential presentation's service, even for disjoint methods:
the record ID in each request does not specify the record type or slot. `unary`
and `stream` are explicit arrays of up to 16 local method names each, unique
within and across both. Names match `[A-Za-z][A-Za-z0-9_]*`, at most 128
characters; `shutdown` is reserved. The wire method is qualified by `service`.
`mutating` names at most 16 distinct members of those two lists. It grants no
additional method. Only one such operation at a time, already admitted on a
current baseline, can finish on the original mounted presentation after the
saved record changes. Cancellation and generation retirement still fence it.
Malformed descriptors reject only the frontend. A backend need not be present
to discover a valid descriptor. Neither component declaration grants frontend
access to credentials, storage, or arbitrary backend services.

Form behaviors declare `kind: 'settingsFormBehavior'` under `frontend.extensions`,
with `extensionId`, `library`, and `entrypoint` only. The descriptor admits no
service or Capability opt-ins. Activation validates the operation entrypoint;
the [form host](../../docs/architecture/profiles-and-configuration/records.md#record-form-behavior)
resolves the registration against the exact declaration.

Session accessories declare `role: 'sessionAccessory'`, an `extensionId`,
`location: 'execution-configuration'`, integer `order`, canonical `package:` Dart
`library`, and top-level widget `entrypoint`. The only optional field is
`backendServices`, a duplicate-free service-ID allowlist that defaults to empty.
The entrypoint is checked before frontend registration without executing it.
Registration alone does not display the accessory or bind a backend. A mounted
accessory can read its captured Session ID through the
[interpreted context bridge](../ui/lib/session_accessory_bridge.dart). Declared
channels capture only its exact sibling installation's live backend and default
configuration context, never the presenting strategy's backend. Missing backend
access stays unavailable for that presentation. No Main Content, execution,
Environment, or configuration-context selection grant is part of this descriptor.

Main Content descriptors use `role: 'mainContent'` with required `extensionId`,
integer `order`, `library`, and `entrypoint`, plus exactly one of `initialize` or
`rememberedVisibility`. The latter is an object such as
`{"paneId":"review","title":"Review","defaultVisible":false}`. All three fields
are required; ID and title follow ordinary pane metadata bounds. The extension ID
must be a valid preference owner (at most 255 UTF-16 units). This form disallows
collection actions, finite operations and their hooks, retained data, native code
editors, and operation-scoped Environment text files. Pane grants remain independent.
See [visibility ownership](../../docs/architecture/plugin-system/main-content.md#remembered-visibility).
Optional
`sessionExecution` defaults to false, `backendServices` is a duplicate-free
required service-ID allowlist defaulting to empty, and `strategyAffinity` is `independent`
by default or `owningBackend`. There is no strategy selector, role-level `displayName`, or
stock pane-kind enum. `library` is a canonical `package:` Dart URI; `initialize`
and `entrypoint` are top-level identifiers. `PreparedMainContentPresentation` is
data-only and remains Flutter/eval-independent. The initializer reads captured
Session/Environment identity data and may open an initial collection; it receives
no execution, backend, file, rich-document editor, or source-display consumer
services, including when the descriptor requests them. Identity context is independent of descriptor grants
and provider readiness; its API belongs to the
[UI bridge map](../ui/README.md#interpreted-bridges).
The content entrypoint renders each admitted pane in its own runtime.

Additional Main Content fields are explicit opt-ins:

| Field | Meaning / default |
| --- | --- |
| `sessionFeedback` | Boolean, false by default. Requests pane-only host-mediated feedback acceptance, explicit lookup, and receipt-targeted ordinary Run scheduling for the captured canonical Session. Missing support leaves the pane available; no initializer, input action, or finite operation acquires this permission. |
| `optionalBackendServices` | Empty by default; immutable service-ID allowlist, duplicate-free and disjoint from `backendServices`. Requests pane-only access to the exact sibling backend without making its availability a pane prerequisite. Uses the same service-ID validation and is rejected on other roles and behavioral extensions. |
| `capabilities` | Empty by default; immutable, duplicate-free `CapabilityKey` allowlist for context-free calls, encoded as `[{"id": "org.example.read", "majorVersion": 1}]`. Each entry accepts only those fields and uses the public Capability identity and positive-integer major-version validation. Different majors of the same ID are distinct keys. |
| `environmentReadCapabilities` | Separate empty-by-default immutable `CapabilityKey` allowlist, with the same encoding and strict validation as `capabilities`. Requests pane-only contextual unary calls with an operation-scoped Environment read grant; it does not enable context-free access or any other Environment service. |
| `environmentBufferedProcessCapabilities` | Separate empty-by-default immutable `CapabilityKey` allowlist with the same strict validation. Requests pane-only semantic Capability calls with buffered-process authority, also requiring the selected provider's explicit opt-in. It grants no direct EVC process API or read authority. |
| `actions` | Empty by default; unique local `id`, `label`, and widget `entrypoint` for each host-chrome input action. |
| `operations` | Empty by default; finite operation keys mapped to top-level entrypoints in the same `library`. |
| `closeOperation`, `exitOperation`, `displaySourceFileOperation` | Optional keys naming declared operations for pane close, reversible application-exit preflight, and public source-file display. |
| `canRequestSourceDisplay` | Strict boolean, false by default; requests pane-only consumption of the public source-display point, not a provider registration or direct file/editor access. |
| `canInspectSessionContent` | Strict boolean, false by default; requests explicit opening of a semantic occurrence from a mounted pane in its captured canonical Session. Independent of execution and backend grants; unavailable to initializers, input actions, and finite operations. |
| `retainedData` | False by default; requests copied contribution-owned records retained independently of attachment. |
| `nativeCodeEditor` | False by default; requires `retainedData` and requests supplied-text native editor ownership, not filesystem access. |
| `richDocumentEditor` | Strict boolean, false by default; requests presentation-owned rich-document editors from supplied Markdown only in mounted panes. Requires no retained data, backend, execution, or file grant. |
| `environmentTextFiles` | False by default; requires nonempty `operations` and requests the separate Environment read/replace bridge only for finite operations with captured Session context. |

Both Capability allowlists require neither an owning backend nor a currently
present provider, including for frontend-only installations. They are independent
data-only requests, not provider advertisements or live bindings; the same key may
appear once in each list. Other presentation roles and behavioral extensions reject
these fields. Initializers, input actions, and finite operations receive neither
path, even when the Main Content descriptor requests them. Contextual resolution
and per-request authority validation belong to the application host, not catalog
parsing; the [public UI bridge](../ui/README.md#interpreted-bridges) exposes only
presentation-local handles and unary calls, with no host tokens or routes.

`canRequestSourceDisplay` is independent of `displaySourceFileOperation`: the former
requests consumer access, while the latter names the provider's declared finite
operation. Neither implies the other. Consumer access requires no operations,
retained data, native editor, Environment-file permission, Capability allowlist,
execution, or owning backend. Omission means false; null and nonboolean values are
rejected, as is the field on other roles or behavioral extensions. Serialization
includes its explicit boolean value. Stock [Diff Viewer](../../plugins/diff_viewer/README.md)
opts in as a consumer; Source remains the separately registered provider.
Only a mounted pane receives the host resolver callback, never initialization,
input actions, or finite operations. The declaration grants no authority by itself;
canonical context, resolution, and completion checks belong to
[Main Content hosting](../../docs/architecture/plugin-system/main-content.md#main-content-source-display).

`PreparedMainContentPresentation.toJson()` serializes both allowlists separately,
preserving declared order and copying mutable collections. It includes explicit
defaults and omits absent operation hooks, so the installed descriptor roundtrips
through the same strict parser without granting additional access.

`richDocumentEditor` is independent of `nativeCodeEditor` and `retainedData`.
Omission means false; null and nonboolean values are rejected, as is the field on
other presentation roles or behavioral extensions. Serialization includes its
explicit boolean value. Only admitted mounted panes receive the existing public
rich-document bridge, never initializers, input actions, or finite operations.
Each bridge captures that exact presentation/runtime; editor handles do not move
to another pane, Session attachment, or replacement generation. Explicit release,
presentation failure/disposal, pane departure, registration/frontend retirement,
and exit retention dispose the bridge-owned editors without a substitute editor.
This is not retained-document or durable storage authority. Native ownership and
the Markdown boundary belong to the [application host](../../app/README.md#native-rich-document-editor).

Hooks cannot name undeclared operations. Actions and operations are immutable
metadata, not stored evaluator callbacks. Exit operations need no mounted pane and
receive no Session context or Environment grant. These fields do not imply Session
execution or owning-backend services, and the host still validates each scoped
grant. Manifest version remains 1.

Normal frontend bootstrap validates initializer, pane, action, and operation
entrypoints, then registers through the existing catalog/extension-registry path.
Discovery and registration do not open
panes or acquire native editors. The role requires no backend process by default.
Requested services are pane-scoped and require an actual host binder, exact live
registration/installation ownership, and validation of any captured execution
controller and owning-backend strategy origin. Metadata alone grants no authority.
Missing required services fail that pane without blocking independent groups or
canonical navigation. Optional backend access instead captures the same exact
installation/context/generation or remains inert when the backend is missing or
failed. It does not weaken required services or owning-backend affinity, resolve a
strategy by itself, or retry against a later generation. The public owning-backend
channel and safe settlement are unchanged; a declared route does not establish
service health, which only a successful semantic operation can establish.
Optional native bindings and short-lived initialization
belong to the [application host](../../app/README.md#grouped-main-content), while the public
[UI contract](../ui/README.md#grouped-main-content) owns collection operations.

Console descriptors use `role: 'console'` with required `extensionId`, `library`,
`entrypoint` (content presentation), and `actions`. Each action has `id`, `label`,
and its own operation `entrypoint`; action IDs must be unique within the descriptor.
Libraries are canonical `package:` Dart URIs and entrypoints are top-level
identifiers. Strategy/backend-affinity fields and role-level `displayName` are
not part of this role. Optional `readOnly` defaults to false. With `readOnly: true`,
`actions` must be empty and optional `backendServices` declares a duplicate-free
service-ID allowlist; a nonempty backend allowlist is rejected for action-based
console descriptors. Optional `keepAlive` defaults to false and is accepted only
for the read-only prepared path when true. It opts visited content into the host's
bounded current-Session presentation working set, not continuing foreground
interaction authority. Read-only content is admitted through declared presentation
targets, not a creation action or implicit execution grant.

A frontend-only installation can contribute independently to the shared host
console, without an owning backend. App activation validates
both operation and content entrypoint presence before registering the contribution;
actual invocation/rendering may still fail. Content/resources are not created by
discovery or activation. The public [console contract](../ui/README.md#shared-console)
owns composition and lifetime; this package supplies data-only metadata, not UI or
terminal policy. Manifest version remains 1.

Task Browser descriptors use `role: 'taskBrowser'` and require only `extensionId`,
`displayName`, `library`, and `entrypoint`. They have no strategy or backend
affinity: `strategyId`, `strategyAffinity`, `backendServices`, and `hostAdapter`
are rejected for this role. A frontend-only installation needs no backend or shared
host process to register the contribution. Project-scoped browser actions are
mediated by the app's public-UI bridge implementation, not runtime backend routing.

Stock Chat uses `mainContent`, ordinary order 100, explicit
`richDocumentEditor: true` and `sessionExecution: true`, an allowlisted Chat service,
and `owningBackend` affinity. Its initializer decides
applicability; runtime does not know Chat identities or service semantics. There is
no separate Session presentation descriptor or reserved strategy slot.

Stock [Source Editor](../../plugins/source_editor/README.md) is a frontend-only
`mainContent` installation with retained data, native editor, and finite Environment
operations explicitly enabled, without execution or owning-backend grants. Its
`mainContentActionCommand` references its existing `open` input action; it does not
invoke `display` directly or duplicate the action label/entrypoint. Its descriptors
remain in the build-side
[`stock_frontend_descriptors.dart`](../../tools/stock_frontend_descriptors.dart),
not a runtime Source policy table.

`PreparedSessionContentInspection` uses `role: 'sessionContentInspection'` with
required `extensionId`, `contentKind`, `library`, and `entrypoint`.
`contentKind` is a namespaced public semantic ID bounded to 128 ASCII characters;
`library` is a canonical `package:` Dart URI and `entrypoint` a top-level identifier.
Optional `backendServices` defaults to an immutable empty service-ID allowlist;
duplicates, invalid services, wrong types, and all foreign fields are rejected.
There is no strategy, execution, Environment, Console, or producer-affinity field.
`toJson()` preserves this exact declaration, including the explicit empty allowlist.
The Main Content opening opt-in is separate and is rejected on this role.

Frontend activation registers a presenter independently of any backend. Selection
matches the exact semantic kind, not the producing plugin. A card captures that
registration and an optional exact-installation owning-backend route, including
absence, without strategy materialization. The declared services must be
retrieval-only; service allowlisting is not method-level effect enforcement.
Interpreted code receives only read-only occurrence/Session facts through the
[UI bridge](../ui/README.md#session-content-inspection). Presentation-only EVC
decode/entrypoint failures remain local to the view, as for activity roles.

Tool activity descriptors use `role: 'toolActivity'` with `toolId`, `library`,
`inspectionExtensionId`, `compactExtensionId`, `inspectionEntrypoint`, and
`compactEntrypoint`. Optional `backendServices` and `consoleExtensions` default
to empty immutable lists and reject duplicates. They contain service IDs and
console Extension IDs respectively. These allowlists apply only to rich Inspection:
compact hosting receives neither owning-backend access nor console-opening access.
An allowed console target must additionally belong to the same exact installation
and frontend generation as the requesting presentation; an ID in metadata is not
proof of a live binding. Tool activity descriptors have no strategy affinity.

These descriptor families use existing public identity types without importing
Flutter, `adele_ui`, eval, or concrete plugins. Strict role/kind-specific fields describe executable
ABI/preparation data, not profile or activation state.

Unconfigured, missing, or empty roots succeed empty. Malformed/unreadable
installation envelopes produce installation-wide issues and are excluded. An
invalid component instead records `PreparedPluginCatalogIssue.component` as
`PreparedPluginComponent.backend` or `.frontend`, omitting only that component
while retaining the installation and healthy sibling. Invalid roles, kinds, or
descriptors invalidate the frontend component. Readable valid identities are reserved before
the remaining validation; duplicate PluginIds exclude all conflict members,
including otherwise invalid manifests, without version selection. Schema failures
instead use their settings- or records-specific issue discriminator described
above. Root I/O failures propagate instead of looking empty.

File confinement and existence do not establish executable EVC correctness.
Flutter-side `PreparedFrontend.load` reads immutable bytes once per generation.
The Flutter bootstrap then validates behavioral bytecode and descriptor entrypoint
presence before registration, intercepting runtime execution before initializers
or plugin code run and installing no native picker authority. Invalid behavioral
code fails only that frontend attempt. Console and Main Content descriptors also
receive the entrypoint validation described above. For other presentation-only roles,
decoding/entrypoint failures, including readable corrupt bytecode, stay per-view.
The pure-Dart catalog neither decodes nor links frontend code.

The app separately owns the policy of attempting all discovered valid components.
Its backend bootstrap publishes this same catalog before backend startup, and
window-owned `ApplicationFrontendBootstrap` consumes it on the existing extension
registry. There is no second discovery root/catalog or registry. No valid backend
components means no host process, even with invalid host paths; frontends remain
independently activatable. Profiles are unimplemented participation policy, not
descriptor metadata. See
[`app/README.md`](../../app/README.md#normal-backend-startup) for bootstrap ownership.

Project selector descriptors name the provider for backing preparation, not a
capability advertisement. Every prepared selector requires a capability
registration from its exact ready owning backend; there is no optional affinity
enum. The app joins frontend and backend through the same
`PreparedPluginInstallation` and exact registration ownership, not `PluginId`
matching. Activation can still be independent while an opening operation needs
both components. See [selector ownership](../../docs/architecture/plugin-system/presentation.md#project-selector-ownership).

Local Directory combines an interpreted selector and an AOT Project provider.
Its app-native picker bridge remains distinct from generated provider RPC,
backend host-invocation contexts, and Session/Environment authority. Headless
durable callers supply a known source and exact provider binding without a
selector. Development callers may explicitly use volatile Project construction;
neither path makes `AdeleRuntime` statically activate a stock plugin.

## Ready Registrations

Backend-owned `capabilityExposures` travel on the existing isolate-ready and host
`pluginReady` path and are retained on the exact connection. Omission means zero
capabilities.
[`PluginCapabilityActivation.registerAdvertised`](lib/src/capability_runtime.dart)
delegates to existing `register`, using connection-owned plugin identity and
generation-bound contexts.
Registry validation, partial-registration rollback, termination retirement, and
stale-binding semantics remain unchanged; installed metadata never registers a
provider. See
[From readiness to registration](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#from-readiness-to-registration).

`AdeleCapabilityExposure.association` optionally names one direct sibling provider.
`PluginCapabilityExposure` carries the same declaration into `register`; both paths
register normally, then resolve references once against actual owned registrations.
The target must be live, match the declared Capability/major/Provider ID, and belong
to this activation attempt. Forward references work; missing, foreign, self, or
already-associated targets fail `InvalidProviderRegistration` with existing rollback.
The resulting exact binding pairs remain private to `PluginCapabilityActivation`,
not a second registry or additions to semantic descriptors.

`associationFor(binding)` checks exact ownership and both registrations' liveness,
returning the captured target or null for a live foreign/unassociated binding.
`resolveAssociatedProvider(capability, associatedWith: binding, providerId: ...)`
requires a live owned anchor and selects only exact-associated registrations using
the registry's existing order. Explicit ineligible/unavailable selection fails with
`ProviderUnavailable`; no default candidates means `CapabilityUnavailable`.
`PluginBackendActivation` delegates both APIs. No target is looked up again by ID
after activation, so retirement and replacement cannot revive an association.
Context-free source invocation is not disabled merely because its association
becomes unusable. These are host-side eligibility APIs, not invocation grants; see
the [provider association rules](../../docs/architecture/contracts-and-capabilities/provider-routing.md#provider-associations).

`AdeleCapabilityExposure.environmentBound` and `PluginCapabilityExposure.environmentBound`
are false by default and cannot accompany an `association`. True is an explicit
independent host-bound Environment declaration, not host authority or an Environment
provider selector. `isEnvironmentBound(binding)` on both activation types checks
exact live ownership and the retained declaration, never semantic ID equality.
Application contextual selection may pair such a registration with another
backend's Environment materialization. Runtime adds no second provider registry or
domain adapter; the application owns selection policy and operation authorization.

Both exposure types carry immutable `environmentHostServices`, defaulting to an
empty list. The closed `AdeleEnvironmentHostService` identities are `read` and
`bufferedProcess`; unknown wire values and duplicates fail validation, and
`bufferedProcess` requires `environmentBound`. `allowsEnvironmentHostService`
checks only explicit declarations against the exact live owned registration.
Retirement removes its declaration; same-ID replacement cannot inherit it.
Advertising grants no service or token, and infrastructure access is unchanged.
Existing G1 read admission does not require the new list; buffered-process
admission does. The application checks the already-selected provider rather than
filtering selection by permission or falling back to another provider.

`retireProvider(binding)` on the capability/composite activation closes one exact
live owned registration through its existing registration group. It rejects foreign
and stale bindings, fences retirement observers synchronously, and preserves the
connection, generation infrastructure grant, and sibling registrations. Associated
selections become stale if either side retires; this API never looks up replacement
providers by ID.

### Capability Groups

`PluginBackendActivation` delegates group lifecycle through its one existing
`PluginCapabilityActivation`, not a second registration owner. Dynamic members are
visible through `ownsProvider`, association selection, and Environment declaration
checks just like ready registrations. The host API is:

- `adoptAdvertisedCapabilityGroup(expected: ...)` captures an association-closed
  subset of the original ready registration occurrences, preserving all existing
  bindings. Full exposure metadata must match, including routes, rank, associations,
  and Environment declarations; foreign, stale, duplicate, and already-adopted
  occurrences are rejected. Matching IDs from later publications cannot be adopted.
- `publishCapabilityGroup(exposures: ...)` publishes a new self-contained group.
- `replaceCapabilityGroup(expected: ..., exposures: ...)` validates the complete
  replacement before retiring a healthy old group, then returns a **new** group
  incarnation. Collision preflight includes unavailable registered providers and
  exempts only the exact old occurrences.
- `retireCapabilityGroup(group)` retires only that incarnation. Repeated or delayed
  old retirement cannot affect a replacement with the same semantic IDs.

`PluginCapabilityGroup` has private owner/member identity and exposes `isRetired`.
Individual `retireProvider` remains exact and leaves siblings callable, but makes
its containing group stale for replacement; group retirement can still finish its
remaining members. Group operations do not revoke generation infrastructure,
extensions, independent groups, or the backend connection.

Asynchronous group mutations serialize per activation. Generation retirement is
not queued: it immediately fences admission and every acquired registration, then
joins cleanup and pending mutations. Registration acquisition joins generation
cleanup before yielding; commits and asynchronous continuations recheck liveness.
All members are fenced before retirement observers run, so reentrant observers
cannot invoke an unretired sibling or redirect delayed cleanup to new occurrences.
Failures after old retirement roll back only newly acquired registrations and never
revive old bindings. This is coherent rollback, not invisible registry transactions.

The activation retains only live cleanup/declaration inventories and one termination
listener, not one listener or historical inventory per replacement. The direct
native `register` path intentionally retains lazy exposure iteration and partial
registration rollback; dynamic group publication adds eager preflight using the
same exposure and association validators. These APIs add no permission system,
configured-provider policy, or route-dispatcher cleanup. The application owns any
public mediation, and backend-local routes settle their admitted work separately.

### Extension Registrations

`extensionExposures` follows the same path using public `AdeleExtensionExposure`;
omission means zero extensions. `PluginExtensionActivation.registerAdvertised`
selects a host `RemoteExtensionAdapter` by extension-point ID and registers its
exact-generation proxy in the existing `ExtensionRegistry`.
`RemoteExtensionAdapterRegistry` is an internal host adapter facility, not another
contribution registry or a plugin-facing API. Unsupported points, invalid
point-specific metadata, and collisions fail activation with exact rollback.

Standalone capability/extension registration failure rolls back only that attempt's
registrations, preserving infrastructure and other owners on the same connection.
Their `retire()` methods likewise remain registration-local. Their `close()` methods
instead synchronously revoke generation infrastructure before invoking retirement
or awaiting cleanup, then close the connection.
Capability and composite activation close also attempt connection shutdown after
[grouped retirement](../capabilities/README.md#semantics) failure. Cleanup reports
the first failure with its original stack; a later cleanup failure does not replace
it. Their rollback handlers retain the triggering activation failure rather than
replacing it with secondary cleanup failures. Repeated retirement does not rerun observers or affect
replacement registrations.

`PluginBackendActivation.registerAdvertised` coherently owns both capability and
extension phases. It passes `beforeRollback: connection.revokeInfrastructureContext`
to both helpers so fatal generation rollback revokes before helper cleanup starts.
Failure rolls back both phases and closes that attempt's connection;
retirement synchronously revokes generation infrastructure and removes both sets
before awaiting adapter cleanup or connection close. Local failure and later
termination do not remove unrelated registrations or replacements. The app supplies
the context-free Command, inference-source, model-tool, and orchestration-strategy
adapters; runtime owns none of those points' metadata or composition rules.

The [Command adapter](../core_extensions/README.md#remote-commands) uses local
`RemoteExtensionContext.validate` for synchronous availability and its captured
`channel` for generated invocation, not `RemoteExtensionContext.invoke` or an
operation-scoped grant.
There is no availability RPC or late registration-liveness check after admission.
Backend-only installations register through this same activation path without
prepared frontend descriptors; the application palette consumes the ordinary
registry and its membership changes.

`PluginBackendActivation.ownsProvider` delegates to
`PluginCapabilityActivation.owns` and generic capability registration `.owns`
checks. This proves the binding belongs to that activation's exact registration;
semantic provider/plugin IDs alone cannot establish ownership. Liveness is
validated separately from registration identity. The application uses this for
prepared Project selector/provider pairing, without adding a stock-provider table
or another registry to runtime.

`RemoteExtensionContext.onRetire` registers adapter-owned async resource cleanup
and returns a detach callback. Retirement immediately revokes invocation authority
and removes registrations, then drains all registered cleanup. A resource detaches
only after its cleanup settles, so concurrent retirement joins an already-started
release. Cleanup must use captured authority-free routes, not open new invocations
through a stale context. Explicit retirement retains cleanup failures; termination
observers do not create unhandled asynchronous errors.

The runtime knows no Git/OpenAI/Chat/AGENTS.md/Search/Filesystem/Command source paths, credential
schemas, or stock exposure tables. Startup argv is opaque plugin input. Profiles/enable-disable
management, version solving, watching, and hot upgrade remain deferred.

## Own-Backend Requests

`OwningBackendChannel` is a presentation-local unary/server-streaming channel over
one captured `PluginBackendConnection`, `ConfigurationContextId`, and explicit `backendServices`
allowlist. It validates the presentation and owning activation before dispatch
and after asynchronous settlement, snapshots request/response data, and rejects
undeclared services. It exposes no PluginId or configuration selector and never
re-resolves a replacement connection. Missing, retired, or mismatched ownership
fails explicitly; this is not capability-provider selection or general symmetric RPC.

`PluginBackendActivation.extensionOrigin` obtains a remote contribution's origin
from exact registration ownership, not extension IDs, contribution value identity,
or discovery-wrapper identity. The host uses that internal provenance to enforce
`strategyAffinity: 'owningBackend'` when binding services for a contributed pane.
The service binder validates the Session strategy and any retained controller's
captured binding against the installation's actual backend registration; Run
materialization retains the selected exact binding. Core Session creation instead
uses the orchestration registry independently of frontend metadata.
Matching semantic IDs alone cannot join one backend's Session state to another
backend's execution. Origins and connection objects are not plugin-facing metadata.

The public interpreted adapter lives in `adele_ui/owning_backend_bridge.dart`;
generated plugin clients use it without importing this internal package. Frontend
startup remains independent of backend startup. Registration availability does not
promise that a view's own-backend service is ready, and failure has no native or
in-process fallback.

Generic Inspection and read-only console composition captures the exact
installation's backend and its default configuration context without resolving a
strategy. A Main Content pane with explicit owning-backend affinity supplies the
validated strategy origin described above. Neither route creates host-invocation
authority. A rich Inspection retains canonical facts when backend observation is
unavailable. A retained read-only console keeps its captured channel across view
remounts; each fresh view gets a new revocable adapter, never a new backend lookup
for the old content. These lifetimes are app-owned; this package supplies the
exact channel and metadata, not console state, plugin DTOs, or rendering.

`stream` is lazy and single-subscription, snapshots data, revalidates on delivery,
and forwards pause/resume/cancel to the captured transport. Owners with a lifetime
narrower than the connection supply `observeOwnerRetirement`; composite backend
activation provides detachable `onRetire` observation. Retirement cancels even an
idle or paused stream before awaiting bounded cancellation. The app bridge owns
presentation-local cancellation/fencing, independently of backend work. Capturing
a channel does not require a Session strategy or create execution authority.

## Operation-Scoped Host Calls

Both host and plugin-backend protocols are version 1 with exact protocol-version
matching. Before the first release, unstable wire changes may retain that version;
rebuild prepared artifacts as a coherent set, without compatibility for prior
development artifacts. See the
[transport version policy](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy).
`PluginBackendConnection.openHostInvocation` grants an opaque secure
per-operation context with an explicit service-dispatcher allowlist on that exact
connection. `RemoteExtensionContext.invoke` brackets the operation and revokes it
in `finally`, on registration retirement, and on connection shutdown/termination.
Revocation settles pending host calls without awaiting arbitrary service code.

`PluginBackendConnection.bindHostInvocation(channel: ..., invocation: ...,
validate: ...)` returns a request-only `AdeleRequestChannel` for exactly one unary
request attempt, including failed attempts. It accepts only an existing configured
channel from that identical connection and an actual live `PluginHostInvocation`
owned by it, never caller-supplied route strings or a token. The captured
configuration context and service remain unchanged; only this request carries an
optional top-level `hostInvocationContext`, outside the semantic payload. Ordinary
channels carry no such metadata and retain their existing admission/settlement
semantics. Streams and repeated use are not supported by the contextual channel.

The caller proves activation ownership with `PluginBackendActivation.ownsProvider`
and retains the binding's existing `requestChannel`, rather than joining semantic
IDs. The supplied `validate` callback checks retained selection/registration state
before dispatch, synchronously at terminal-response receipt, and on both successful
and failed asynchronous settlement. Runtime checks invocation and connection
liveness before dispatch and before revocation at receipt, and still checks
connection liveness after awaiting the result. The caller
owns exact registration-retirement subscriptions and synchronously closes the
invocation on retirement and in `finally`, including when no request was made.
A correlated terminal response closes its invocation synchronously before Future
publication, fencing even a reverse request in the same decoded stdout batch.
Consumed requests also close on failure paths without a response, so caller-side
continuation cannot extend backend authority. Binding a
channel does not transfer dispatcher cleanup, cancel admitted backend work, or
re-resolve a replacement. The backend must explicitly opt its service into
contextual unary dispatch; see
[`adele_plugin_backend_support`](../plugin_backend_support/README.md).

`RemoteExtensionContext.invokeStream` supplies the same operation ownership for a
host-to-backend stream. It is single-subscription and lazy: neither the context nor
the operation starts before listen. Authority is revoked on done, first error,
cancellation, or exact registration/connection retirement, before awaiting producer
cancellation. Retirement also fails idle or paused streams. Pause/resume propagates
to the producer; late events cannot revive authority or migrate to a replacement.
Owned reverse streams are cancelled when their invocation is revoked. Revocation
is immediate; bounded cleanup cannot prolong authority while producer cancellation
is pending.

Adapters can pass `observeBindingInvalidation` to connect a captured dependency's
retirement to this same stream lifecycle. Observation starts only on listen and
detaches on every settlement path. Invalidation supplies the adapter's typed error,
revokes authority, cancels the outer producer, and settles even when no reverse
host call is active. This hook carries no service or authority-selection data.
The model-tool host uses it for exact Environment shell-provider retirement.

`hostRequest`/`hostResponse` reuse the same isolate ports and framed shared host.
Unary requests and stream openings require `hostContextKind: 'invocation'` and
opaque `hostContext` in the generic reverse envelope. Semantic operation payloads
still use `hostInvocationContext`; those domain fields are not renamed.
The shared host stamps connection generation and plugin identity from the owning
isolate, and the runtime validates generation, invocation liveness, and the service
allowlist before dispatch and after settlement. Late responses cannot migrate to
a replacement. Semantic Session/Run identifiers do not confer authority.
Generated dispatchers preserve declared failures; the app captures canonical
inference-source context or a materialized tool's coherent Session-bound
read/mutation/process facets. The unchanged authorized read service's no-argument authority
query and file/directory reads cannot select a different Environment. Separate
generated `AuthorizedEnvironmentMutationService` supplies only create-new,
conditional replacement, and conditional deletion, with no authority query,
authority-selection IDs, or process methods.

Reverse server streams reuse the same ports and framing with exact-generation
routing, lazy opening, and one-item credit. Pause/resume controls further producer
advancement; cancellation reaches the producer without granting new authority.
The allowlist and invocation liveness are checked for streaming as well as unary
calls. Separate generated `AuthorizedEnvironmentProcessService` supplies exactly
`runForegroundProcess(EnvironmentForegroundProcessRequest request) ->
Stream<EnvironmentProcessEvent>` over the captured process facet, with no authority
query or authority-selection IDs. Process DTOs and declared failures remain owned
by `adele_environment`.

For remote model tools, exposure `hostServices` declares maximum captured
dependencies; each descriptor's required `executionHostServices` must be an exact
allowed subset. The app adapter validates these point-specific declarations and
all captured exact bindings, not this package. Materialize/validation receive no
token and description receives pure identity data. Only execution after
policy/approval receives a fresh stream-lifetime token whose allowlist contains
exactly that descriptor's services. Filesystem read execution cannot acquire
mutation or process authority through the contribution's broader dependency list;
Search execution is read-only and Command execution is process-only. Captured
facets must share Session/Environment identity, with no re-resolution or authority
chosen by transported IDs. Revocation does not roll back in-flight effects.
See [remote model tools](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools).

Remote orchestration uses only unary calls. The app opens a fresh invocation per
start/resume with the orchestration execution-host service as its sole allowlist
entry. Execution-scoped snapshot/proposal handles may survive an approval pause
as data identity, never as invocation authority. Approval is captured by the host
for one resume. The app adapter owns handle tables, native lifecycle settlement,
and draining admitted host mechanics after revocation; runtime adds no strategy
semantics or general object-handle facility. Materialization and release have no
host invocation. See
[remote orchestration](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-orchestration-strategies).

Plugins use public `adele_plugin_backend_support`, not this package, for their
request/stream-channel multiplexer. This is operation-scoped unary and server-streaming
access, not general symmetric RPC, client/bidirectional streaming, ambient callbacks,
cancellation of arbitrary host code, or a sandbox. Installed manifests remain version 1.

## Generation Infrastructure

`PluginBackendHost.startPlugin(createInfrastructureServices: ...)` optionally
accepts a synchronous factory from the actual `PluginBackendConnection` to an
explicit `Map<String, AdeleBackendDispatcher>` allowlist. The runtime snapshots
that map and issues one fresh opaque `hostInfrastructureContext` in the shared-host
start frame and backend bootstrap message, even for an empty allowlist or zero
advertised contributions. The bootstrap field is required and nonempty on the
current protocol-v1 wire; there is no missing-field compatibility path.

Infrastructure calls use the same reverse transport, correlation, pending-call,
and streaming machinery with `hostContextKind: 'infrastructure'` and `hostContext`.
The infrastructure grant and operation grants have separate lifetime stores:
cross-kind tokens, foreign generations, and undeclared services fail closed.
There are no default services, implicit execution/model/tool/Environment grants,
domain-specific dispatchers, or provider discovery in this package.

Capture `connection.validateInfrastructureContext` in each supplied service and
call it at service entry, not just in transport routing: generated dispatchers may
queue an admitted call behind an earlier one until after revocation. Services own
any additional domain and asynchronous-settlement validation. Dispatchers and their
cleanup remain factory-caller-owned; revocation is not rollback of started effects.

`connection.revokeInfrastructureContext()` is synchronous and permanent. Composite
backend activation retirement and fatal rollback revoke before asynchronous cleanup;
standalone activation close, startup failure, stop/close, termination, and host close
also revoke. Standalone registration-local rollback and `retire()` do not revoke
the generation grant. Pending unary calls and streams settle without waiting for
arbitrary service cleanup. Completing
an operation or retiring an individual extension does not revoke infrastructure.
A replacement connection receives a new token; retained tokens/channels never
retarget. Tokens are live authority, not serializable durable identity or reusable
configuration, and must not be persisted. Plugins bind them through
`AdeleHostRequestMultiplexer.bindInfrastructure`, not a symmetric RPC or ambient
callback system.

`connection.onInfrastructureRevoked(observer)` lets a supplied service synchronously
retire its own generation-local bookkeeping after the exact grant has been fenced,
before asynchronous cleanup. Registration requires a live infrastructure context;
the returned detach callback is idempotent. Revocation drains observers once, and
observer failures report to their registration Zone without interrupting remaining
observers or transport cleanup. This does not transfer dispatcher ownership to the
runtime. The app's [backend Capability mediator](../../app/README.md#backend-capability-consumption)
uses it to release consumer handles, separately from provider registration lifetime.

## Maintenance And Limits

Backend AOT snapshots run in separate isolate groups within one shared child
`dartaotruntime` host, not directly in Flutter. Generated unary and server-streaming
requests retain exact connection-generation, configuration-context, and service
routing.

Maintained [package tests](test/) cover framing, connection lifecycle, prepared
catalog validation, and capability/extension activation and retirement. The app's
[real-AOT remote inference suite](../../app/test/core/remote_inference_context_integration_test.dart)
covers scoped authority, declared failures, pending-call cleanup, and
exact-generation source retirement. See
[inference hosting](../../app/README.md#orchestration-hosting) for the integration
boundary and focused maintenance command.

The prepared startup catalog is narrower than an installer, profiles, packaging,
or production lifecycle, which remain deferred.
