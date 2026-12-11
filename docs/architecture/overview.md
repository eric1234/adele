# ADELE Architecture Overview

Role: Canonical architecture map

Core defines what unrelated plugins must agree on; plugins supply concrete
behavior. The desktop application composes both. A valid installation can have
no plugins: missing behavior stays unavailable rather than acquiring a native
fallback. These are [accepted constraints](principles.md), not claims that every
mechanism is implemented. For what works in the checkout, use the [source map](#source-map).

## Product and execution

A **Project** gives work a stable identity; it need not be a directory. A **Task**
expresses durable user intent within it. Tasks have **Environments** (where work
happens) and **Sessions** (strategy-bound interactions). The host maintains a
Session's association with its authorized Environment; a shared Task is not an
access grant. A **Run** is a bounded execution episode in a Session, not a single
model call, the Session's history, or evidence that the Task is complete.
Use the [product model](product-model.md) to change an identity or distinguish
Session creation from opening. For backing, restore failures or provider readiness,
go directly to [Project storage and publication](product-model/project-storage.md)
or [Environment lifecycle](product-model/environment-lifecycle.md).

The strategy owns sequencing and Session semantics. The public orchestration
facade exposes provider-neutral operations; the internal kernel supplies execution
mechanics. A model proposes tools. The host resolves a proposal against captured
tools, composes policy and obtains any required approval before execution. Neither
registering a provider nor presenting its output selects a model or authorizes a
call. The [execution model](execution-model.md) routes by operation: starting or
closing a Run, capturing inference input, authorizing a tool, accepting Session
feedback, and reading historical evidence. Model Configuration owns the
[Session's saved preset choice](profiles-and-configuration/configured-instances.md#model-presets),
not the Run's executable binding.

## Plugin composition

Plugins depend on public contracts, not internal host implementations. A plugin
can extend another plugin's public API without requiring its implementation to
be active. Preparation makes components available; host admission makes their
contributions live. Backend and frontend participate independently. Each typed
Extension Point defines how it composes contributions. A callable Capability is
one such model, not a universal registry for behavior. A new operation can see a
new registration; ongoing executable work cannot silently move to a replacement.

| If the question is about... | Start here |
| --- | --- |
| Where a public API belongs, or whether one package may import another | [Dependency rules](dependency-rules.md) |
| Source packages, optional components, prepared descriptors or activation | [Plugin layout](plugin-layout.md) or the [prepared installation boundary](plugin-layout.md#prepared-installation-snapshot) |
| Who owns an extension point, how it composes, or when a binding goes stale | [Plugin system](plugin-system.md) or [discovery and retirement](plugin-system.md#live-discovery-and-exact-captured-bindings) |
| Crossing a transport boundary or choosing an access mechanism | [Contracts and capabilities](contracts-and-capabilities.md) |
| Choosing a callable provider, publishing a group or draining a configured route | [Provider selection and associations](contracts-and-capabilities/provider-routing.md) or [publication and routing](contracts-and-capabilities/publication-and-routing.md) |
| Calling another plugin from a prepared backend, pane or editor, versus calling the frontend's own backend | [Capability consumers](contracts-and-capabilities/capability-consumption.md) or [owning-backend grants](contracts-and-capabilities/frontend-backend-access.md) |
| Granting host services to an operation versus a backend generation | [Operation authority](contracts-and-capabilities/operation-authority.md), [infrastructure services](contracts-and-capabilities/infrastructure-access.md) or [credential access](contracts-and-capabilities/credential-access.md) |

## Semantic presentation

UI roles describe meaning, not physical placement. Showing a control doesn't
give its presenter ownership of the operation. Opening an existing Session does
not require a live strategy, a frontend or a Run. Main Content can have zero
panes; there is no required Chat renderer. [Leaving the Session view](plugin-system/presentation.md#session-presentation-settlement)
settles presentation, not execution. Choose the contract for the surface being changed:

- [Commands and input](plugin-system/commands.md): contribute an operation, check availability, or dispatch a captured selection.
- [Main Content](plugin-system/main-content.md): order groups, attach panes, or [remember visibility](plugin-system/main-content.md#remembered-visibility).
- [Session and workbench presentation](plugin-system/presentation.md): select a Session, host a browser or Console, or inspect content and activity without taking execution authority.

## Configuration and persistence

Installation, contextual activation, configured instances, security policy and
workbench state are different concerns, not layers of one settings cascade.
Global declarative settings and records exist; general Profile-aware activation
is accepted design, not a feature of prepared startup. See
[Profiles and configuration](profiles-and-configuration.md) for the stack and scope rules.

- To declare a value or edit a definition, use [ordinary settings](profiles-and-configuration/settings.md) or [identified records](profiles-and-configuration/records.md). For a stale view or failed write, use [conditional persistence](profiles-and-configuration/persistence.md).
- To apply a provider edit or choose a Model Preset, use [configured instances](profiles-and-configuration/configured-instances.md). Checking an association or stale capture belongs to [protected credentials](profiles-and-configuration/credentials.md); settling an interrupted external mutation belongs to [managed recovery](profiles-and-configuration/managed-credentials.md).
- To remember a choice without restoring or rearranging a window, use [presentation state](profiles-and-configuration/presentation-state.md).

Core owns [durable product records](product-model/project-storage.md) and
[execution evidence](execution-model/evidence.md). Restoring
them does not recreate a live binding, actionable approval, running process or
open workspace. Plugins own their domain schemas even when state shares the
host's Project database. See [plugin-owned persistence](plugin-system/persistence.md)
for ownership and [Project relational storage](contracts-and-capabilities/infrastructure-access.md#project-relational-storage)
for access.

## Source map

| Implementation question | Go directly to |
| --- | --- |
| Where does the app open Projects, activate components, host Runs and compose the window? | [Desktop application map](../../app/README.md) |
| Which public declarations define a shared identity, registration, call or semantic role? | [Product](../../packages/product/lib/), [plugin API](../../packages/plugin_api/lib/), [core extensions](../../packages/core_extensions/lib/), [orchestration](../../packages/orchestration/lib/), [UI](../../packages/ui/lib/); use [dependency rules](dependency-rules.md) to choose the owner. |
| Where is a concrete strategy, tool, integration or presentation implemented? | The owner's source/tests and local map under [`plugins/`](../../plugins/); stock behavior does not define the generic host. |
| How do I prepare components and validate a change? | [Development guides](../development/README.md) |

For decision rationale use the [ADRs](../adr/README.md); for intended experiences
or hypotheses rather than accepted architecture, use [product](../product/README.md)
or [technical direction](../direction/README.md).
