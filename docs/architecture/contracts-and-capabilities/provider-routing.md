# Callable provider selection

Role: Canonical architecture

## Selecting a provider

Discovery lists zero, one, or many available providers for a Capability ID and
**exact major**. The list is an observation, not permission to invoke an entry.
An explicit Provider ID must resolve as requested or fail. Without an explicit
choice, the host owns the default; providers cannot declare global primacy.
The [registry](../../../packages/capabilities/lib/src/capability_registry.dart)
currently orders by descending rank, then ascending Provider ID, independent of
registration order. This is not a general [Profile preference system](../profiles-and-configuration/configured-instances.md#configured-instances-and-provider-selection).

Resolution captures one exact live registration. A consumer must validate that
binding for new calls, not look up its ID again on continuation. Retirement
makes the binding stale; only fresh resolution can see a same-ID replacement.
An advertised route is not evidence of credentials, authentication, or service
health. Failure belongs to the selected invocation; it does not select another
account. See the [resolution and retirement tests](../../../packages/capabilities/test/capability_registry_test.dart).

## Provider associations

A provider can declare one direct sibling by Capability ID, exact major and
Provider ID. The backend owns the meaning of that relationship. The host
checks that **both original registrations** belong to the same activation and
retains the pair. Forward references are valid; missing, incompatible, foreign,
self or chained targets fail registration. Matching plugin IDs, endpoints, or
configuration contexts prove no relationship; associated providers may even use
different contexts.

If either registration retires, the association is unusable. Reusing its IDs
cannot repair it. The association proves provenance, not that a native provider
implements its claim or has permission to use any host service. Ordinary
context-free routing does not require association eligibility. See
[`PluginCapabilityActivation`](../../../packages/plugin_runtime/lib/src/capability_runtime.dart).

## Environment eligibility

[`CapturedEnvironmentCapabilities`](../../../app/lib/core/environment_capability_selection.dart)
captures the canonical Session's Environment synchronously and checks the product
graph. It retains one lazy materialization attempt, including failure, and its
exact Environment provider. It never substitutes Task primary or follows later
navigation. A callable is eligible either because it is associated with **that
registration**, or because it explicitly declares `environmentBound` to accept a
host-supplied Environment. That opt-in defaults to false, excludes a sibling
association, and allows the callable and Environment to have different backend
owners. It is not a promise of support for every Environment.

| Selection | Result |
| --- | --- |
| Explicit Provider ID | Select only that eligible registration; otherwise fail. |
| No ID, eligible associated siblings | Select among those siblings by the registry ordering. |
| No ID, no eligible sibling | Require exactly one independent Environment-bound provider. Zero or multiple means no call; rank does not break the tie. |

Selection is **not authorization**. The host retains both registrations and
their actual owners. For an authorized unary call it supplies either read or
buffered-process access, not both. The provider's `environmentHostServices`
list defaults to empty. Read admission does not require a `read` entry;
buffered-process admission requires the exact Environment-bound provider's
explicit `bufferedProcess` entry. Neither a
declaration nor an eligible selection grants either service on its own. If the
selected provider lacks the permission or the captured Environment lacks the
requested facet, fail without trying another provider. See the [selection
tests](../../../app/test/core/environment_capability_integration_test.dart) and
[per-call authorization](../../../app/lib/core/environment_capability_invocation.dart).

The optional [shell facet](../../../packages/environment/lib/adele_environment.dart)
also belongs to the selected Environment, not a second Capability. Its profile
describes one provider generation's shell for that Environment; it is neither a
durable configuration Profile nor execution authority. Describing the shell for
model preparation is distinct from [authorizing its use](operation-authority.md#remote-model-tools).
Before launch the provider checks the
expected profile against its current selection and owns working-directory
confinement. Changed or unavailable means failure, never another interpreter or
host-local execution. A call does not establish a durable shell session.

## Model Catalog

[`ModelCatalogService.listModels()`](../../../packages/model_provider/lib/adele_model_catalog.dart)
is a finite observation on an optional Capability (`dev.adele.model.catalog`,
major 1), independent of streaming inference. A [mounted field editor](capability-consumption.md#capture-an-associated-provider-in-a-field-editor)
browses a configured inference provider through the catalog explicitly
associated with its exact registration; the request takes no account or
authority selector. Inference can exist without
a catalog, and authoring a [Model Preset](../profiles-and-configuration/configured-instances.md#model-presets)
requires neither. Observing the catalog grants no inference or credential access.

A catalog snapshot is immutable. It preserves exact model IDs and leaves absent
metadata unknown. For a model on that route, unknown reasoning-effort support differs from a known
empty set (no configurable effort) and from support for `none` (an explicit
request). None of these identifies a default or permits silently downgrading a
rejected effort. With no preference, inference still omits the effort parameter.
Listing a model guarantees neither text/tool compatibility nor
future availability. Another call may observe a change; a successful empty
snapshot, a declared discovery failure, malformed transport and resolution
failure are distinct outcomes. See the [catalog contract tests](../../../packages/model_provider/test/model_catalog_test.dart).
