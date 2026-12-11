# Dependency Rules

Role: Canonical architecture

Use this page to decide whether a proposed dependency belongs. A manifest and
its production imports/exports show what depends on what today; they do not make
an existing edge architecturally valid. Workspace membership is not a production
dependency. Public means *intended for plugin use*, not published or stable.

## Dependency direction

| Consumer | May depend on | Must not depend on in production |
| --- | --- | --- |
| Public/plugin-facing API | Public semantic contracts it actually needs | Application code, internal host/build implementations or concrete plugins |
| Plugin implementation | Deliberately public core or plugin-owned APIs, suitable third-party libraries, same-plugin code subject to component separation | Application code, host/build internals, another plugin's private implementation |
| Internal host or build implementation | Public contracts and internal dependencies needed for its role | Application code or linked concrete plugin implementations; build tooling is not a runtime API |
| Desktop composition root | Public core APIs, internal host packages, generic native/host libraries | Any package under `plugins/**`, **including public plugin-owned contracts** |

The table sets limits, not general permission for same-layer edges. Each edge
needs a concrete semantic use and must remain acyclic, including through exports
or transitive dependencies.

## Choosing a public API owner

Prefer the smallest interface in the existing semantic owner. Create a package
only for a concrete ownership or dependency boundary, not speculative reuse. A
plugin-defined public API needs an actual shared interface use, not merely a
possible future consumer.

- **Identity and extension contracts:** [`adele_plugin_api`](../../packages/plugin_api/pubspec.yaml)
  owns generic registration and liveness. Prefer the domain package for a new
  extension point. [`adele_core_extensions`](../../packages/core_extensions/pubspec.yaml)
  is only for core-owned contracts with no natural domain owner. For example,
  Window Session observation uses the canonical Session value; it does not put
  transient window state into [`adele_product`](../../packages/product/pubspec.yaml).
  Product owns immutable values, not registration, orchestration, plugin schemas
  or UI. Its use of a generic `ProviderId` does not change that boundary.
- **Behavior and transport:** Provider, tool, orchestration, Environment and
  Capability semantics stay in their public, implementation-independent owners.
  A strategy uses [`adele_orchestration`](../../packages/orchestration/pubspec.yaml),
  never [`agent_kernel`](../../packages/agent_kernel/pubspec.yaml); the internal
  kernel must not depend on any concrete strategy, tool or provider. Domain
  contracts use the declarations and channels in [`adele_contract`](../../packages/contract/pubspec.yaml).
  Generation belongs in [`contract_codegen`](../../packages/contract_codegen/pubspec.yaml);
  analyzer, compiler and generator dependencies must not flow back into the
  public contract or its runtime consumers.
- **Project storage:** [`adele_project_storage`](../../packages/project_storage/pubspec.yaml)
  exists because the host and plugins need the same relational service. It is
  not a product value, Run operation, generic channel, provider-selection point
  or database handle. [`adele_environment`](../../packages/environment/pubspec.yaml)
  may reuse its statement/scalar semantics for prepared establishment data;
  neither storage nor product depends back on Environment.
- **Presentation:** [`adele_ui`](../../packages/ui/pubspec.yaml) owns public Flutter
  contracts and interpreted bridges, not native implementations. A Command's
  semantics can remain pure Dart while its clipboard/feedback bridge belongs in
  UI, its native host in the app, and its workflow in the plugin. A Task Browser
  frontend renders a public projection; it does not import the app's live store,
  database or backend.

Keep product, settings, storage contracts, generic plugin and transport APIs,
domain semantics, backend support, runtime/host, execution mechanics and
build/generation packages usable and testable without Flutter. Flutter belongs in
`adele_ui`, the desktop, and plugin frontends that need it, not in semantic APIs
for presentation convenience. Flutter-free does not mean web-portable, free of
native I/O, or buildable without the checkout's Flutter toolchain. See [ADR 0011](../adr/0011-core-systems-remain-pure-dart-where-possible.md).

## Application composition

[`app/pubspec.yaml`](../../app/pubspec.yaml) production dependencies and
[`app/lib/`](../../app/lib/) must stay independent of `plugins/**`. The app
implements public contracts, binds infrastructure and hosts native bridges; it
does not define public plugin APIs, interpret a concrete plugin's setting ID,
grant services by stock plugin ID, or encode a stock provider or model default.
Generic native primitives take construction options from their callers.

**Configuration.** [`adele_settings`](../../packages/settings/pubspec.yaml) owns
setting, record and credential-slot declarations and semantic validation, with no
filesystem, TOML or native dependency. The host resolves one startup snapshot and
projects only the exact installation's settings to its components. Explicitly
consumed records are a separate, nonsecret projection. Public UI bridges and
backend support deliver immutable values, not configuration files. Transport copies
values without interpreting plugin fields or importing persistence. Live observation
confers neither mutation nor credential authority. See the app's [settings](../../app/lib/core/prepared_settings.dart)
and [record](../../app/lib/core/prepared_records.dart) projections.

**Persistence.** Internal [platform storage](../../packages/platform_storage/pubspec.yaml)
resolves paths only. The [TOML editor](../../packages/toml_document/pubspec.yaml)
edits documents in memory without CodeForge, location or file persistence. The
[configuration store](../../packages/configuration_store/pubspec.yaml) owns
conditional global file persistence, not Project storage, local-state databases,
Settings or Profile semantics. The [Settings host](../../packages/settings_host/pubspec.yaml)
adapts these to the public declarations without adding a second transaction
layer, UI, activation or runtime reconfiguration. None is a plugin filesystem service.

**Project data and local state.** The provider describes source-relative backing.
The app confines it and owns `sqlite3`, one connection per open Project, schema
coordination and canonical publication. A backend uses the public Session- or
Environment-addressed Project storage contract through generation-scoped backend
support, never a database handle, backing path or second connection. Plugins
own their domain schemas. Local-state lookup supplies a path, not the internal
resolver. See [`ProjectStorageHost`](../../app/lib/core/project_storage_host.dart)
and [`BackendLocalStateHost`](../../app/lib/core/backend_local_state_host.dart).

### Credential storage and identity

The [native credential adapter](../../app/lib/core/native_credential_storage_adapter.dart)
performs OS-backed operations off the UI isolate. Native credential access is
app-private: no public Settings, prepared runtime, plugin, or backend AOT build
may depend on it. The store does not implement Settings, Profiles, accounts or an
ordinary-file fallback. Plugins receive only explicitly authorized backend calls
for captured records, not references or access to the keyring.

There is one narrow exception for **identity, not access**:
[`adele_settings_host`](../../packages/settings_host/lib/src/configuration_records.dart)
may import only `package:adele_credential_store/credential_reference.dart` to
validate and persist nonsecret associations. That [entrypoint](../../packages/credential_store/lib/credential_reference.dart)
must remain SDK-only. The Settings host must not import or re-export native
operations, even through conditional or relative directives. A reference alone
is not authority. Protected binding and
cross-store lifecycle belong to the app over its existing Settings worker and
credential service, not to a plugin API or another configuration writer. See
[credentials and secrets](profiles-and-configuration/credentials.md).

## Plugin dependencies

Implementations may depend on a *deliberately public* API defined by another
plugin. For example, [Git's backend manifest](../../plugins/git/packages/backend/pubspec.yaml)
uses Diff's public contract, not its frontend or backend. Discover compatible
registrations at runtime: a source dependency must not force one particular
implementation to activate. The owning extension point defines what absence
means. Repository visibility alone does not make an interface public.

Within a plugin, frontend and backend must not import one another. Share typed
declarations through an implementation-independent pure-Dart contract when
needed; neither a shared package nor both components are mandatory. Same-plugin
implementation reuse is allowed within these limits. See [plugin layout](plugin-layout.md#source-and-preparation).

Production plugin libraries and entrypoints must not import internal packages,
including `plugin_runtime`, `plugin_backend_host`, `plugin_builder`,
`contract_codegen`, `agent_kernel` or the host storage/configuration packages.
[`adele_plugin_backend_support`](../../packages/plugin_backend_support/pubspec.yaml)
is the public plugin-side facade, not native storage, host internals or domain
orchestration. Backend support, prepared catalog parsing, runtime transport and
backend AOT preparation must remain independent of native TOML and credential operations.

**Limited exceptions:** Build tools may read and compile concrete plugin sources;
this is not permission to link them into the app. Tests and development tooling
may depend on concrete stock packages, and plugin integration tests may use
internal hosts via `dev_dependencies`, never from production code. The trusted,
development-only [Session Evaluator](../../plugins/session_evaluator/README.md#ownership)
reads selected owners' retained SQL shapes through public durable Project
storage to assemble diagnostic evidence. It neither imports their implementations
nor initializes or migrates their schemas. This coupling is not a public
cross-plugin storage API or a general exception for plugin code.

## Checking a proposed edge

Check the consumer's `pubspec.yaml` **and** production directives, including
conditional imports/exports, relative paths and `bin/` entrypoints. A development
dependency never licenses a production import. The [boundary tests](../../test/tools/app_plugin_boundary_test.dart)
check app plugin dependencies/directives, selected plugin graphs, and the
credential identity-only restriction; they do not lint the whole repository's
transitive graph or every Dart part. Review uncovered edges directly.

For new packages, check [workspace membership](../../pubspec.yaml) (including
nested manifests), `analysisTargets` and `testTargets` in the
[launcher](../../tools/adele.dart), and the [discovery tests](../../test/tools/adele_test.dart).
Passing a direct package test does not establish repository integration.
