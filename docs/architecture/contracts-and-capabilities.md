# Contracts and Capabilities

Role: Canonical architecture

Implementation status: Partial

This document owns the cross-system semantic boundary between typed transport,
callable provider selection, exact live bindings, and host access contexts.
Local packages own exact APIs, schemas, generator grammar, and runtime framing;
source/tests establish current behavior. This is not an IDL reference, protocol
manual, remote-extension implementation guide, or stock-provider inventory.

## Distinct concepts

| Concept | Question |
| --- | --- |
| Contract | How do typed values and operations cross a runtime boundary? |
| Capability | Which compatible provider handles callable semantic work? |
| Extension Point | Where and how may components participate in typed composition? |
| Live binding | Which exact active generation is this resolved operation bound to? |
| Configuration record | Which durable declared configuration is stored, independently of activation? |
| Provider identity | Which semantic callable provider is being discovered or selected? |
| Configuration context | Which backend-local configured service state does this exact generation route to? |
| Host invocation authority | Which host services may this exact remote operation call right now? |
| Host infrastructure access | Which explicit non-execution services may this exact backend generation call? |

Transport does not choose semantic provider identity, and provider identity does
not grant host authority. Extension registration does not imply Capability
semantics. A generated callable service can be directly routed without being an
advertised Capability. The [plugin system](plugin-system.md) owns broader typed
composition and each extension point's selection/composition rules.

## Contracts

Authored annotated declarations are the semantic source of truth for transported
values and operations. Values received across a runtime boundary are reconstructed
values, not shared Dart object identity or transparent remote objects. Prefer
immutable snapshot-style values; reconstruction alone does not guarantee deep
immutability of every authored value.

Generated clients, dispatchers, and codecs hide ports, framing, request IDs,
subscriptions, and serialization from normal plugin code. Declaration packages
remain lightweight and separate from compiler/generation tooling, following
[ADR 0004](../adr/0004-generated-typed-asynchronous-contracts.md) and
[ADR 0013](../adr/0013-contract-declarations-and-generation-are-separate.md).

Current native transport supports unary request/response and server streaming.
Streams open on listen, preserve item order, propagate subscription cancellation,
and apply backpressure: pausing limits producer advancement without retracting
work already admitted. Unary requests do not acquire a general cancellation API
merely because streaming supports cancellation. Transport completion and domain
settlement remain distinct; a domain contract may require an explicit semantic
terminal result rather than interpreting stream EOF as success.

Native dispatchers serialize ordinary admission by default. A service owner may
explicitly opt into concurrent admission when it enforces the necessary
per-Session or per-execution guards. This is a local admission policy, not a wire
change, general scheduler, or authority grant. Stream credit/cancellation bypass
ordinary admission in either mode. Dispatcher close fences new admission and
drains all admitted operations; it does not interrupt unary service work or replace
the owner's domain shutdown and dependency settlement.

ADELE does not currently provide general symmetric RPC, client streaming,
bidirectional streaming, ambient arbitrary callbacks, or general transparent remote
objects. Calls in both directions through explicitly scoped channels do not imply
those mechanisms. Exact declaration restrictions and generated behavior belong to
[`contract`](../../packages/contract/README.md) and
[`contract_codegen`](../../packages/contract_codegen/README.md), not this document.

### Generated artifacts

```text
authored contract declaration
    -> generated local transport implementation
    -> native/eval consumers
```

Declaration and generated implementation are separate concerns. Native generated
parts are derived, ignored local artifacts, not authoritative or committed source.
Frontend eval clients can be derived from the same declarations without creating
a second semantic contract. The bounded eval projection supports unary and server
streaming operations with scalar, nullable, JSON, list, and value DTO transport,
not every native contract shape.

Exact bootstrap, generation, checking, cleaning, and filesystem procedures belong
to [`contract_codegen`](../../packages/contract_codegen/README.md) and the
[development toolchain](../development/toolchain.md#generated-contract-artifacts).

### Transport version policy

Backend-host and plugin-backend protocols currently require exact version matching
and both use version 1. Before the first release, unreleased wire changes may
retain version 1. Prepared runtime, host, and backend artifacts must be rebuilt
coherently after wire changes: matching version numbers do not make old development
artifacts compatible, and no compatibility shim is promised for them.

Increment transport versions when released artifacts establish a real
compatibility boundary. Transport protocol versions are distinct from Capability
majors and installed-manifest schema versions; changing one does not implicitly
change the others.

## Capability semantics

A Capability selects a compatible provider for callable Action/Service work. It is
one specialization of extension composition, not a registry for every kind of
participation or every generated service.

| Kind | Semantics |
| --- | --- |
| Action | One-shot callable operation. |
| Service | Sustained typed callable capability. |
| Event | Notification of a fact, not provider-selected work. |

These describe semantic roles, not transport shapes. Events are not Capabilities
merely because they may later share registration or transport infrastructure.
Observers cannot change whether an announced fact occurred; generic Event
publication/subscription remains unimplemented. See
[ADR 0005](../adr/0005-actions-services-and-events-have-distinct-semantics.md)
for the decision rationale.

Compatible providers may number zero, one, or many; callers cannot assume exactly
one. ADELE owns default-provider selection, and a provider cannot declare itself
globally primary. Where the domain exposes alternatives, callers can explicitly
choose one. Explicit resolution must fail rather than silently fall back.
An advertised configured provider establishes a route, not proof that a credential
exists locally or that an external service accepts it. Credential/authentication
failure belongs to that selected invocation; it is not permission to resolve another
account or provider.

The current registry uses exact Capability-major matching and deterministic
rank/provider-ID ordering. That implementation is not the final preference or
Profile system. Resolution captures one exact generation-bound binding, not a
standing instruction to keep finding whichever provider currently has that ID.
See [`capabilities`](../../packages/capabilities/README.md) for registry behavior
and [profiles and configuration](profiles-and-configuration.md) for the separate
configuration/preference model.

### Model Catalog

Model Catalog (`dev.adele.model.catalog`, major 1) is an independently optional
callable Capability, separate from streaming ModelProvider inference. Its generated
`modelCatalog` service returns a finite typed observation through `listModels()`.
Inference availability does not imply discovery, and zero installed catalogs is a
valid application configuration. Provider-reported model IDs retain exact spelling;
optional display metadata remains unknown when absent. Inclusion is not confirmed
compatibility with ADELE's text/tool inference workflow or future availability.

For each exact model on that route the provider can report which explicit
`ModelReasoningEffort` requests it supports. Unknown is distinct from a known
empty set (no configurable effort) and from a set containing `none` (a real
request value). This does not report a default, establish authentication, or
guarantee that a later request will succeed. The observation is neither a
preset field nor Run admission authority: unspecified still omits the request
preference, and provider rejection never permits a silent downgrade.

The catalog registration declares an `AdeleProviderAssociation` to its exact sibling
ModelProvider registration in the same activation. The provider owns the semantic
configured-account relationship; the host validates provenance and captures the two
exact registrations under the rules below. Identical Provider IDs, Plugin IDs, or
configuration-context strings do not establish an association or account identity.
`listModels()` accepts no routing or authority parameters: the resolved binding
retains its connection, configured context, and generated service.

Authoring a [Model Preset](profiles-and-configuration.md#model-presets) needs no
catalog or inference registration. Its plugin-owned browser uses a mounted
editor's [associated access](#associated-access-from-field-editors) to list
configured inference providers and request their catalogs. Only the selected
backend can use its own network and credential access to answer a request.

Successful empty catalogs, declared semantic discovery failures, malformed transport,
and unavailable resolution remain distinct. Explicit selection never falls back.
Catalog access grants no inference, credential, or host execution authority.
Snapshots are immutable observations, not application-lifetime caches: another call
on an available route may observe changes without restart. Newly registered routes
are available to fresh discovery/resolution, while retired access never migrates to
a same-ID replacement. Prepared backend consumption uses the ordinary request-only
path and its release/admitted-call lifetime rules below; it does not gain the
field editor's association lookup. Exact DTO bounds,
failure codes, and generated APIs belong to
[`model_provider`](../../packages/model_provider/README.md).

### Provider associations and Environment eligibility

An advertised callable provider may explicitly associate with one direct sibling
provider in the same backend activation. The declaration names a Capability ID,
exact major, and Provider ID; it is a claim about the backend's own implementations,
not host authority. During activation the host resolves that declaration once and
checks actual registration ownership. Both direct host registration and ready
advertisements use the same activation bookkeeping. Forward references are allowed;
missing, incompatible, foreign, self, and chained references fail with activation
rollback. Associations do not cross backends or form a delegation graph.

The retained relationship joins two exact live registrations, not their semantic
descriptors, configuration contexts, or endpoint values. Multiple providers can
share one configuration context without becoming associated; explicitly associated
providers can use different contexts. Retirement of either registration makes the
relationship unusable, and replacement with identical IDs never repairs it. Ordinary
context-free calls remain independent of association eligibility.

The host can use this evidence for Environment-scoped selection. The app's
`CapturedEnvironmentCapabilities` captures the canonical Session's authoritative
Environment association synchronously, validates its product graph, then acquires
that Environment through `EnvironmentRuntime`. It retains one materialization
attempt, including failure, and its exact provider binding. It never substitutes
Task primary, follows later navigation, or re-resolves a retired captured binding.
Callable providers explicitly associated with that exact Environment provider are
eligible. Alternatively, a ready Capability exposure can opt into `environmentBound`:
it accepts a host-supplied Environment without naming or implementing its provider.
This strict boolean defaults to false and cannot be combined with `association`.
It neither implies a same-plugin relationship nor proves support for every
Environment or operation; provider-specific applicability remains plugin-owned.

The separate `environmentHostServices` declaration contains only the closed
`read` and `bufferedProcess` identities. It is default-empty, immutable, strictly
validated, and retained against the exact live registration. Unknown values and
duplicates fail activation; buffered-process opt-in requires `environmentBound`.
Retirement invalidates the declaration, and same-ID replacement inherits nothing.
Existing read-only declarations retain their read admission behavior. Process
eligibility instead requires the explicit entry, without binding the Capability
to a particular Environment implementation. Advertising either service grants no
authority or invocation token.

Capability selection and Environment authorization are separate. An explicit
Provider ID must name an eligible registration and never falls back. Without an
explicit ID, existing eligible siblings retain rank/Provider ID ordering and take
precedence; if there are none, exactly one independent Environment-bound provider
is required. Absent or ambiguous independent selection performs no call, regardless
of rank. This bounded rule is not a general applicability ranking system. The result
retains both exact registrations and their actual backend activations, which may
differ, while context-free `CapabilityRegistry.resolve` remains unchanged.

Association validation proves live registration provenance and the backend's
explicit declaration, not arbitrary native implementation semantics. It grants no
Environment reads, mutations, processes, host-service access, or invocation token.
Ordinary context-free generated service routing is unchanged; a contextual-only
service still rejects calls without host authority.
The separate [contextual unary admission](#contextual-unary-capability-invocation)
can authorize an exact eligible selection; selection alone never grants it.
The ordinary interpreted Capability bridge remains context-free; the separate
[prepared contextual bridge](#prepared-contextual-environment-reads) explicitly
authorizes eligible unary requests. Environment-bound exposure grants no services
on its own. Domain contracts and semantics remain entirely plugin-owned; a callable
provider is not inherently an Environment owner.

### Environment shell selection

An optional shell facet belongs to the same selected Environment provider, not a
second Capability or host-local process service. Its described shell profile is
execution information scoped to one Environment and one provider generation.
The opaque profile ID identifies that selection; neither it, the interpreter
description, nor the open dialect token is a credential, invocation authority,
durable configuration Profile, or universal shell registry entry.

The provider compares the command's expected profile ID with its current selection
at execution, before launching. A changed selection fails explicitly with
`shell_profile_changed`; absent support or an unavailable selection fails with
`shell_unavailable`. No mismatch or absence permits substituting an interpreter,
provider, or host-local execution. Working-directory confinement and interpreter
selection remain provider-owned. Calls reuse bounded foreground event/cleanup
semantics without creating durable shell sessions. Shell discovery is read-only
model-preparation data, separate from the operation-scoped authorized shell service
described under [remote model tools](#remote-model-tools). The provider surface and
profile description alone grant no execution authority; direct program/argv
execution remains unchanged. Exact values, validation, and
adapter behavior belong to the [Environment contract](../../packages/environment/README.md#shell-commands).

## Live discovery and exact binding

```text
current provider/extension set
    may change
fresh resolution
    can see a new generation
captured binding
    remains tied to one exact generation
retirement
    makes that binding stale
replacement
    requires fresh resolution
```

Stable semantic IDs do not make stale executable bindings live again. Consumers
retain and validate their exact bindings at invocation and relevant asynchronous
settlement boundaries; they must not silently re-resolve on continuation. This
applies to Capability providers, remote extension contributions, owning-backend
frontend calls, and execution-scoped remote operations that capture a binding.

Binding lifetime and transport-resource lifetime are not identical: registration
retirement invalidates access through a Capability binding, but is not a universal
revocation mechanism for previously extracted low-level channels. Those channels
remain tied to their captured connection, never a replacement. Consumers must
still enforce the retained binding's liveness. See the
[general registration/binding model](plugin-system.md#live-discovery-and-exact-captured-bindings)
and [`plugin_runtime`](../../packages/plugin_runtime/README.md).

## Backend-ready advertisements

```text
prepared installation
    backend artifact exists
backend starts
    -> ready handshake advertises live capability/extension exposures
host activation
    -> registers exact-generation providers/contributions
```

Installed metadata describes prepared availability, not live backend Capability
or extension exposure. Each omitted exposure list means zero contributions of
that kind, independently of the other list. `PluginId` comes from the installation
and connection, not the advertisement payload. Advertisements belong to that
exact backend generation; readiness alone is not a registry registration.

Host activation validates and adapts advertisements into the existing registries.
Invalid or unsupported exposures and registration failures fail the attempt with
coherent rollback of its partial registrations, not unrelated registrations.
Retirement removes only the owning generation's registrations, never replacements.
This is rollback across the registration attempt, not a promise of transactionally
invisible publication across registries.

Ready advertisements are neither invocation authority nor general configuration
or Profile state. Exact exposure fields belong to
[`contract`](../../packages/contract/README.md); registration, rollback, and
retirement mechanics belong to
[`plugin_runtime`](../../packages/plugin_runtime/README.md#ready-registrations).
See [plugin layout](plugin-layout.md#prepared-installation-snapshot) for the
installed-metadata boundary.

### Dynamic Capability publication

A running backend can add, replace, and retire its own callable provider groups
without changing its connection or backend generation. The public
`AdeleCapabilityPublisher` uses the existing generation-scoped infrastructure
transport. Normal application bootstrap grants this service as a continuation of
ready-advertisement authority: backends already choose the callable providers they
advertise, and changing the time of advertisement does not grant another domain's
authority. A separate prepared opt-in would not narrow that existing authority.
Standalone hosts still choose whether to install the mediator. No consumption,
credential, Environment execution, frontend, or dynamic extension permission follows.

The host binds the mediator to the actual connection, then attaches its exact
successful `PluginBackendActivation`. Before attachment publication fails explicitly;
readiness alone does not complete registration. Caller-supplied plugin/generation
selectors are rejected. Private group handles identify exact owned registration
occurrences, never a Provider ID lookup into another backend's registrations.

Initial ready registrations and later publications share the same capability owner,
registry, provider ownership checks, retirement observers, and consumer resolution.
Adopting an initial group verifies original live registration occurrences and their
full advertised metadata without re-registering them. The subset must include both
ends of every association it touches. Later publication groups are likewise
association-closed: an association must resolve to an exact member of that candidate
group, not a matching provider from another account, group, or generation. Retirement
of either exact member invalidates the relationship; same-ID replacement never repairs it.

Replacement has explicit ordering, not transactionally invisible publication:

1. The backend prepares new services and immutable routes before requesting change.
2. The host validates identities, service/context grammar, ownership, candidate
   associations, and collisions, including unavailable-but-still-registered entries.
3. The host fences the exact old registrations and notifies retirement observers.
4. It registers the candidate as fresh exact bindings and captures its associations.
5. The backend retires the old routes and releases resources after their admitted
   work settles, independently of fresh host selection.

Mutations are serialized for the activation; generation retirement fences pending
and future mutation without waiting behind it. Invalid or conflicting candidates
leave healthy prior registrations untouched where rejection is knowable before
retirement. Failure after retirement rolls back only new registrations acquired by
that attempt and reports an explicit unavailable replacement; it never resurrects
old bindings or selects a fallback. Reentrant observers can make a previously valid
candidate fail. The synchronous registry does not provide a cross-registry transaction
or reserve a preflight result. Unrelated providers and extension registrations remain
owned and active. Backend retirement removes initial and dynamic registrations.

Stable semantic Provider IDs may remain equal across replacement, while
`old.isSameRegistration(new)` is false. An existing Run retains its exact provider,
model and reasoning effort. Later invocations through its retired binding fail
explicitly, without re-resolution; an already-admitted operation may settle on its
old transport. Deliberate retirement or credential revocation can still interrupt
affected work and does not promise effect rollback. Unrelated providers and Runs
are not retired by the group operation.

The mediator permits at most **64 live group handles** and **64 pending mutations**
per connection; each group candidate contains **1..64 members**. It uses
bounded request values and fixed value-free failures, and releases retired group
bookkeeping rather than accumulating replacement history. A lost acknowledgement
is an uncertain outcome, not evidence of rollback or permission for automatic retry.
Registration ownership remains with
the activation even if a publication handle is lost, so generation shutdown cleans
up every acquired registration.

See [backend support](../../packages/plugin_backend_support/README.md#capability-publication)
for the public facade and failure vocabulary, and
[`plugin_runtime`](../../packages/plugin_runtime/README.md) for native lifecycle APIs.
This mechanism does not own Settings notifications, record comparison or capture
ownership. OpenAI composes it with credential captures and retireable routes in its
[explicit configured-refresh lifecycle](profiles-and-configuration.md#configured-openai-providers).
Each target's inference/catalog pair is one association-closed group. Startup pairs
are adopted only when first changed, not eagerly at readiness; adoption preserves
their original exact registrations without exhausting finite handles for untouched
records. A preflight refusal preserves registrations, not proof that a separately
captured credential is still current. Uncertain publication blocks further OpenAI
refresh until backend restart, without stopping unrelated data-plane routes.

[Settings record apply](profiles-and-configuration.md#applying-confirmed-record-changes)
uses a **trusted, nonadvertised default-context service**, not a provider-selected
Capability or a frontend grant. The host retains the exact `InstalledBackendActivation`
and connection, calls `validate()` before the unary request and after the await, and
does not re-resolve a replacement. The connection reserves the control's service
ID against ordinary channels. Its private apply path selects the declared handler
in the default context and sends only `recordId`, never an endpoint, credential,
capture handle or host invocation context. The
[OpenAI backend](../../plugins/openai/packages/backend/README.md#explicit-configured-refresh)
owns its control implementation; record apply needs no OpenAI import or IDs in the app.

### Saved credential presentation access

A saved managed slot can select one prepared `settingsCredentialPresentation`.
The host opens only the **captured owning backend's default configuration
context**. The bridge checks one dedicated service, a finite allowlist of local
method names by unary/stream kind, and the exact `record: {recordId: ...}`
selector on the immutable request snapshot. Missing or additional selector
keys, sibling IDs, and wrong operations are rejected. The installation may
not reuse that service for different presented slots or for record apply. The
service's strict typed contract fixes collection/type/slot and validates its
other arguments; the desktop does not decode authentication intent or status.

The interpreted entrypoint receives the saved ID, not a route or storage grant.
Only the scoped owning bridge is installed, including when its low-level stub is
called directly. Existing payload bounds, safe settlement and stream credit and
cancellation apply. Admission (on listen for a stream) requires the original live
record baseline, mount, frontend registration and owning backend generation.
Read-only settlement requires all four as well. A descriptor can name a bounded
subset of its allowed operations as mutating: at most one exact invocation per
mount may settle after the saved baseline is retired. It retains the other lifetime
checks and cannot admit another invocation. A read-only admission query helps the
frontend disable obsolete controls; it does not grant access. Actual retirement
withdraws streams and fences delivery, not necessarily work already submitted.
`managesCredentialSlots` authorizes no frontend operations. The OpenAI grant is
unary `readStatus`, `change` and streaming `authorize`; only the last two mutate.

### Configuration context

A configured semantic/provider instance is a persistent/logical concept. Its live
endpoint instead routes through a `configurationContext`: an opaque backend-local
context for configured service state within one exact generation. Several
providers/services may share a context, and one plugin generation may expose
several provider instances and contexts without separate installations.

The route captures connection, configuration context, and service; semantic method
payloads do not select or override them. A routing context is not a persistent
account record, Profile state, a credential, semantic provider identity, or a
general host-authority token. General configured-instance persistence and Profile
management are not established by these live routes. See
[ADR 0027](../adr/0027-generation-bound-plugin-configuration-contexts.md),
[profiles and configuration](profiles-and-configuration.md), and
[`capabilities`](../../packages/capabilities/README.md).

`AdeleConfigurationContextRouter.registerContext` installs a service-map snapshot
at startup or later and allocates a fresh opaque route identity. Dynamic contexts are
never reused within that router, and their dispatchers cannot be shared with another
active or draining route. An old route is never rebound to new configuration.
Route retirement synchronously bars new requests/stream opens but retains exact
admitted dispatcher ownership. Stream credit, cancellation, and transport terminals
continue to the original dispatcher regardless of replacement. The route drains
handler cleanup and transport stream lifetime before closing its dispatchers;
a domain-level terminal event alone is not transport completion. Whole-router close
instead fences all admission and force-closes active and retiring dispatchers under
the existing shutdown semantics. A paused stream or hung operation can delay graceful
retirement indefinitely; no timeout silently retargets work or frees its dependencies.

Backend startup may additionally carry installation-owned nonsecret configuration
records explicitly requested by `consumesRecordTypes`. The application captures
these through its configuration worker after prepared discovery; the shared host
validates and delivers the immutable payload to that exact spawned generation.
This is startup data, not a callable capability, ready advertisement, provider
registration or host-authority token. A stable record ID is not a
`ConfigurationContextId`, `ProviderId` or credential authorization, and delivery
does not create any of them. Credentials and their references are excluded.
The [configuration model](profiles-and-configuration.md#backend-record-snapshots)
owns projection, failure and snapshot-lifetime semantics; backend support owns
the bounded transport representation. Credential access requires the separate
[generation grant](#backend-credential-access); configured provider materialization
remains a distinct boundary.

OpenAI implements that materialization inside its backend: each valid captured
OpenAI API or ChatGPT record has stable, distinct inference/catalog Provider IDs
and one fresh opaque live context per revision, including its startup revision. Its
`modelProviderServiceId` and `modelCatalogServiceId` dispatchers share that route in
the existing `AdeleConfigurationContextRouter`. Refresh preserves semantic IDs while
publishing fresh exact registrations and association evidence on a new route. All
such routes share one backend generation; model IDs and generated method payloads
never select the configured account. Retirement keeps already-admitted operations
on the old dispatcher but bars new calls, including through previously extracted
channels; held bindings never follow the replacement. The revision retains its
credential-scope lease until its exact route drains, not merely until publication
or a model-domain terminal event.
Unknown contexts or services fail closed, without routing through the default
context or another record. Mapping belongs to the
[OpenAI backend](../../plugins/openai/packages/backend/README.md#configured-api-key-instances),
while immutable revisions, refresh and restart behavior belong to the
[configuration lifecycle](profiles-and-configuration.md#configured-openai-providers).

### Strategy-compatible Session input

The existing orchestration strategy exposure can explicitly opt into the supported
generated Session-feedback service. Compatibility belongs to that exact strategy
registration and its route, not to arbitrary service presence or plugin identity.
The adapter retains its configuration context and backend generation and validates
them through admission and settlement. The requesting consumer receives only a
Session-bound semantic target, never an arbitrary backend channel or authority
token. Feedback uses generation-scoped storage, not an execution host invocation.
See [Session feedback acceptance](execution-model.md#session-feedback-acceptance)
for identity, receipts, uncertainty and the separation from Run scheduling.

### Remote Commands

Context-free backend Commands reuse `AdeleExtensionExposure` in backend readiness,
not installed frontend descriptors or a Command-specific envelope. The app adapts
the advertised semantic identity, label, and opaque implementation route into the
existing Command extension point. Generated invocation captures the exact backend,
configuration context, and service; the route payload distinguishes implementations
within that service without selecting a generation or granting authority.

The remote Command service has only unary invocation, no availability operation
and no host invocation context or host services. Availability is a local liveness
check under the [Command domain's synchronous admission rules](plugin-system/commands.md#resolution-and-admission).
Registration retirement after admission does not generically cancel the operation
or invalidate successful completion; actual transport termination may fail it.
No invocation token or empty operation-scoped grant is manufactured for this call.
Separately configured backend infrastructure access is not enlarged by implementing
a Command. Exact contract and metadata shape belong to
[core extensions](../../packages/core_extensions/README.md#remote-commands).

## Prepared backend Capability consumption

An independently prepared native AOT backend can consume another backend's public
callable Capability through `AdeleCapabilityConsumer` in
`adele_plugin_backend_support`. The backend component declares the exact Capability
ID/major pairs it may consume; the default permits none. These declarations are
separate from ready-time provider advertisements and from frontend permissions.
They require neither a frontend nor an available provider. Missing providers do not
create startup dependencies, trigger activation, or supply a built-in substitute;
a later explicit discovery/resolution may see newly available registrations.
Unlike owning-backend frontend access, no sibling configuration context supplies
the peer route. Unlike prepared frontend Capability access, authorization and
handles belong to the consumer backend generation, not a presentation scope.

The host mediates this context-free, unary-only route through the generated
`BackendCapabilityConsumerService`, bound to the consumer generation's existing
infrastructure context. It reuses `bindInfrastructure` and the reverse transport,
not direct peer ports, general symmetric RPC, or a second provider registry.
Normal application bootstrap adds the service only for declared consumers while
preserving separately configured infrastructure services, including Project storage.
Conflicting service entries fail rather than replacing an existing dispatcher.

Discovery returns compatible peer-backend metadata in registry order, not a live
executable binding or a replacement selection policy. Resolution uses the registry's
normal exact-major/default or explicit-provider semantics, then validates the
selected generated service identity, actual activation ownership, and exact
configured connection. Matching PluginId, ProviderId, or endpoint metadata is not
provenance. An unsupported, in-process, self, or mismatched selected target fails
without searching for a lower-ranked provider or alternate decoder. No provider
is a normal unavailable result, not permission to call a private service.

Successful resolution captures one exact provider registration, connection,
configuration context, and service behind an opaque consumer-generation-local
handle. The plugin supplies its own generated semantic client over the returned
request-only `AdeleRequestChannel`, never an `AdeleStreamChannel`. The app does not
import that semantic contract, recognize its methods, or decode its DTOs. Method
payloads cannot override the captured route, select private services, or transport
host authority. Relay requires a generated method identity in the captured service's
namespace; bare backend lifecycle controls are rejected before transport.
Structured values and declared failures cross the existing
generated boundary; unexpected failures do not disclose native diagnostics.

Handles have a fixed per-generation bound and require explicit release when no
longer needed. Each new invocation validates the retained registration and consumer
access, without re-resolution. Provider registration retirement fences new calls,
but an admitted unary operation may settle through its original live transport
while the consumer and handle remain valid. Release and consumer-generation
retirement fence new admission and late publication; they neither cancel nor roll
back already-admitted provider effects. Backend termination may fail pending work.
Same-ID replacement never repairs captured access; only fresh resolution can see it.

The mediator admits control operations concurrently so a pending unary call cannot
block release or independent peer work. Backend receive loops must continue handling
reverse responses while their forward dispatchers await results. Calls belong after
the consumer's ready handshake: backend initialization and shutdown must not wait
for new peer invocations, since the shared host serializes lifecycle commands.
Self-selection is rejected, but arbitrary recursive/cyclic peer composition has no
scheduler or deadlock guarantee. There is no unary transport deadline: an
unresponsive provider or unsupported cycle can remain pending indefinitely while
the connections and consumer grant stay live. Backend/host termination or consumer
grant revocation settles the relevant transport; releasing a handle fences
publication but does not cancel already-admitted provider work.

This infrastructure grant supplies no operation-scoped host token, canonical
Session/Environment, Environment service, execution, or approval authority. An
enclosing operation's authority is not propagated to the selected provider.
Providers retain only their separately established access. These host API checks
do not sandbox native AOT code at the OS level. Streaming consumption, contextual
backend calls, authority propagation, and cyclic/recursive backend composition
remain outside this route; it is not arbitrary plugin-owned Extension Point
transport.

Exact declaration shape belongs to the [runtime catalog](../../packages/plugin_runtime/README.md#prepared-catalog),
the public facade to [backend support](../../packages/plugin_backend_support/README.md#capability-consumption),
and application ownership to [backend Capability hosting](../../app/README.md#backend-capability-consumption).

## Prepared frontend Capability consumption

An independently prepared frontend can discover and resolve callable Capabilities
through the public `adele_ui/capability_bridge.dart` facade. Prepared Main Content
panes opt in with data-only Capability ID/major declarations; the default grants
none. Initializers, input actions, finite operations, and other presentation roles
do not receive this access. Missing providers do not prevent frontend preparation
or activation. This is callable Capability consumption, not participation in
arbitrary plugin-owned Extension Points or a merger of the two registries.

Discovery returns current provider metadata, separately from resolution. Resolution
delegates to `CapabilityRegistry`, including its default order and explicit-provider
failure behavior, then checks the consumer's expected generated service identity
and supported request-channel endpoint. An incompatible selected provider fails;
the bridge does not search for a substitute decoder or lower-ranked provider.
The plugin-owned generated client receives an ordinary `AdeleStreamChannel` facade.
The app neither imports the semantic contract nor adapts its methods or DTOs.

The host retains the exact provider registration and its already-captured backend
connection, configuration context, and service. A presentation-local opaque handle
indexes that access, not a semantic ID or another global registry. Subsequent calls
never resolve again. Handles cannot cross presentations, select configuration
contexts, or name private services; request data cannot override the route.
Explicit release and presentation retirement dispose handle bookkeeping and
observations. Retained handles have a fixed per-presentation bound.

Every new call validates the captured registration and presentation. Registration
retirement alone does not reject an already-admitted unary completion: the captured
transport may finish while that same presentation remains live. Backend termination
may instead fail pending work. Streams open lazily and preserve existing transport
pause/resume/cancellation; provider retirement cancels observations, including idle
or paused ones, and fences queued items. Handle release, frontend retirement, pane
departure, or presentation replacement fences late publication and new admissions,
without stopping independently owned backend work. Reusing semantic IDs never
revives old access; only a fresh resolution can see a replacement.

This route shares structured-data transport and safe evaluator settlement with
owning-backend access, not its provider-selection or ownership policy. Interpreted
unary settlement preserves generated DTOs or reports failure without reconstructing
native exceptions or disclosing diagnostics. Stream failures use safe generic text.
The supported generated eval projection remains bounded; there is no schema
negotiation, runtime reflection, or arbitrary Dart object transport.

The context-free `capabilities` declaration and its discovery/invocation supply no
contextual Session/Environment, process, storage, approval, or execution authority.
No empty host-invocation token
is manufactured. [Association eligibility](#provider-associations-and-environment-eligibility)
does not extend this route. See the
[public bridge API](../../packages/ui/README.md#interpreted-bridges),
[descriptor schema](../../packages/plugin_runtime/README.md#prepared-catalog), and
[application Capability bridge](../../app/lib/frontend/capability_access_bridge.dart).

### Associated access from field editors

A `settingsFieldEditor` descriptor can separately declare pairs of **observe**
and **invokeAssociated** identities. Each identity includes a Capability ID,
major and generated service ID. Without an exact declared pair there is no
access. Observation returns provider IDs and display names. It grants no
invocation of the observed service, no direct lookup of the associated service,
and no channel to the editor's own backend. Other presentations in the same
artifact do not share this authority.

On explicit capture, the host requires one eligible associated registration,
using the observed registration's actual backend owner and the explicit sibling
association. Ranking never resolves ambiguity. The opaque handle captures
**both** registrations and their backend generation; it only admits unary calls
to the associated service. Unlike direct pane access, an associated result is
useful only while the relationship remains valid: the host checks the exact pair
at admission, settlement, and when a consumer validates a previously offered
choice. New discovery can see a replacement, but cannot repair the old handle.
Dismissal releases browser captures; unmounting or revoking the editor disposes
its access. Late results cannot authorize a choice. This neither cancels backend
work already admitted nor changes ordinary Capability consumers' settlement rules.

### Prepared contextual Environment reads

Mounted prepared Main Content panes may separately declare
`environmentReadCapabilities`, a default-empty allowlist of exact Capability
ID/major pairs. This is an explicit prepared access boundary, not a consent UI,
Profile, general permission system, or OS sandbox. It neither implies nor follows
from the context-free `capabilities` allowlist. Provider absence never blocks
preparation or activation. Initializers, input actions, finite operations, other
presentation roles, and unmounted/background code receive no contextual access.

The public `adele_ui/environment_capability_bridge.dart` API resolves an optional
explicit Provider ID asynchronously to an opaque presentation-local handle. The
host captures the actual mounted pane's canonical Session, not caller-supplied
identifiers. Each explicit resolution creates a fresh `CapturedEnvironmentCapabilities`
before asynchronous provider work. It selects an exact sibling-associated or
independent Environment-bound provider under the [eligibility rules](#provider-associations-and-environment-eligibility);
explicit ineligible/unavailable providers fail without fallback.
Nonprimary Session Environments work identically. Resolution validates the expected
generated service identity and never exposes a backend, configuration context,
native authority object, or invocation token to interpreted code.

The handle retains that exact selection. A generated client receives an ordinary
request-only `AdeleRequestChannel`; the app does not import the plugin's contract,
decode its DTOs, or recognize its methods. Each unary request reuses
`invokeEnvironmentCapabilityWithRead` and receives a fresh read-only grant.
Concurrent requests have independent operation contexts, including requests through
the same handle. Neither payload identifiers nor forged invocation metadata can
change the captured route or authority. Only the existing authorized Environment
read service is supplied; mutation, process, storage, approval, model execution,
and arbitrary host services are not granted.

Handle release, pane departure/replacement, frontend retirement, and shutdown
synchronously revoke outstanding grants through the helper's external retirement
observer, before asynchronous backend cleanup. Exact callable, Environment-provider,
and backend retirement retain the same revocation semantics. New admission and
late successful publication fail closed. Revocation does not cancel or roll back
already-admitted backend effects. Results belong only to the originating live
presentation; repeated semantic IDs never revive a handle. Fresh explicit resolution
may see replacement registrations without repairing earlier captures.

The bounded handle table also reserves capacity for pending resolutions. Failed
resolution releases its slot, while explicit release or presentation teardown
discards retained selections and operation observers. Shared `BackendInvocationBridge`
owns structured copying and safe evaluator settlement, as for C1; there is no
second transport or provider registry. Contextual streaming, contextual backend
consumers, and portable arbitrary plugin-owned Extension Point contributions remain
outside this boundary.

### Prepared contextual buffered processes

`environmentBufferedProcessCapabilities` is a separate default-empty Main Content
allowlist of exact Capability ID/major pairs. The public contextual bridge exposes
`resolveEnvironmentBufferedProcessCapabilityProvider` alongside the read resolver.
Both use the same opaque handle table, request-only generated client channel,
settlement mechanism, and presentation lifecycle. The process resolver captures
the canonical Session and performs unchanged Environment-eligible selection first,
then requires the selected provider's explicit `bufferedProcess` permission. An
ineligible selected sibling fails rather than being replaced by an independent
provider; explicit Provider IDs never fall back. Missing providers and mismatched
generated service identities fail without substitute execution.

The declaration permits invoking the selected semantic Capability, not calling a
generic process API from interpreted code. Context-free `capabilities`,
`environmentReadCapabilities`, initializers, input actions, finite operations, and
other presentation roles acquire no process authority. The handle retains its
grant kind: every request gets a fresh operation context supplying exactly
`AuthorizedEnvironmentBufferedProcessService`, with no read, mutation, foreground
stream, terminal, storage, or other host service. A read handle continues to supply
only `AuthorizedEnvironmentReadService`. Supporting both in one invocation would
require deliberate additional authorization, not automatic service union.

The native `invokeEnvironmentCapabilityWithBufferedProcess` helper shares the read
helper's exact capture and retirement path. It validates the frontend lifetime,
provider permission, both registrations and backend generations, canonical
Environment materialization, and service identity. The outer request goes to the
Capability backend; its operation-scoped reverse request returns through the host
to the captured Environment provider, even on another backend. The host does not
rediscover the Environment, derive a local path, or execute a process itself.
Neither plugin needs the other's implementation, and request payloads cannot
select an Environment. Foreign, missing, expired, or wrong-kind host tokens cannot
acquire this service.

The service reuses the Environment's bounded binary request/result and declared
failures, preserving stdin/stdout/stderr bytes without interpreting them as text.
Its no-argument captured-identity query returns the same operation's Session and
Environment identity under these exact liveness checks, not a selector, read
grant, or way to recover identity after retirement.
Authority is checked immediately before forwarding and after settlement. Outer
completion/failure, handle release, pane departure, provider retirement, or either
backend's termination revokes the grant and fences late successful publication.
Concurrent invocations have independent contexts, and a completed context cannot
be reused. Revocation is not process cancellation or rollback: an already-started
command may have changed the Environment even when publication is denied. The
host performs no automatic effectful retries or duplicate redispatch. Missing
buffered-process support is a declared failure, never a local execution fallback.

### Plugin-owned change snapshots

The stock [Diff Viewer](../../plugins/diff_viewer/README.md) owns the public
`ChangeSetSourceService` contract and its immutable file/hunk/line DTOs. The
application neither imports that contract nor decodes review data. Git's stock
backend implements it as a separate contextual-only, explicitly Environment-bound
service with the `bufferedProcess` host-service permission, not a sibling provider
association. The host captures the canonical selected Environment and supplies only
the authorized buffered-process service. This works with the stock Git Worktree
provider or an independent compatible provider; the request contains no caller-selected
Environment, repository, branch, or baseline. Ambiguous independent providers fail
selection rather than silently preferring Git or a primary Environment.

For snapshot reads, Diff's mounted Main Content pane declares the corresponding
`environmentBufferedProcessCapabilities` entry. Each initial load, scope change, or deliberate
refresh resolves fresh eligible access, invokes one finite generated unary
snapshot, then releases the handle. It uses the contextual settlement and retirement rules above,
not context-free discovery, backend affinity, automatic activation, or a second
review registry. Provider absence is unavailable, distinct from a successful empty
snapshot. Unsupported files remain represented; bounds or inspection failure must
not be published as a complete clean result.

The service provides `snapshotUnstaged()` for working tree relative to index plus
nonignored untracked additions, and `snapshotUncommitted()` with separate
staged and unstaged snapshots and a conflict collection. Uncommitted is a layered
union, not a net working-tree comparison: a path may occur in both layers even
when the edits cancel relative to HEAD. Unmerged entries are conflicts, not
ordinary staged approval. `snapshotTaskChanges()` composes a committed snapshot
with that same uncommitted result. Committed means the net tree difference from
the selected Git-backed Environment's exact retained baseline to captured HEAD, not
commit history or a flattened baseline-to-working-tree patch. Baseline and branch
provenance belong to Git-owned `adele_git_task_anchors`, enrolled atomically through
the [prepared establishment result](product-model.md#prepared-establishment-state).
There is one anchor per Environment and no historical baseline in Worktree provider
state or live objects. The backend's generation-scoped Project storage client reads
the exact Session/Environment association observed through the process grant;
neither caller-selected contract parameters nor Task-wide inferred state select it.
Missing or inconsistent Task baseline/branch identity fails without substitution,
independently of the other scopes' availability.

All layers in a request share one bounded backend observation, canonical
Environment capture, aggregate limits, index observation, and captured HEAD identity;
the frontend does not concatenate independent calls. The methods take no authority
parameters and share the same Capability and generated service. Matching native
and EVC artifacts are rebuilt under the pre-release compatibility policy.

Review semantics belong to Diff, while Git-specific enumeration and limitations
belong to the [Git plugin](../../plugins/git/README.md#changesetsource). This read-only
boundary grants no staging, approval, mutation, process, or execution authority to
the frontend and does not establish arbitrary portable Extension Point transport.

### Plugin-owned hunk approval

Diff's separate `ReviewApprovalHandlerService` owns hunk and complete-file approval
semantics; ChangeSetSource remains read-only. Stock Git advertises an independent
Environment-bound handler with only the buffered-process host-service declaration.
The mounted Diff descriptor separately declares the exact approval Capability/major
alongside inspection. Neither declaration implies the other. Both use the existing
contextual bridge and operation-scoped authorization; the frontend receives no
authorized process client, native exception bridge, or Git-specific host service.

The frontend preserves the displayed snapshot's typed path, layer and opaque
provider revision, plus a hunk index only for individual hunk selections. Complete-file
eligibility has its own nullable provider revision and cannot be inferred from
individual hunk eligibility. Only explicit Approve/Unapprove actions invoke the generated
mutation client. Git stages or unstages one supported hunk or complete text-file
change with one index-mutating operation in the captured
Environment's index, which remains authoritative approval state; no separate review
database, working-file mutation, baseline update or Worktree association is involved.
Unsupported entries and unavailable approval access remain read-only independently
of snapshot and Source availability.

Handles capture exact eligibility while each request receives fresh admission.
Pending actions, refresh/scope fencing and explicit release obey the contextual
lifetime rules above. Confirmed success is followed by a fresh snapshot rather than
optimistic row movement. An unconfirmed result invalidates displayed selections and
requires a deliberate refresh; safe interpreted settlement cannot prove unchanged
index state, and neither retirement nor release promises rollback. Exact supported
targets and bounded mutation semantics belong to the
[Git handler](../../plugins/git/README.md#reviewapprovalhandler); presentation and
recovery belong to [Diff](../../plugins/diff_viewer/README.md#presentation).

## Own-backend frontend requests

Prepared frontends can use generated unary and server-streaming clients to call
explicitly allowlisted services on their captured owning backend. This is direct routing to one exact
backend generation and configuration context, not Capability provider discovery.
The prepared descriptor constrains allowed services; interpreted frontend code
cannot select an arbitrary PluginId, configuration context, or service.

The host validates captured ownership and presentation or finite-operation lifetime
before dispatch and after settlement. Streams admit on listen, validate each
delivered item, and propagate pause/resume/cancellation through the existing
transport. Owner retirement cancels active observations, including idle/paused ones;
presentation or operation retirement fences queued callbacks and cancels
subscriptions without stopping independent backend work. Malformed stream items
and safe eval error/done delivery affect the
observation, not the producer's domain outcome. Generic prepared hosting does not
require Session or strategy presentation. Where owning-backend strategy affinity
is required, it must
prove the strategy's exact registration origin, not merely matching semantic IDs.
Missing, retired, or mismatched ownership fails explicitly, without retargeting or
native/in-process fallback. Same-plugin identity alone grants no arbitrary service
access.

Rich activity and Session-content Inspection and declared read-only console content
reuse this routing without resolving or materializing a Session strategy. Their
Session and occurrence identities (including Run/tool identities only for activity)
select plugin-owned content as ordinary request data,
not host-invocation authority. The host captures the owning installation's exact
live backend/configuration route and applies that descriptor's service allowlist;
frontend code cannot promote an identity into execution, Environment, or approval
access. Compact activity presentation does not acquire an owning-backend channel.
Unavailable observation preserves independent factual presentation, not a backend
fallback. Safe interpreted Future settlement preserves success values or reports
failure without native diagnostics; it neither widens access nor changes the
producer's domain outcome.

Session-content Inspection captures the renderer's owning installation independently
of the plugin that requested the view. Its fact bridge exposes no request channel
or execution authority; optional `backendServices` is a separate explicit grant,
captured with the exact backend generation or its absence. Only retrieval-only
service contracts belong in that allowlist. The transport restricts service IDs,
not a method's effects, so declaring a read/write service would not make it read-only.
Providers retain content lookup/validation semantics; knowing an occurrence ID
does not grant a route or host authority. No arbitrary backend discovery or
Session/Environment host-service token is supplied.

For explicitly resident console content, the owning-backend channel and
subscriptions follow the resident lifetime, not the selected-tab interaction
epoch. A hidden resident may keep observing through its existing descriptor
allowlist and exact backend route. Deselection immediately revokes user
interaction, but does not cancel those resident reads. Eviction, working-set
departure, content removal, host close, or owner retirement revokes the resident
and its observation; neither reselecting a tab nor registering the same IDs revives
old grants. Queued actions and asynchronous user-interaction completions validate
the exact epoch captured when initiated, separately from resident liveness.
This split grants no new execution or capture authority and does not change
transport backpressure or independent backend work. See
[console lifecycle](plugin-system/presentation.md#shared-console) and the
[UI bridge map](../../packages/ui/README.md#interpreted-bridges).

Chat's `ChatSessionService` is a generated plugin-internal service reached through
direct/owning-backend routing; it is not an advertised Chat Session Capability.
Chat installs its Session dispatcher on the backend router but advertises only its
orchestration strategy through extension exposures. Explicit native consumers
likewise use the captured backend/context rather than Capability resolution.

Chat's separate generated `ChatFeedbackInspectionService` exposes only
`readAcceptedFeedback(sessionId, occurrenceId)` on `chat.feedbackInspection`.
Its prepared Session-content renderer allowlists that service, never the mutable
`chat.session` or remote feedback acceptance service. The captured Session and
canonical user-entry reference select retained data; the backend validates the
persisted relationship independently. Structured return values are Chat-owned
generated DTOs projected from the existing public feedback semantics, not another
JSON representation. Absence, invalid requests, unavailable storage and corrupt
retained data are distinct safe declared failures. A failed read is not evidence
that acceptance never occurred.

Exact channel and descriptor behavior belongs to
[`plugin_runtime`](../../packages/plugin_runtime/README.md#own-backend-requests)
and [`ui`](../../packages/ui/README.md#interpreted-bridges). Chat-specific ownership
belongs to the [Chat README](../../plugins/chat_strategy/README.md).

### Frontend behavioral operations

Frontend behavioral extensions can execute through host-supplied bridges without
becoming backend Capabilities or receiving backend host-invocation authority.
Their composition and prepared-component boundaries belong to the
[plugin system](plugin-system.md#backend-and-frontend-composition) and
[plugin layout](plugin-layout.md#prepared-frontend-descriptors). Bridge APIs and
the Local Directory example belong to [`ui`](../../packages/ui/README.md#interpreted-bridges)
and the [Local Directory Project plugin](../../plugins/local_directory_project/README.md).

Context-free prepared Commands use the same finite-operation evaluator path with
an empty bridge set. Their no-argument entrypoints must complete with void/null;
neither descriptor declaration nor invocation supplies product context, native
callbacks, owning-backend access, directory picking, filesystem/process services,
Session execution, or retained presentation state. Unavailable bridge calls fail
normally. The frontend generation owns operation revocation, while the
[Command domain](plugin-system/commands.md#resolution-and-admission) owns exact registration and
unique enabled-state admission. Context-free Commands receive neither the opt-in
Session Command bridge below nor an authority token.

The additive `sessionCommand` form instead receives one positional `String`
containing the selected Session ID captured synchronously at admission. Its optional
`backendServices` declaration grants only existing generated unary/server-streaming
access to its own exact prepared installation's captured backend and default
configuration route. No plugin, configuration, or backend selector is supplied by
the operation. Matching semantic IDs from another installation cannot satisfy
ownership, and replacement never repairs an admitted operation. Frontend-only
operations need no owning-backend bridge. Backend readiness is locally observable;
service health is an invocation outcome, not something availability probes.
The finite operation must await its intended work: returning ends bridge access,
including any streams or Futures it started but did not await.

This supplies neither a live Session object nor a product store, lifecycle
coordinator, database connection, generic host-invocation token, or authority for
filesystem, Project storage, Environment reads/mutation/processes, execution,
approvals, or native dialogs. Clipboard writing and nonmodal feedback require the
separate explicit opt-ins below; they are not implied by Session identity or the
service allowlist. The ID is immutable data,
not authorization: the transport allowlist restricts services, not their methods'
effects or payload identities. Backend service contracts retain their own semantic
validation and any separately granted infrastructure authority. The finite evaluator
and captured channels own cleanup; navigation revisions are not execution lifetimes.
See [Commands and input](plugin-system/commands.md#what-a-command-captures) for availability,
admission, and retirement. Other interpreted roles acquire no additional grants.

Only this prepared Session Command form can independently opt into `clipboardWrite`
and `feedback`, both denied by default. The public
[`adele_ui/command_bridge.dart`](../../packages/ui/lib/command_bridge.dart) supplies
`Future<bool> writeCommandClipboard(String text)` and
`void showCommandFeedback(String message)`. Each accepts at most 16,384 UTF-16 code
units. Clipboard access is write-only: true follows OS acknowledgement, false
reports platform copy failure without diagnostics, and invalid/retired access
throws. The native host validates the exact operation and any captured backend
before submission and after acknowledgement; a submitted OS write cannot be
recalled. Feedback is selectable and nonmodal, with no callbacks, arbitrary native
UI, or continuing authority. Neither copied text, feedback, nor platform diagnostics
is logged by this bridge. Returning from the finite operation revokes both grants;
neither grant extends to context-free Commands, presentation roles, or unrelated
operations. Native rendering/lifecycle hosting belongs to the
[application](../../app/README.md#prepared-frontend-activation).

The contextual Console-action Command descriptor adds no operation or bridge.
It delegates to an exact sibling creation action, whose existing Console admission
captures canonical Session/Environment authority and supplies the existing Terminal
bridge. Availability reads native owner state without evaluating plugin code.
Neither a transported target ID nor semantic Command identity grants access to a
foreign contribution or accepts caller-selected product context. See
[Commands and input](plugin-system/commands.md#delegating-to-a-presentation-action) for exact binding and
asymmetric retirement, and [Shared Console](plugin-system/presentation.md#shared-console) for
creation ownership.

The Main Content input-action Command adapter also adds no operation or bridge.
It presents its captured sibling action through the current mounted Main Content
host. Input presentation retains the existing attachment's identity context, not a
Command-specific file grant. Stock Source's later path submission alone invokes
its existing finite `display` operation and the file authority described below.
Command availability is a synchronous native attachment/route check, without eval
or Environment access. The Command cannot select an Environment or native editor.

Explicit user file operations are another narrow frontend grant, not model-tool
execution. Session/Environment identity is separate provider-free data through the
[Main Content context](plugin-system/main-content.md), not a file grant.
For each opted-in finite operation, the host creates a fresh capture of the
canonical Session's Environment association before asynchronous work, never a
caller-supplied Environment ID or Task-primary fallback. Captures are not cached
for the contribution or Environment lifetime. Each capture retains one lazy
materialization attempt, including failure, and validates its exact provider
binding without re-resolving after navigation or provider replacement. The runtime
may reuse an already valid materialization. A failed or stale operation never
retries or migrates; a later explicit Open or Save may freshly resolve the same
captured Environment without reviving earlier access.

The separate Environment access bridge exposes only complete existing-text reads
and revision-conditional replacement. Initializers, views, and operations without
file permission or captured Session context receive no file grant. The frontend
receives no direct I/O, Run, model, process, or arbitrary Environment facet.
Declared provider failures remain structured; unknown failures do not assert
local-buffer retention or that the file was unchanged. The host forwards the
plugin's opaque expected revision unchanged, without rebasing or automatic write
retry. Revocation does not undo an admitted write, and missing acknowledgement
does not establish rollback.
See the [application adapter](../../app/README.md#source-editor-hosting) and
[public bridge](../../packages/ui/README.md#interpreted-bridges).

## Operation-scoped host calls

Execution-related backend-to-host access is explicitly supplied for one authorized
operation, separately from [infrastructure access](#generation-scoped-infrastructure-access):

```text
remote operation begins
    -> host captures canonical local authority and exact bindings
    -> host creates a fresh opaque invocation context
       + exact backend generation
       + explicit service allowlist
    -> backend may call only those host services
operation settles / cancels / retires
    -> authority is revoked
```

The host mints authority. Backend/plugin IDs do not mint it, and transported
Session, Task, Run, or Environment IDs do not select it. Domain adapters supply
services from captured canonical local authority, not by reconstructing authority
from remote identity strings. A point may acquire an authorized facet lazily from
that captured context; it must retain and validate the resulting exact binding.

| Context | Meaning |
| --- | --- |
| `configurationContext` | Backend-local live route for configured service state in one generation. |
| `hostInvocationContext` | Host-issued authority for one operation's explicit host-service allowlist. |
| `hostInfrastructureContext` | Host-issued access to an explicit infrastructure-service allowlist for one backend generation, not execution authority. |

The invocation token is opaque and operation-local. It must not be persisted or
reused as a general capability, and possessing a route or communication channel
does not grant it. Allowlisting one service does not implicitly grant other
services. Access remains tied to the exact backend generation and registration;
liveness is checked at dispatch and across asynchronous settlement.

Settlement, cancellation, registration retirement, or connection termination
revokes the invocation. Late results cannot revive it or reach a replacement.
Revocation prevents future calls; it is not rollback of effects already started.
The allowlist limits host-service access, not every possible effect of native
plugin code. Process/isolate boundaries and scoped host APIs are not an OS sandbox.
[ADR 0032](../adr/0032-remote-backend-extensions-use-operation-scoped-host-services.md)
records the authority decision and rationale.

### Contextual unary Capability invocation

Native host consumers may explicitly authorize one generated unary call over a
retained `EnvironmentCapabilitySelection`. This is a different admission mode
from ordinary selected Capability access, not a property automatically attached
to advertisements or generated services. The contract-owning consumer supplies
its existing generated client and method call over `AdeleRequestChannel`; the
application imports no provider-specific semantic contract.

The app's `invokeEnvironmentCapabilityWithRead` validates the canonical Session
capture, both exact live registrations, their retained association or explicit
Environment-bound declaration, actual backend ownership, and the expected service
identity. Its only grant is the existing `AuthorizedEnvironmentReadService`.
Reads use the very Environment materialization
that established eligibility, not another selection from an Environment ID. No
mutation, process, storage, execution, or approval service is granted. This API is
an explicit trusted host authorization point, not itself a plugin permission
declaration or an interpreted bridge. Native host callers can use it directly;
the prepared contextual bridge calls it only after its distinct declaration and
mounted-presentation admission checks.
The separate `invokeEnvironmentCapabilityWithBufferedProcess` uses that same
capture/lifecycle mechanism with the additional provider permission check and only
the buffered-process service described [above](#prepared-contextual-buffered-processes).

Invocation is sent to the selected Capability provider's captured backend, not the
Environment backend. Its operation-scoped read requests return to the host over that
connection's existing reverse channel. The host services them through the retained
Environment materialization and its exact provider connection, even when that is an
independent backend activation. Neither plugin imports the other's implementation
or shares native Environment objects. The callable receives no private root path,
process handle, or general peer RPC. Relative-path resolution and actual I/O remain
with the Environment provider; transported identities and request data cannot
retarget the host's capture, and the host never infers a path from an Environment ID.

The runtime binds a single-use, request-only channel to that actual configured
channel and a fresh `PluginHostInvocation` on the same connection. The optional
forward `hostInvocationContext` is envelope metadata, separate from method and
payload. It cannot replace configuration context, service route, generation, or
provider binding. The shared host forwards it only for unary requests. The backend
configuration router requires an opted-in `AdeleContextualUnaryDispatcher` and
removes the metadata before generated dispatch. Ordinary routes reject contextual
metadata, while contextual-only routes reject missing context.

Public backend support supplies `AdeleContextualServiceDispatcher`: a factory
receives a distinct `AdeleBackendOperationContext` for each admitted request and
constructs an operation-local implementation and ordinary generated dispatcher.
The implementation retains that explicit context in its own object, not in a
semantic method parameter, Zone, process-global token, or shared mutable current
invocation. Its bound reverse client uses the existing host-request multiplexer;
the host's exact-generation allowlist remains authoritative. Opting into this
factory admits operations independently; overlapping calls must be safe for the
backend's shared configured state. Retained
context channels become unusable when their operation settles or the wrapper
closes.

Host authority is revoked synchronously when either exact provider registration or
either backend activation retires, on an optional enclosing domain retirement
observation, and on unary success or failure before publication to the consumer.
The enclosing admission also revokes on callback failure or completion.
Checks at actual host-service entry and operation settlement fence queued or late
work. Successful contextual publication requires the same selection to remain
valid at settlement; no failed check triggers reselection or a same-ID replacement.
Revocation precedes asynchronous dispatcher cleanup and does not cancel ordinary
unary work or claim that already-admitted effects were rolled back. This stricter
contextual settlement does not change context-free Capability or Command rules.
Termination on either connection invalidates dependent operations and publication;
same-ID replacement on either side cannot repair the captured selection. Each
concurrent request has a distinct grant, bound to the originating Session and
presentation rather than an ambient current Session or Environment.

Only unary admission is supported here. Contextual stream opens are rejected,
and the contextual channel does not implement `AdeleStreamChannel`. Ordinary
generated server streaming and existing domain-owned reverse-streaming grants
retain their current behavior. Prepared Main Content consumption is the separate
[declaration-controlled adapter](#prepared-contextual-environment-reads) over this
native helper; contextual streaming remains deferred.

### Reverse unary and streaming calls

Backend-to-host calls reuse the existing host/backend communication substrate.
Bounded reads, mutations, and orchestration mechanics use unary host requests;
naturally streaming operations, such as foreground process events, use server
streaming. The plugin-side channel helper does not mint authority.

Shared reverse request/open envelopes require `hostContextKind` (`invocation` or
`infrastructure`) and `hostContext`. There is no legacy reverse-envelope shape;
the invocation helper `bind(hostInvocationContext: ..., serviceId: ...)` remains
distinct from `bindInfrastructure(hostInfrastructureContext: ..., serviceId: ...)`.
Context kind and token must match the host's exact grant and service allowlist;
one kind cannot substitute for the other. Both protocols remain version 1 under
the [pre-release version policy](#transport-version-policy).

For a streaming remote operation, authority begins on listen, not merely on
construction of a stream or possession of a channel. It ends on enclosing-operation
completion, error, cancellation, or retirement, not merely delivery of a domain
terminal item. Pausing/backpressure neither expands authority nor protects it from
revocation. Cancelling an individual reverse stream stops that stream; cancelling
the enclosing operation revokes its invocation and cancels owned reverse streams.

Revocation does not wait for arbitrary producer cleanup. Bounded transport cleanup
does not promise arbitrary host-code interruption or completed OS-process
termination; already-started mechanics may still need to settle and retain their
evidence. Exact framing and cleanup behavior belong to
[`plugin_runtime`](../../packages/plugin_runtime/README.md#operation-scoped-host-calls),
[`plugin_backend_support`](../../packages/plugin_backend_support/README.md), and
[`plugin_backend_host`](../../packages/plugin_backend_host/README.md).

### Remote orchestration strategies

Materialization establishes backend-owned strategy execution state without host
invocation authority. Start and approval resume each receive fresh operation-scoped
host services over the retained exact binding/generation. Approval remains
host-captured; the backend cannot manufacture authorization from transported
approval fields or matching IDs.

Execution routes and retained snapshot/proposal handles identify state or data,
not authority. They may survive an approval wait while invocation tokens do not.
Release and retirement clean backend execution state without retargeting or
resolving approvals. Exact mechanics and lifecycle APIs belong to
[`orchestration`](../../packages/orchestration/README.md#remote-strategies).

### Remote model tools

Materialization captures the exact remote contribution and required Session-bound
Environment facets/dependencies. Declared dependencies are not permission grants.
Validation and description receive no effect authority; only execution through the
normal host policy/approval path receives the exact required host services.

Read, mutation, direct-process, and shell services remain separable, even when one
contribution provides tools with different needs. Transported IDs cannot choose another
Environment. Captured bindings are validated rather than re-resolved on execution
or continuation, and execution authority lasts only for the enclosing operation.
An exposure requesting shell access receives the selected Environment's immutable
shell description during materialization, with no host invocation token. Discovery
uses a read-only facet over the same captured authority, never the host OS. Only
declared `shell_unavailable` yields an absent profile and allows direct tools to
remain available; stale, infrastructure, and unexpected failures remain failures.

Each host-side tool binding retains its own captured shell profile, independently
of other Sessions and later Run catalogs using the same backend generation. Shell
execution requires uncertain process-execution effects and normal policy/approval.
The host verifies the request against its retained profile before forwarding to the
captured provider, which independently checks its current selection. Profile data
cannot select an Environment, renew a generation, or become an execution grant.
Provider retirement revokes the shell-bound operation even while idle or paused;
cancellation and settlement revoke its token and cancel owned reverse streams.
Fresh catalogs may capture fresh profiles, but existing catalogs never retry or
refresh automatically. No profile is durably persisted.

Detailed contracts and adapters belong to [`model_tool`](../../packages/model_tool/)
and [`plugin_runtime`](../../packages/plugin_runtime/README.md#operation-scoped-host-calls).
Tool-specific declarations and behavior belong to their owning plugins, for
example the [Filesystem Tools](../../plugins/filesystem_tools/README.md) and
[Command Tools](../../plugins/command_tools/README.md) READMEs.

### Remote inference sources

Remote inference sources register through the extension model, not Capability
provider selection. Snapshot execution receives only the host services authorized
by that point. The current AGENTS.md source receives read-only Session/Environment
authority; transported Session/Run IDs cannot reconstruct or redirect it. The
Run-scoped service instead returns instructions in one exact-generation request
during Run preparation. It receives no host invocation token or Environment,
process, model-provider, or tool-execution grant. Separate generation-scoped
infrastructure grants remain subject to their own revocation.

Reusing captured data does not call the backend or renew any grant. See
[inference preparation](execution-model.md#inference-preparation) for capture
and retirement semantics and the [orchestration transport](../../packages/orchestration/README.md#remote-source-transport)
for the two service contracts.

## Generation-scoped infrastructure access

Infrastructure services support non-execution access outside a Run operation,
including Project storage, [local-state location](#backend-local-state-location),
declared [backend Capability consumption](#prepared-backend-capability-consumption),
explicit [record observations](#backend-configuration-observation), and authorized
[record credentials](#backend-credential-access).
`PluginBackendHost.startPlugin` accepts a generic
`createInfrastructureServices` factory called with the actual connection, not a
plugin ID detached from its generation. Bootstrap carries one required opaque
`hostInfrastructureContext` string for that exact generation. Only the supplied
service allowlist is accessible; installation or readiness alone does not select
services. The context is live access metadata, never durable data or a Profile.

Infrastructure access is revoked on backend activation retirement or rollback,
stop, close, and termination, before asynchronous cleanup. Pending responses are
settled without waiting for arbitrary service code. A generated dispatcher may
have queued a call before retirement, so storage rechecks
`connection.validateInfrastructureContext` at actual service entry, immediately
before synchronous database work. Transport admission alone is insufficient.
Retired access never retargets a replacement; revocation cannot undo an SQL commit.
Registration-only retirement or rollback of a subset does not retire the whole
generation. A standalone activation's connection-ending `close` does revoke
infrastructure before awaiting registration cleanup.

The app factory `projectStorageServices(lifecycle, connection)` captures
`PluginId(connection.pluginId)` in `ProjectStorageHost`. It is generic composition,
not stock-plugin dispatch, and is supplied for every normal backend connection.
Storage is not added to operation-token allowlists. Conversely, its infrastructure
grant supplies no execution, orchestration, model/tool, Environment-facet, or
filesystem services. [ADR 0034](../adr/0034-plugin-owned-relational-session-storage.md)
narrowly amends ADR 0032's invocation-only host-access rule without widening
semantic operation authority.

### Backend local-state location

The public generated `BackendLocalStateService` in
[`adele_plugin_backend_support/backend_local_state.dart`](../../packages/plugin_backend_support/lib/backend_local_state.dart)
exposes only `Future<String> getLocalStateRoot()` through the normal
`bindInfrastructure` route and service ID `adele.backendLocalState`. It accepts no
path, owner, Session, or environment selector. This is path information, not a
filesystem service or write grant; lookup neither inspects nor creates directories.

`AdeleRuntime` composes the app-private `BackendLocalStateHost` alongside
`projectStorageServices` for every normal backend connection, without plugin-ID
dispatch. The host revalidates the exact connection's infrastructure context at
service entry, then lazily delegates to the internal `PlatformStorageRoots.resolve`
policy using the host OS/environment and returns only `localStateRoot`. Plugins
must not import that internal package or duplicate its platform fallback policy.
Resolution errors are redacted without logging environment values or paths.
The optional runtime `localStateRoot` resolver supports isolated host fixtures;
it is not a new environment variable or plugin-controlled path override. The
[storage-root package](../../packages/platform_storage/README.md) owns location
policy and [dependency rules](dependency-rules.md) preserve the public/internal
boundary.

### Backend configuration observation

The public backend-support `AdeleConfigurationClient.currentRecords()` uses the
fixed `adele.configuration` infrastructure service with an empty request payload.
It is finite, context-free and unary, with no selectors or mutation operations.
Application bootstrap grants it only to exact prepared backend installations with
nonempty validated `consumesRecordTypes` and a configured live Settings reader.
The existing transport authenticates the actual generation and service allowlist;
`BackendConfigurationHost` binds host-selected installation scope and checks access
before reading and after asynchronous completion.

The result reuses bounded nonsecret record values with one `isComplete` flag, or a
fixed failure category. It conveys neither host diagnostics nor credential authority.
This facade follows the existing credential service's small explicit envelope rather
than adding a provider registry, new transport or generated serialization format.
The [configuration architecture](profiles-and-configuration.md#live-record-observations)
owns validation, partial/empty/unavailable semantics, worker lifetime and separation
from provider application. The [public facade](../../packages/plugin_backend_support/README.md#current-records)
owns exact wire shape and safe failure kinds.

### Backend credential access

`AdeleCredentialClient` in the Flutter-free backend-support package binds the
existing infrastructure context to the fixed `adele.credentials` service. Its
`readCredential` method retains the original startup scope and accepts exactly
`collection`, `recordType`, `recordId` and `slot`. These select within a captured
authorization scope; they cannot specify a credential reference, native key, owner
override, path, service, generation or configuration context. Both startup and live
`readCredential` methods are limited to explicitly requested manual (`secret-text`)
slots. Managed operations are a separate grant on the same service; there is no
credential enumeration, filesystem access or general plugin secret-storage API.

The same client can explicitly call selector-free `captureCurrentConfiguration()`
to obtain an `AdeleCredentialCapture` with immutable nonsecret `records`, an
`isComplete` flag, scoped `readCredential` and explicit `release`. Its opaque handle
is private to the public facade, with no getter or caller-supplied handle API. It
belongs to one actual connection/generation, must not be persisted or replayed, and
cannot be transferred to a replacement generation. Nonsecret `currentRecords()`
observations and copied record maps never confer this authority.

Normal bootstrap registers `BackendCredentialHost` only for the exact prepared
installation's validated nonempty `consumesRecordTypes` and an effectively nonempty
`consumesCredentialSlots` or `managesCredentialSlots`, alongside independently
configured infrastructure services.
The outer transport validates the actual connection generation, current grant and
service allowlist. The dispatcher validates its captured installation and record/slot
set. The worker verifies current configuration and checks the slot's declared kind
before vault access. A manual read accepts only a manual protected envelope bound
to the exact association. Matching selectors and a matching reference never make a
managed envelope a manual secret.
See [configuration authority](profiles-and-configuration.md#backend-credential-delivery)
for coherent startup/live capture, stale-state detection and nonreconciling reads.

All operations use the existing bounded unary reverse-host transport, not a new
service or authority context. Captured reads add only the private capture handle to
the four selectors; capture creation accepts `{}`, and release accepts only that
handle. The [backend-support API](../../packages/plugin_backend_support/README.md#live-captures)
owns exact wire shapes and structural bounds. Manual reads return exactly `{"secret":"..."}`;
any operation can instead return `{"failure":"<fixed-code>"}`. Failures throw
`AdeleCredentialFailure` for the manual and capture methods; failure objects retain no raw
response, native exception or private reference. Secrets are nonempty, NUL-free
strict UTF-8, at most 2560 bytes, with the existing protected envelope imposing its
own whole-value bound. They are never truncated or transformed.

| Manual/capture code | Meaning |
| --- | --- |
| `notAuthorized` | Managed slot, undeclared or uncaptured record/slot, malformed request, foreign/unissued capture handle or absent service grant. |
| `notConfigured` | Captured current record has no attached reference for that slot. |
| `missingLocally` | Reference exists, but local protected storage confirms absence. |
| `storageUnavailable` | Storage is unavailable/locked, or strict local authority cannot be established. |
| `invalidCredentialBinding` | Malformed, unsupported, foreign or invalid protected value. |
| `reconciliationRequired` | A prior uncertain mutation requires explicit Settings reconciliation. |
| `staleConfiguration` | Captured record or association no longer matches, or its issued capture was released. |
| `generationUnavailable` | Connection or authorization owner has retired/closed. |
| `captureCapacity` | The connection has reached its live capture limit. |
| `credentialAccessFailed` | Whole-scan/projection failure, other storage/transport failure or malformed response. |

`BackendCredentialHost.maxCaptures` bounds each connection's credential host to
**8 live scopes**, including the detachable startup managed capture but not the
generation's manual startup reader. Admission reserves capacity
before worker work; pending captures and released scopes still draining admitted
reads count toward the limit. Exhaustion fails explicitly without eviction.
Release acknowledgements do not
promise immediately reusable capacity: it is freed only after confirmed cleanup and
draining. There is no timeout, expiration scheduler or automatic refresh; consumers
must explicitly release captures they no longer need.

Facade `release()` synchronously fences local admission and late publication; repeated
calls join the same future even on failure. At the host, release immediately removes
the scope from read admission and initiates private-batch cleanup without waiting for
an OS unlock prompt. Repeated release of an issued handle is safe while its generation
remains live; malformed, foreign or never-issued handles are not authorized. A host
read pending at release fails `staleConfiguration` rather than publishing a late
secret, or `generationUnavailable` if the generation has retired. Local facade reads
remain `staleConfiguration` once locally released. Release affects neither sibling
captures nor manual startup authority, and does not erase already delivered secrets.

Errors are fixed and bounded; malformed requests are not echoed. Frame parsing,
reverse-response validation and transport exception `toString()` paths do not
serialize rejected payloads. Only the explicitly authorized successful response
contains the secret: no startup records/Settings, argv/environment, ready metadata,
descriptors, logs, TOML or history channel carries it.

Infrastructure revocation settles pending transport responses before asynchronous
cleanup. The host fences pending capture publication and all retained scopes;
the Settings/coordinator owners drain admitted captures, reads and cleanup before
disposal, rechecking liveness after waits and before returning. Late secrets are
discarded rather than published to a retired backend. This does not cancel an OS
unlock prompt or reclaim a secret already delivered in backend memory. There is no
zeroization guarantee or automatic provider restart. These host
API restrictions are not an OS sandbox for native AOT code.

**Managed lifecycle.** Only a live capture can select a record and slot in
`managesCredentialSlots`. The host can supply one such capture before readiness
through the bounded startup frame; subsequent captures require explicit reverse
requests. Both carry only a handle, the capture's own nonsecret records and its
completeness flag. A well-formed handle does not bypass any host checks. Startup
failure or activation rollback retires the exact connection's authority without
depending on the plugin receiving or acknowledging release. The host binds each
observation and reservation to that capture, its four selectors, and the actual
installation and connection.
The backend never receives a protected envelope, native reference or selectable
revision. A ready observation can reveal the plugin-owned payload. An interrupted
observation cannot: resolving it requires a recovery reservation or a conditional
local Forget. Backend writes reuse the host's
[managed association coordinator](profiles-and-configuration.md#managed-mutation-reservations).
An observation is not permission to start external work; only an acknowledged
reservation after verified pending publication grants that authority.

Managed requests use the same unary frames, with exact fields, bounded selectors,
opaque 32-hex-digit observation/reservation handles and a separate fixed failure
vocabulary. Payloads must be nonempty strict UTF-8 without NUL; 65,536 bytes is
the **complete envelope** limit, not guaranteed space for text. Per generation
the host admits at most 16 outstanding managed operations, 32 observation
handles and eight reservations. An outstanding operation may retain evidence
from a released observation until its local work drains. Pending allocations count against the limits;
no live reservation is evicted. Observations can be released independently.
Capture release and connection retirement fence new admission and late delivery,
discard observations and abandon unresolved reservations. Local I/O already
invoked drains before exclusion is released, without waiting for an external
caller or giving its replacement a live reservation. Neither losing a response
nor releasing a scope proves a write or remote operation was cancelled. See the
[managed wire contract](../../packages/plugin_backend_support/README.md#managed-wire-contract)
for exact operation shapes.

The configured OpenAI consumer binds `AdeleCredentialClient` through the existing
`AdeleHostRequestMultiplexer`, separately from its configuration router. Untouched
API-key startup revisions use startup `readCredential`; explicitly refreshed API-key revisions use
their own `AdeleCredentialCapture.readCredential`, shared by inference and catalog
without startup fallback. Each operation reads only its captured record's exact
declared slot before HTTP. Configured ChatGPT instead retains a selection on a
managed capture for the route lifetime; inference and catalog share one lazily
initialized authentication owner. Startup, refresh and uninvoked siblings perform no
credential reads or keyring unlock; refresh captures authority without fetching a
secret. Reference-counted scope leases survive replacement until the old route and
its admitted operations drain. The backend maps fixed credential failures to safe
model-provider failure terminals or catalog failures, never raw credential exceptions
or an alternate account. Cancellation or generation retirement while the read is
pending must fence subsequent HTTP without pretending to cancel
the OS operation. The [backend README](../../plugins/openai/packages/backend/README.md#credential-failures)
owns provider-specific codes and resource behavior; no public model-provider failure
enum or semantic request fields are added for credential selection.

<a id="session-scoped-relational-storage"></a>

### Project relational storage

Pure-Dart [`adele_project_storage`](../../packages/project_storage/lib/adele_project_storage.dart)
owns `ProjectStorageService`, a generated host service, not a provider-selected
Capability. Its narrow surface is:

| Operation | Boundary |
| --- | --- |
| `isDurableSession(sessionId)` | Resolve Session -> Task -> currently open Project. False only for a published Session in an explicitly volatile Project; missing/closed/error cases throw. |
| `ensureSchemaForSession(sessionId, migrations, accessMode)` | Validate all script statements as supported `CREATE TABLE` forms before execution, then coordinate the connection-owned plugin's schema transactionally; version is the migration list length. The [storage contract](../../packages/project_storage/README.md#service) defines the restricted script syntax. |
| `queryForSession(sessionId, sql, parameters, accessMode)` | One read-only `SELECT` statement with named parameters and bounded `RelationalRow.values` results. |
| `transactionForSession(sessionId, statements, accessMode)` | Commit a host-owned transaction of `INSERT`, `UPDATE`, or `DELETE` statements; statements carry `sql`, named `parameters`, and nullable `expectedRows`, whose mismatch rolls back the batch. |
| `ensureSchemaForEnvironment(environmentId, migrations, accessMode)` | The same owner-schema operation, routed through canonical Environment -> Task -> currently open Project. |
| `queryForEnvironment(environmentId, sql, parameters, accessMode)` | The same bounded read-only query through Environment scope. |
| `transactionForEnvironment(environmentId, statements, accessMode)` | The same atomic statement batch through Environment scope. |

Session and Environment IDs are alternative ways to select the same Project
database, not separate storage owners or subsystems. The referenced Environment
must already be canonical and published, with a valid Task and open Project;
no Session is required. Provisional/unpublished identities fail. Environment
addressing neither resolves a provider nor restores/materializes an Environment,
and never substitutes the Task's primary Environment. It grants no filesystem,
read, or process execution authority. Owner identity remains bound to the backend
connection, and all statement validation, version coordination, transaction and
result limits are shared with the Session route.

Storage operations require an explicit `ProjectStorageAccessMode`: `durable`
retains durable-only access and rejects volatile Projects; `durableOrTemporary`
permits [host-retained temporary backing](product-model.md#project-storage) for an
already volatile Project. It does not change `isDurableSession`, replace durable
backing after failure, or extend infrastructure authority. The same exact-generation
validation and service-entry lifecycle check govern both modes. SQLite work after
those checks is synchronous, so accepted operations finish before connection
disposal; queued work not yet admitted fails after retirement or close. No grant is
kept alive for storage draining and no extra backend-shutdown dependency is added.

Parameters and row maps admit only strings, integers, and null, not arbitrary JSON
or SQLite objects. Query responses are bounded to 1000 rows and 1 MiB; excess fails
rather than truncating. This bounds each response, not total Session history.
Exact declarations and codecs remain owned by the package.

The host derives backing through its canonical live graph without resolving a
strategy or materializing an Environment. Callers supply no owner, database path,
or raw SQLite connection. Storage requires a live infrastructure grant but the
Session or Environment ID is a storage selector, not an execution permission token.
SQL is deliberately not a parser sandbox: the host does not enforce table prefixes or
row isolation. Stock SQL operates on its owner's tables and uses relational
foreign keys to core identities. This semantic ownership convention must not be
described as protection against arbitrary malicious plugin SQL; that sandbox is
deferred. [Plugin persistence](plugin-system/persistence.md)
owns schema and state semantics, while [Project storage](product-model.md#project-storage)
owns the private database and core graph.

The optional [Environment establishment result](product-model.md#prepared-establishment-state)
is distinct from this infrastructure service. It grants no storage session and
cannot select backing through a provisional identity. The host captures exact
registration/backend provenance before establishment and validates it again at
commit admission. It reuses the relational statement/scalar semantics for a
narrow insert-only batch inside the core creation transaction, not a later reverse
storage request. Same-ID replacement cannot revive a captured result.

## Source map

| Concern | Primary anchors |
| --- | --- |
| Contract annotations, channels, and exposure values | [`packages/contract/`](../../packages/contract/) |
| Generator and generated client/dispatcher behavior | [`packages/contract_codegen/`](../../packages/contract_codegen/) |
| Capability registry and resolution | [`packages/capabilities/`](../../packages/capabilities/) |
| Backend-ready registration, adapters, and exact channels | [`packages/plugin_runtime/`](../../packages/plugin_runtime/) |
| Plugin-side reverse-call multiplexer | [`packages/plugin_backend_support/`](../../packages/plugin_backend_support/) |
| Shared backend host transport | [`packages/plugin_backend_host/`](../../packages/plugin_backend_host/) |
| Remote orchestration and inference contracts | [`packages/orchestration/`](../../packages/orchestration/) |
| Remote model-tool contract | [`packages/model_tool/`](../../packages/model_tool/) |
| Environment authorized host services | [`packages/environment/`](../../packages/environment/) |
| Relational infrastructure contract / service-entry validation | [`packages/project_storage/`](../../packages/project_storage/), [`app/lib/core/project_storage_host.dart`](../../app/lib/core/project_storage_host.dart) |
| App-side remote adapters | [`remote_command_host.dart`](../../app/lib/core/remote_command_host.dart), [`remote_inference_context_host.dart`](../../app/lib/core/remote_inference_context_host.dart), [`remote_model_tool_host.dart`](../../app/lib/core/remote_model_tool_host.dart), [`remote_orchestration_host.dart`](../../app/lib/core/remote_orchestration_host.dart) |
| Canonical local authority and Environment facets | [`product_lifecycle.dart`](../../app/lib/core/product_lifecycle.dart), [`model_tool_host.dart`](../../app/lib/core/model_tool_host.dart), [`inference_context_host.dart`](../../app/lib/core/inference_context_host.dart) |
| Prepared frontend ownership and bridges | [`packages/ui/`](../../packages/ui/), [`app/lib/frontend/`](../../app/lib/frontend/) |
