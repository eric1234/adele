# Preparing and invoking the model

Role: Canonical architecture for model selection, instruction capture and model invocation.

A strategy decides **what to ask and when**. The host decides **which exact
provider and tools** can serve the Run and assembles the request; the provider
owns protocol lowering. A Session's strategy, a configured provider and a
provider-local model are separate choices. A Run may need several invocations.
See [Run lifecycle](lifecycle.md) for who may advance it.

## Run model preferences

A `RunModelPreference` requests a configured `ProviderId`, an exact provider-local
model ID and optional reasoning effort. It is data, not a binding, credential or
authority to run. An unspecified effort leaves the provider's default alone;
`none` explicitly requests no reasoning effort. Providers must honor an explicit
effort or report that they cannot, not substitute another value. Effort is a
request control, not reasoning output or continuation state.

In the [desktop controller](../../../app/lib/ui/execution/session_execution_controller.dart),
selection happens in this order:

1. **At admission**, pin the strategy and snapshot preference participation,
   reserving the fresh Run ID and Session execution slot before calling a
   contributor. `dev.adele.extension.run-model-preferences` permits at most one
   source. A missing [expected or advertised registration](../plugin-layout.md#expected-authorization-participation)
   is not absence; a same-ID registration from another origin cannot stand in.
2. **During preparation**, call that exact source once with the canonical Session
   and Run ID. Validate its registration and captured origin before and after
   the asynchronous read. Retirement invalidates even a late null answer. The
   normal desktop has no implicit model: without a source or with an explicit
   null answer a Session can exist, but execution needs a [Model Preset](../profiles-and-configuration/configured-instances.md#model-presets).
   A standalone native controller may use an explicitly supplied direct
   selection in those two cases only; with no source it pins that provider at
   admission. An ambiguous source, failed read or malformed value is not a
   reason to use the direct selection.
3. **Bind the provider.** Resolve the requested registration in the Capability
   Registry and require the model-provider stream endpoint. Do not query a Model
   Catalog, probe credentials, infer model support or choose a substitute. A
   failure during preference capture or endpoint resolution stops preparation
   before tool catalog or strategy materialization, including for a
   feedback-associated Run. It does not create a terminal Run record. A
   registered provider can still reject the request at invocation time.

One new adapter holds the exact provider binding, model and effort for the Run,
including tool continuations and approval resume. The preference source need not
stay live after capture. Editing a preset or retiring the source does not switch
an active Run. Provider retirement prevents new calls through the old binding;
it does not by itself invalidate an already-open stream or erase settled
evidence. A later Run can capture a different selection. The [controller tests](../../../app/test/session_execution_test.dart)
distinguish admission, failed preparation and a preference change during approval.

## Inference preparation

The strategy supplies its current `StrategyInferenceMaterial`: instructions and
ordered semantic input. Contributors at `dev.adele.extension.inference-context-sources`
can add **instructions only**, without rewriting the input. There are two capture
boundaries:

| Source lifetime | When and what the host captures |
| --- | --- |
| Once per Run | Before strategy materialization, discover all Run-bound registrations before awaiting any of them, then call them sequentially in lexical Extension ID order. [Agent Configuration](../../../plugins/agent_configuration/README.md#instructions-during-a-run) reads the selected Agent's instructions here. This read and the model preference read are not one transaction with each other or with Settings. |
| Once per inference | Discover ordinary registrations afresh before callbacks, including on a tool continuation or after approval. Each source owns its freshness policy. The [root `AGENTS.md` source](../../../plugins/agents_md/README.md) rereads the Session-authorized Environment; other sources need not reread a file. |

At either boundary, validate the exact registration before calling it and after
copying and validating its **entire** result, including lazy iteration. Keys are
source-local: duplicates in one result are invalid, equal keys across sources
do not override each other. A callback, iteration, validation or retirement
failure yields no partial material and no replacement lookup. A required failure
aborts preparation at that boundary. During Run capture this releases occupancy
without strategy materialization or a terminal record; during inference it
prevents that invocation. An optional failure leaves a source-identified
omission, distinct from successful empty output. Required means required *if
discovered*, not required to be installed.

Every Run-bound result, including empty or omitted, reserves its Extension ID
for that registry, canonical Session object and Run ID. No same-ID source of
either lifetime can replace it mid-Run; late Run-bound registrations wait for
the next Run. Already copied material survives source retirement. The host
discards it if materialization fails or the Run ends; it is not persisted or
restored, and keeping it does not renew a host grant. Run capture
grants no Environment service. Ordinary sources share one fresh, lazy,
Session-bound read facet per inference if needed, not the tool catalog's capture
or an Environment selected by a transported ID. See [remote inference authority](../contracts-and-capabilities/operation-authority.md#remote-inference-sources).

The immutable `InferenceContextSnapshot` preserves the strategy's input order.
Strategy instructions come first, followed by retained and fresh source material
**together** in lexical Extension ID order, preserving each source's order.
Neither timing nor sorting confers trust or priority. Provenance and omission
diagnostics are not prompt text. See the [composer](../../../packages/orchestration/lib/src/context.dart)
and its [ordering and retirement tests](../../../packages/orchestration/test/inference_context_test.dart).

## Model invocation

Only after context is complete does the [host](../../../app/lib/core/orchestration_host.dart)
recheck strategy authority, allocate a Run-local `ModelInvocationId`, take the
[tool snapshot](tools-and-authorization.md#identity-and-materialization), record
model start, and invoke the provider. New inferences prepare new requests; an
issued request's semantic input and tool definitions are immutable.

The [streaming adapter](../../../app/lib/core/model_provider_host.dart) separates
nonterminal observations (such as text deltas) from authoritative, ordered output
items (text, native items and tool proposals). A successful stream exchange can
still yield an incomplete answer or a refusal. Only an explicit semantic terminal
establishes `completed`, `incomplete` (with a reason), or `refused`; invocation
failure is distinct from all three. Earlier
output remains evidence even on failure. EOF or transport failure before a
terminal is not completion; after a valid terminal the adapter does not wait for
transport cleanup or let its failure replace settlement. Strategies receive a
collected turn, not execution authority from a delta or a partial proposal.

Native envelopes can attach to an item or occupy independent ordered positions.
Live model/tool continuation preserves the items' order, cardinality and
provider-owned compatibility data without interpreting them as common reasoning
or durable Session meaning. Invocation-level terminal `nativeState` is evidence;
the host does not automatically feed it back. Durably retained native data is
never continuation input. Stock Chat freezes its own [historical projection](historical-access.md)
before the first inference, then appends current-Run items and correlated tool
results. Core does not inject history as instructions, and a provider cache
cannot replace semantic input. [ADR 0024](../../adr/0024-common-model-provider-capability.md)
and [ADR 0025](../../adr/0025-ordered-provider-native-model-items.md) explain the
streaming and item boundaries.

## Session routing affinity and Run-local state

Routing affinity is an optional performance hint, not conversation continuation
or a cache guarantee. A live Session controller reuses a securely generated
opaque routing ID across successive Runs only for the same provider registration
and exact model. Switching configured account, model or registration starts a
fresh route. The ID is not the product Session ID, is not shared across Sessions
and can disappear with the execution owner.

Each Run's adapter starts with **null provider affinity state**. Only that Run's
continuations can use state returned on its terminals; null clears it. The
provider owns compatibility, including authentication-owner checks. An invocation
already started keeps its input, and a late concurrent terminal cannot overwrite
newer retained state. Affinity is separate from request `nativeState` (still
null), cannot suppress fresh context capture, revive a binding or justify a
retry. Neither routing ID nor affinity state belongs in semantic events, [Run
evidence](evidence.md), Chat history or ordinary logs. The [adapter tests](../../../app/test/development/agent/agent_capability_adapters_test.dart)
exercise state isolation, exact replay and settlement during transport cleanup.
