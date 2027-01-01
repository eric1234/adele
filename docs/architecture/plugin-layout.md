# Plugin Source and Installation Layout

Role: Canonical architecture

Implementation status: Partial

| Representation | What it establishes |
| --- | --- |
| Authored source | The plugin's identity, declarations and implementation. Source packages are not activation units. |
| Preparation/build | Artifacts for a particular source and toolchain. Compiling a component is not assembling an installation. |
| Prepared installation | The components a host can attempt and the data it can discover without executing plugin code. |
| Live activation | A particular component generation. Only contributions admitted by the host enter live registries. |

## Source and preparation

Source is the canonical distribution form. The semantic `PluginId` is independent
of directory, Dart package, display name and artifact path. A release version is
neither an exact build identity nor a live generation. See [ADR 0010](../adr/0010-plugin-identity-differs-from-dart-package-identity.md).

A plugin may supply a backend, a frontend, both or neither. There is no required
source tree. If the implementations share transport declarations, they depend on
a deliberate pure-Dart contract, **not on one another**. Depending on a public
contract does not require its owner's implementation to be active. This is the
separation behind [ADR 0003](../adr/0003-separate-contract-frontend-and-backend-packages.md),
not a requirement to ship three packages. See [plugin dependencies](dependency-rules.md#plugin-dependencies).

Preparation may know the source tree; normal activation must not need it or
compile on demand. Today backend AOT snapshots and interpreted frontend EVCs are
component artifacts. Generated transport is an intermediate input to compilation,
not an installed executable component or the authoritative contract.

The two manifests answer different questions:

- **What should the builder compile?** The reference [`adele_plugin.yaml`](../../plugins/workspace_demo/adele_plugin.yaml)
  is input to [`DevelopmentPluginBuilder.prepareBackend`](../../packages/plugin_builder/lib/src/development_plugin_builder.dart).
  Its development build pointer is not an installation or activation. Stock
  preparation uses selected sources rather than requiring that manifest everywhere.
- **What did preparation install?** `adele_plugin.installation.json` describes
  identity, components and hosting metadata, not source locations, dependencies,
  user settings, Profile state, configured instances or live backend exposures.
  For the checkout assembler see [`publishStockPluginInstallation`](../../tools/backend_artifacts.dart);
  for the build procedure see [desktop artifacts](../development/toolchain/desktop-artifacts.md).

## Prepared installation snapshot

Backend and frontend owners share one deterministic startup catalog. It captures
parsed declarations, component locations and discovery issues, **not** immutable
artifact bytes, an atomic filesystem snapshot or live registrations. Current
discovery reads immediate child installations without watching the root. Zero
installations is valid; an unreadable root is not evidence of zero plugins.

| Validation boundary | What a failure means |
| --- | --- |
| Installation | An invalid envelope or identity can exclude the installation. Duplicate semantic IDs exclude **all** conflicting installations; version and discovery order do not break ties. |
| Referenced files | The manifest, executable artifacts and declaration assets must resolve to regular files inside that installation. Artifact and schema references are installation-relative; neither traversal nor a symlink may escape, even to a sibling installation. Existence does not establish loadability, readiness or compatibility. |
| Executable component | Reject the whole invalid backend or frontend, not an otherwise healthy sibling. Neither is required. A metadata-only installation can publish declarations but starts nothing. Later component-local activation failure also need not retire its sibling; this does not isolate a shared host failure. |
| Settings and named records | These data-only schemas have their own versions and need neither code nor each other. Reject a bad schema as a unit; keep healthy schemas and components **unless they depend on the rejected declaration**. |

Record types and scalar settings belong to the installation's `PluginId`; the
schema cannot choose an owner. Aggregation rejects conflicting IDs or inconsistent
labels for a shared collection; grouping is not ownership. Record fields keep
their declared order and use shared scalar validation without becoming setting
IDs. Declarations are not configured values, Settings UI visibility, provider
activation or credentials.

An unsupported manifest version fails at the envelope; unsupported descriptor
kinds fail at the component. A schema version is neither a Capability major nor
a promise of [wire compatibility](contracts-and-capabilities.md#transport-version-policy).
Development artifacts must be rebuilt together after wire changes even when
protocol versions have not changed.

For a format change, start with [`PreparedPluginCatalog.discover`, `PreparedPluginInstallation` and the descriptor types](../../packages/plugin_runtime/lib/src/prepared_plugin_catalog.dart).
The [catalog tests](../../packages/plugin_runtime/test/prepared_plugin_catalog_test.dart)
cover component isolation, identity conflicts and filesystem confinement; the
[settings](../../packages/plugin_runtime/test/prepared_settings_schema_test.dart)
and [record schema tests](../../packages/plugin_runtime/test/prepared_records_schema_test.dart)
cover declaration ownership and dependent failures.

### Backend consumption declarations

Backend requests default to no access and are independent of frontend requests:

- **Capabilities:** Request consumption by exact public ID and major, not a
  provider, configured route, advertisement or activation dependency. A missing
  provider does not invalidate preparation or consumer activation. The host binds
  the declared consumer service to the generation; [provider resolution](contracts-and-capabilities/capability-consumption.md#call-a-peer-from-a-prepared-backend)
  is a later operation.
- **Records:** Only exact types from this installation's valid, owned record
  schema can be requested. Neither a namespace prefix (including nested owners)
  nor a shared collection qualifies. Invalid opt-in omits the backend, not the
  schema or independent frontend. No schema is needed for an empty request. The
  host separately projects [configured records](profiles-and-configuration/records.md#backend-record-snapshots).
  An optional private apply control must name an owned, consumed type; it is not
  public exposure or credential access.
- **Credentials:** Manual secret reads and managed payload reads/lifecycle are
  independent requests for exact slots of the corresponding kind on an already
  consumed type. A wrong kind or unresolved slot rejects the backend, not just
  that slot. Neither record identity nor ordinary consumption grants either
  permission. Declarations contain no credentials or references. Actual access
  requires the exact live backend and captured record authority; managed access
  requires a genuine live configuration capture issued at startup or later, not
  the ordinary startup records or a manual read grant. See [startup and live captures](contracts-and-capabilities/credential-access.md#startup-and-live-captures).

### Prepared frontend descriptors

Frontend descriptors name supported interpreted entrypoints, presentations and
behavioral extensions, not source paths or live callbacks. A frontend need not
have a backend or present any UI. A role does not transfer ownership of a domain
operation to the frontend. Requests are scoped to the role and site of use:

- A mounted Main Content pane can request separate context-free, Environment-read
  and buffered-process Capability access. None implies another. The lists name
  exact ID/major pairs, not a Session, Environment, provider, backend or host
  service. Contextual access needs host-captured Session/Environment and exact
  live bindings; buffered processes also need the provider's explicit opt-in.
  The lists grant nothing to other roles, initializers, input actions or finite
  operations. Requesting source display is distinct from providing it and grants
  no direct file access.
  See [context-free pane calls](contracts-and-capabilities/capability-consumption.md#call-a-provider-from-a-main-content-pane) and [Environment-bound calls](contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment).
- A Task Browser presents Project-scoped data without strategy affinity or
  backend services. A context-free Command has no host authority; a Session
  Command instead requires host selection and separately opts into own-backend
  services, clipboard writes or feedback. An adapter for a Console or Main
  Content action must identify an exact sibling action in the same frontend
  before registration. It delegates to that action's owner; it cannot match a
  foreign registration by ID or acquire broader context. See [frontend behavioral operations](contracts-and-capabilities/frontend-backend-access.md#frontend-behavioral-operations).
- Only `sessionAccessory` accepts `observesRecordTypes`: an optional array of up
  to 128 distinct record type IDs. Omission or `[]` grants nothing and needs no
  schema. Each ID must match an exact owned definition in this installation's
  `recordsSchema`; neither a namespace prefix nor a shared collection suffices.
  An invalid scope rejects the frontend, not an independent backend or schema.
  This [invalidation grant](plugin-system/presentation.md#session-semantic-locations)
  is independent of `backendServices`, backend `consumesRecordTypes` and credential
  access. A frontend-only installation can declare it.
- A managed slot may name a credential presentation directly owned by the same
  plugin. Its descriptor must match that exact slot, not an ordinary field
  editor. Its service and unary/stream methods are scoped to the saved record's
  presentation; marking a method mutating cannot add a method. Declaring the
  slot alone requires no frontend or backend, creates no saved association and
  grants no access to protected storage. See [saved credential presentation access](contracts-and-capabilities/frontend-backend-access.md#saved-credential-presentation-access).

### Expected authorization participation

An installation may name policies expected from its backend, unconditionally or
when a boolean declared by that same installation is true in the shared startup
settings. The reference is not the setting value. A nonempty expectation needs a
declared backend, but **backend failure cannot erase an expectation**. A validly
false condition needs no live backend; an invalid declaration, duplicate ID or
unresolvable condition is not a deliberate opt-out.

An expectation is not a route, executable registration, grant or list of all
participants. The host must establish the applicable set and check each exact
live owner at [authorization](execution-model/tools-and-authorization.md#authorization-composition).
A different backend with the same extension ID cannot substitute. The separate
[Run model preference](execution-model/inference.md#run-model-preferences) source expectation
is unconditional and also survives an unavailable backend. Even without that
declaration, an observed preference advertisement is evidence of participation:
failure to admit its exact registration cannot be treated as absence. An
unrelated backend failure creates no such expectation. Neither mechanism selects
Project/Agent policy or activates a plugin for a Profile.

## Live activation and registrations

Normal startup currently attempts all valid prepared components. This fixed
participation policy implements neither a production installer/updater nor
Profile-aware activation. Installing does not activate; deactivating does not
uninstall. Configured accounts, ordinary
settings, preferred providers and invocation authority are separate from both.
See [Profile participation](profiles-and-configuration.md#plugin-activation).

The [backend bootstrap](../../app/lib/core/application_plugin_bootstrap.dart)
admits [ready advertisements](contracts-and-capabilities/publication-and-routing.md#from-readiness-to-registration)
from a particular generation, possibly none. Readiness alone is not registration;
provider association and host-service opt-ins are not operation authority. The
[frontend bootstrap](../../app/lib/frontend/application_frontend_bootstrap.dart)
admits contributions from successfully activated descriptors. An operation that
needs both components still needs its exact live counterparts. Registration
does not guarantee that a later call or view succeeds. Retirement removes the
generation's registrations; replacement does not revive old bindings. See the
[plugin system](plugin-system.md) for live composition and lifetime.
