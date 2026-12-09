# ADELE Architecture Overview

Role: Canonical architecture

This is the cross-system map, not a feature inventory or implementation ledger.
Use the architecture and local source anchors below for the boundary in question.
For document roles, see the [documentation map](../README.md). Accepted architecture
can be ahead of implementation; source and tests establish what works today.

## ADELE at a glance

ADELE separates shared product semantics and host responsibilities from the
concrete behavior supplied by plugins:

| Domain | Responsibility |
| --- | --- |
| Desktop composition root (`app/`) | Compose host systems, desktop integration, and the workbench shell. |
| Public/plugin-facing architecture (`packages/`) | Define product identities, plugin/extension contracts, capabilities and transport contracts, Project storage, Environment, orchestration, model tools/providers, and semantic UI roles. |
| Internal host/runtime (`packages/`) | Implement plugin hosting, generic agent execution mechanics, and build/preparation tooling behind public boundaries. |
| Plugins (`plugins/`) | Supply stock and reference providers, strategies, tools, integrations, and presentation using public contracts. |

Core owns shared invariants and generic infrastructure, not a required set of
stock implementations. A valid application may have zero installed plugins;
missing plugin functionality remains unavailable rather than being replaced by
built-in implementations. The [architectural principles](principles.md) and
[dependency rules](dependency-rules.md) constrain all of these domains.

<a id="core-product-domain-direction"></a>

## Product domain

```text
Project
    |
    v
   Task
    +-- Environment(s)
    +-- Session(s)
            |
            v
           Run(s)
```

These are relationships, not a storage or runtime-object hierarchy. The
[product model](product-model.md) is the canonical home for their semantics,
core/plugin ownership, Session-to-Environment authority, and the distinction
between stable identities and live bindings.

## Plugin and composition model

A source plugin may have shared contract, backend, and frontend components.
Backend and frontend availability is independent: a plugin can execute without
presentation, or contribute a frontend without a backend. An operation that needs
both still requires its exact live counterparts. Current hosting uses interpreted
Flutter frontends and native AOT backends in a shared child runtime; source
preparation is separate from runtime activation.

Core/runtime owns generic registries, lifecycle, routing, and hosting. Concrete
behavior belongs to plugins, which cooperate through deliberately public typed
interfaces rather than dependencies on another plugin's implementation. Production
`app/lib` does not link concrete plugin packages, including their contracts.
It also does not hardcode a stock model provider ID; see
[application composition boundaries](dependency-rules.md#application-composition).

An **Extension Point** is broader than a **Capability**: callable Action/Service
provider resolution is one composition pattern, not the universal shape of UI,
strategy, or other contributions. Each point owns its selection, composition, and
failure semantics. Installation does not imply activation; live registrations
establish availability. New composition may discover changed registrations, but
captured executable bindings retain their exact generation and must not silently
migrate when it retires.

See the [plugin system](plugin-system.md),
[dependency rules](dependency-rules.md), [plugin layout](plugin-layout.md), and
[contracts and capabilities](contracts-and-capabilities.md) for the deeper rules.

## Agent execution

A strategy-bound Session supplies the context for a bounded Run. A Run is an
execution episode, not the Session's durable strategy state and not one model
invocation. It may contain multiple model/tool turns and interruptions.

A model invocation produces output, potentially including tool proposals. A
proposal is not tool execution or authorization: the host resolves and validates
it against captured tools, composes policy contributions, and obtains any required
approval before execution. Provider-neutral mechanics keep invocation, proposal, execution,
outcome, and observation distinct from a provider's protocol details.

For stock Chat, the Session's [Model Preset](profiles-and-configuration.md#model-presets)
names the configured provider, exact model and optional reasoning effort. The
host captures the executable provider binding for the Run. With no selected
preset the desktop has no model; provider registration alone is not selection.

Strategy plugins own their Session semantics, input projection, and sequencing.
The public orchestration facade exposes the execution operations they need;
internal `agent_kernel` supplies generic mechanics without owning Chat history
or concrete provider/tool behavior. Plugins do not import the kernel.

See [agent execution semantics](execution-model.md) for the detailed
model, [orchestration](../../packages/orchestration/README.md) for the public
boundary, and [application execution](../../app/README.md#normal-chat-interaction)
for current Run composition and approval handling.

## Presentation and UI

Commands are presentation-independent semantic operations, with core-owned
composition, exact binding resolution, availability, and invocation admission in
`adele_core_extensions`. The application hosts a global Command Palette over those
contracts. Native/in-process registration works independently of presentation
contributions, as do context-free backend Commands adapted from backend-ready
advertisements and context-free prepared frontend Commands adapted from behavioral descriptors.
An explicitly declared Session-aware prepared form receives the captured selected
Session ID and optional allowlisted exact owning-backend services, plus separately
opted-in bounded clipboard-write/feedback operations, not general host authority.
Narrow contextual prepared adapters also expose exact sibling Console creation
and Main Content input actions; stock Terminal and Source Editor use them without
a general Command context.
Broader contextual plugin authority and keybindings remain future work.
See [Commands and input](plugin-system.md#commands-and-input).

UI presents and invokes functionality; displaying a control does not make it the
semantic owner of the operation. Plugin frontend presentation is dynamically
hosted with its own lifecycle. Semantic UI roles describe meaning rather than
physical center/right/bottom placement, allowing layout to change independently.
The host retains common execution, authority, approval, and lifecycle duties.

Task Browser is replaceable Project-scoped presentation over the canonical product
graph and host lifecycle operations, not a second product store. Browser selection
and breadcrumbs are transient window state. Opening an existing canonical Session
does not require a strategy backend, frontend, or Main Content contribution, and
does not materialize Environments or start Runs. New Session choices instead use
exact executable orchestration registrations, with optional strategy labels and
ID fallback, independently of UI contributions. See
[Task Browser ownership](plugin-system.md#task-browser-presentation).

<a id="session-presentation"></a>

All Main Content panes, including stock Chat, come from ordinary contribution
registrations. The host composes ordered groups without an injected strategy
renderer or reserved slot; zero panes are a valid empty workspace. Pane-scoped
execution/backend services are explicit validated grants, not a special UI role.
Core retains controllers, policy composition, and approvals, while plugins choose UI placement,
including where to build common native execution controls.

Session presentation is optional and does not own Session identity or strategy
state. Actual departure awaits the contributed panes' presentation-local settlement,
not one selected renderer; failure keeps panes retryable. Changing the
presented Session does not close its execution. Multiple Sessions may advance
independently in one Project/window, with at most one active Run per Session,
including approval waits. Navigation and frontend retirement do not cancel work
or resolve approvals. Pane focus and layout changes are not Session navigation.
Public [`adele_ui`](../../packages/ui/README.md) defines the implemented
semantic contracts; the [UI extension architecture](plugin-system.md#ui-and-presentation)
sets the broader boundary. [Product direction](../product/README.md) and the
[stock development UX](../product/development-workflow/README.md) describe intended experiences, not
fixed core layout or claims that every surface is implemented.

<a id="activity-inspection"></a>
<a id="model-native-activity-presentation"></a>

For activity presentation, follow the local maps for
[Inspection composition](../../app/README.md#activity-inspection) and
[model-native presentation](../../app/README.md#model-native-activity-presentation).
Inspection is a general plugin-extensible presentation role, not a synonym for
model/tool activity. Activity targets observe execution evidence;
[Session-content targets](plugin-system.md#session-content-inspection) instead
reference plugin-owned semantic occurrences without a Run. Stock Chat uses that
boundary for read-only accepted-feedback Inspection. Presentation
neither defines canonical strategy state nor grants execution or approval authority.

## Configuration and persistence

Global declarative scalar settings and configuration records are implemented;
Profiles remain accepted architecture ahead of implementation. Installed backends
and frontends consume their own immutable startup settings, independently of
component availability. Declared backend record consumers can also explicitly obtain
fresh nonsecret observations without applying provider or credential changes.
Project identity/source, Tasks, Environment records/provider-state
snapshots, Sessions, their semantic Environment associations, terminal Run records,
and committed partial/final public activity use host-owned per-Project SQLite with provider-selected
backing. Product and execution have separate schema owners and restore paths.
Reopen validates both the product graph and execution history before publication,
without resolving stored strategies or materializing Environments.

Plugins own their relational schemas behind the shared `adele_project_storage`
contract; SQLite and connection lifetime remain app-private. Chat lazily restores
its canonical history, plain-text Draft Request, and Session configuration through
an exact-generation infrastructure grant, distinct from operation-scoped execution
authority. [Terminal Run history](product-model.md#terminal-run-history) retains
identity, Session relationship, and terminal state;
[execution history](execution-model.md#terminal-execution-history) retains the
associated read-only public evidence, classifying unsealed records as interrupted.
Neither restores live execution, actionable
approvals, bindings, replay continuation, or workbench state. Recording and error
boundaries belong to [Run finalization](execution-model.md#terminal-run-retention).
Configuration, durable product state, plugin-owned state, live runtime state,
security policy, and workbench state remain separate concerns. See
[profiles and configuration](profiles-and-configuration.md),
[Project storage](product-model.md#project-storage),
[plugin-owned persistence](plugin-system.md#plugin-owned-state-and-persistence),
and [infrastructure access](contracts-and-capabilities.md#generation-scoped-infrastructure-access).

## Source map

| Concern | Primary anchors |
| --- | --- |
| Product identities and immutable values | [`packages/product/`](../../packages/product/) |
| Product lifecycle and Session/Environment authority | [`app/lib/core/product_lifecycle.dart`](../../app/lib/core/product_lifecycle.dart), `ProductLifecycleCoordinator` |
| Private Project storage | [`app/lib/core/project_database.dart`](../../app/lib/core/project_database.dart), `ProjectDatabase`, `MigrationCoordinator` |
| Shared relational storage contract / app mediation | [`packages/project_storage/`](../../packages/project_storage/), [`app/lib/core/project_storage_host.dart`](../../app/lib/core/project_storage_host.dart) |
| Extension registry and binding liveness | [`packages/plugin_api/`](../../packages/plugin_api/) |
| Core-owned Commands and Project selection/backing contracts | [`packages/core_extensions/`](../../packages/core_extensions/) |
| Capability routing and transport contracts | [`packages/capabilities/`](../../packages/capabilities/), [`packages/contract/`](../../packages/contract/) |
| Environment contract | [`packages/environment/`](../../packages/environment/) |
| Orchestration and Run hosting | [`packages/orchestration/`](../../packages/orchestration/), [`app/lib/core/orchestration_host.dart`](../../app/lib/core/orchestration_host.dart) |
| Model providers and tools | [`packages/model_provider/`](../../packages/model_provider/), [`packages/model_tool/`](../../packages/model_tool/) |
| Internal execution mechanics | [`packages/agent_kernel/`](../../packages/agent_kernel/) |
| Backend runtime | [`packages/plugin_runtime/`](../../packages/plugin_runtime/), [`packages/plugin_backend_host/`](../../packages/plugin_backend_host/) |
| Desktop composition | [`app/lib/core/adele_runtime.dart`](../../app/lib/core/adele_runtime.dart), `AdeleRuntime` |
| Global Command Palette and application Command ownership | [`app/lib/ui/commands/command_palette.dart`](../../app/lib/ui/commands/command_palette.dart), [`app/lib/application.dart`](../../app/lib/application.dart); [hosting map](../../app/README.md#command-palette) |
| UI semantic contracts and frontend hosting | [`packages/ui/`](../../packages/ui/), [`app/lib/frontend/`](../../app/lib/frontend/) |
| Main Content composition and opt-in Session services | [`app/lib/ui/main_content/`](../../app/lib/ui/main_content/), [`app/lib/frontend/prepared_main_content_host.dart`](../../app/lib/frontend/prepared_main_content_host.dart), [`app/lib/frontend/prepared_session_services.dart`](../../app/lib/frontend/prepared_session_services.dart) |
| Task Browser projection and window navigation | [`app/lib/frontend/window_task_browser_source.dart`](../../app/lib/frontend/window_task_browser_source.dart), [`app/lib/application.dart`](../../app/lib/application.dart); [local hosting map](../../app/README.md#task-browser) |
| Source preparation and generation | [`tools/adele.dart`](../../tools/adele.dart), [`packages/plugin_builder/`](../../packages/plugin_builder/), [`packages/contract_codegen/`](../../packages/contract_codegen/) |
| Stock and reference implementations | [`plugins/`](../../plugins/) |

## Where to read next

- **Who owns Project, Task, Environment, Session, or Run?** [Product model](product-model.md).
- **How is stock Local Directory Project selection and native picking hosted today?**
  See [Project opening](../../app/README.md#b1-project-opening) and the
  [Local Directory Project](../../plugins/local_directory_project/README.md).
- **Where should an extension live and what may it depend on?** [Plugin system](plugin-system.md) and [dependency rules](dependency-rules.md).
- **How do plugin preparation, routing, and authority work?** [Plugin layout](plugin-layout.md) and [contracts and capabilities](contracts-and-capabilities.md).
- **What must execution preserve?** [Agent execution semantics](execution-model.md), then the relevant orchestration/kernel/tool/provider README and tests.
- **What is intended rather than implemented?** [Profiles and configuration](profiles-and-configuration.md), [product direction](../product/README.md), and [technical direction](../direction/README.md), with their stated qualifications.
- **How do I work on the checkout?** [Development documentation](../development/README.md), [application README](../../app/README.md), and the relevant local package/plugin README.
