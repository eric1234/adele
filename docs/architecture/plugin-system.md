# ADELE Plugin System

Role: Canonical architecture. Public plugin APIs are experimental.

A plugin is an independently identified unit of behavior. Core owns the shared
product invariants and the machinery for registration, hosting, routing and
authorization. Plugins supply concrete strategies, providers, tools and
presentation; they can also publish interfaces that **other plugins extend**.
An application with zero installed plugins is valid. When an optional behavior
is missing, the host neither supplies a hidden substitute nor activates a
complementary plugin to make the behavior available.

| To change or investigate... | Read |
| --- | --- |
| A public API or an import across a package boundary | [Dependency rules](dependency-rules.md) |
| A backend-only, frontend-only or metadata-only installation; a prepared descriptor | [Plugin layout](plugin-layout.md) |
| A Command's availability, input or invocation | [Commands and input](plugin-system/commands.md) |
| Window Session selection, Project selection, Task Browser, Console or Inspection | [Semantic presentation](plugin-system/presentation.md) |
| Group composition, pane attachment or remembered visibility | [Main Content](plugin-system/main-content.md) |
| Rejected navigation, settlement or teardown | [Session presentation settlement](plugin-system/presentation.md#session-presentation-settlement) |
| Plugin schemas, Project storage access or cross-plugin use of retained data | [Plugin-owned persistence](plugin-system/persistence.md) |
| Callable provider resolution, Environment eligibility, transport or host-service grants | [Contracts and capabilities](contracts-and-capabilities.md) |

## Identity and lifecycle distinctions

| Concept | What it identifies |
| --- | --- |
| Semantic plugin identity (`PluginId`) | The plugin across packages, installations and generations; not a display name, Extension ID, Capability or configured instance. |
| Package or artifact identity | How code is organized, built or located; not what behavior it names. See [ADR 0010](../adr/0010-plugin-identity-differs-from-dart-package-identity.md). |
| Installation | A prepared implementation available to the host, not necessarily active anywhere. |
| Activation context | Where the installed plugin participates. Disabling it there does not uninstall it or erase dormant configuration. |
| Runtime generation | One live activation of a component, with its own registrations and resources. Restart creates a different generation. |
| Configured instance | A named account, provider or endpoint. One runtime can expose several; a live routing handle is not the persistent instance. |
| Temporary resource | An open document, process, terminal session or connection. Its owner and lifetime follow its contract, not the lifetime of a pane displaying it. |

The intended default is one plugin runtime per activation context, not one per
contribution or configured instance. Prepared startup does not implement general
[Profile-aware activation](profiles-and-configuration.md#plugin-activation).

## Recursive typed extension points

An **Extension Point** is a typed place for active components to register
participation. Put its public contract with the semantic owner. When the host
must enforce a shared invariant, core owns the minimum contract needed: for
example, Session lifecycle must be able to resolve a strategy without relying
on optional presentation. A plugin that owns a more specific concept can publish
its own extension point without moving that concept into core.

Depending on a public interface means knowing how to contribute or consume,
**not** requiring a particular implementation to be active. An unconsumed
contribution is valid. One runtime can contribute to several independent points.
Introduce a typed boundary for a concrete need, not a new framework for every
hypothetical extension. [ADR 0030](../adr/0030-recursive-typed-plugin-extension-model.md)
records the decision.

### Composition belongs to the extension point

The owning contract decides cardinality, selection, order, applicability and
failure. The generic registry decides none of them. For example:

- An explicitly named [strategy](execution-model.md#session-strategy-and-run) needs one matching implementation; missing and ambiguous are different failures.
- [Inference sources](execution-model/inference.md#inference-preparation) compose zero or more contributions. The contract defines order and required versus optional failures. Deterministic order is not authority.
- An expected [policy](execution-model/tools-and-authorization.md#authorization-composition) or [Run model preference source](execution-model/inference.md#run-model-preferences) that failed to register cannot be treated as voluntary nonparticipation. A same-ID registration from a different installation cannot satisfy the expectation.
- [Main Content](plugin-system/main-content.md) composes groups; a [Task Browser](plugin-system/presentation.md#task-browser-presentation) instead needs a unique contribution. Neither rule is a default for other UI.

Prefer structured contributions with explicit merge/conflict rules to arbitrary
mutation of opaque host objects. Priority may make sense for one point; it is not
a universal ordering mechanism. An **Event** is a read-only notification of a
fact, not a mutable hook. Subscriber failure normally does not undo the producer;
notification alone promises neither history nor replay.

A **Capability** specializes composition for callable Action (one-shot) or
Service (sustained) behavior. When providers are interchangeable, default
selection belongs to the host, not a self-declared primary provider. A generated
service is not necessarily an advertised Capability. Do not force Commands, UI,
strategies or other points into that model. [Provider associations](contracts-and-capabilities/provider-routing.md#provider-associations) and [Environment eligibility](contracts-and-capabilities/provider-routing.md#environment-eligibility)
belong to the callable contract, not the general extension registry.

## Live discovery and exact captured bindings

Discovery answers **what is registered now?** A semantic ID names behavior; an
`ExtensionId` names a contribution at a point; an `ExtensionBinding` refers to
one particular registration occurrence. Discovery wrappers can differ yet refer
to the same registration. `owns` proves provenance, not liveness. Matching IDs
or reusing the same value in a new registration does not revive a retired binding.

When an operation selects executable behavior, it retains the exact binding.
Consumers must validate that capture at the admission and settlement boundaries
required by the operation; **never substitute a fresh lookup on continuation**.
Cleanup retires only owned registrations. `ExtensionBinding.onRetire` observes
that exact occurrence synchronously after it is fenced; asynchronous registry
change notifications instead invite rediscovery. See the [registry](../../packages/plugin_api/lib/src/extension_registry.dart)
and its [retirement and ownership tests](../../packages/plugin_api/test/extension_registry_test.dart).

Retirement prevents new use of a stale binding. It does not universally cancel
work, roll back an admitted effect, or erase evidence. Whether an in-flight
result may still be accepted depends on the operation. A source must stay live
through safe capture of inference material; the copied, validated immutable
data then survives source retirement. That does not preserve permission to call
the source again. See [generation-bound execution](execution-model/lifecycle.md#generation-bound-execution).

These are requirements, not a claim of identical enforcement by every adapter.
Some native Environment operations check their capture before awaiting the call
but not on return. The remote strategy adapter requires advancement to leave
the Run terminal or waiting; the native wrapper does not enforce the same
postcondition. See [application orchestration hosting](../../app/README.md#orchestration-hosting)
for current source and authority tests; neither difference permits retargeting.

## Backend and frontend composition

Normal activation consumes [prepared artifacts](plugin-layout.md), not source
compilation. The maintained design hosts [interpreted Flutter frontends](../adr/0002-split-interpreted-frontend-and-aot-backend.md)
and [native AOT backends](../adr/0019-shared-process-hosted-plugin-backends.md).
Backends run in separate isolate groups in a shared child runtime: process
failure can affect several backends, and process separation is not a security
sandbox.

A ready backend **advertises** contributions. The host validates and adapts
supported public contracts into the existing registries. The adapter lookup is
not a second contribution registry or automatic transport for arbitrary
plugin-defined APIs. [Backend activation](../../packages/plugin_runtime/lib/src/extension_runtime.dart)
rolls back its partial registrations on failure and retires only its own
occurrences. [Frontend activation](../../app/lib/frontend/application_frontend_bootstrap.dart)
independently owns its prepared generation and registrations. A registered view
may fail to render without invalidating its backend or canonical Session.

Collaboration uses deliberate shared contracts and host bridges, not shared
runtime objects or imports between implementations. If an operation needs both
components, the host must capture the required exact counterparts; the same
`PluginId` does not prove ownership. An unavailable counterpart makes **that
operation** unavailable. For a concrete case, see [Project selector ownership](plugin-system/presentation.md#project-selector-ownership).

## Authority remains host-owned

A semantic ID, registration, declaration, selected Session, mounted view or
transport channel is **not** a grant. Plugins describe domain effects and can
contribute policy; the host owns final authorization. Distinguish:

- **Startup data:** a component receives its installation's declared, resolved settings, not a configuration store, path or subscription. A [confirmed record apply](profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes) targets a running owner without activating it or retargeting a Run.
- **Operation-scoped services:** the host admits explicit operations against captured registrations, context and lifetime. A frontend's relationship with its own backend grants neither arbitrary backend methods nor general execution authority. See [own-backend requests](contracts-and-capabilities/frontend-backend-access.md#own-backend-frontend-requests) and [operation-scoped calls](contracts-and-capabilities/operation-authority.md#operation-scoped-host-calls).
- **Generation-scoped infrastructure:** a separately granted service can be used outside execution, for example for plugin storage or explicitly declared context-free Capability consumption. Neither grant conveys orchestration, tool or Environment authority. See [infrastructure access](contracts-and-capabilities/infrastructure-access.md#generation-scoped-infrastructure-access) for the exact limits.
