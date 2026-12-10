# Provider publication and configured routing

Role: Canonical architecture

## From readiness to registration

A [prepared installation](../plugin-layout.md#prepared-installation-snapshot)
identifies an available backend artifact, not a live provider. At readiness the
backend advertises callable providers and extensions for **this generation**.
Either list may be omitted independently, meaning none of that kind. Plugin
identity comes from the installation and connection, not the advertisement.

Readiness itself registers nothing. The host [activates the advertisements](../../../packages/plugin_runtime/lib/src/extension_runtime.dart)
in the Capability and extension registries. Invalid or unsupported exposures or
a registration failure roll back what that attempt acquired, not unrelated
registrations. This is not a transaction that hides intermediate registry state.

## Publishing and retiring provider groups

A running backend may add, replace or retire its own callable providers without
replacing its connection or generation. Normal app bootstrap grants the
[publisher](../../../packages/plugin_backend_support/lib/adele_capability_publisher.dart)
as a continuation of ready-advertisement authority. Standalone hosts choose
whether to install it. The [publication host](../../../app/lib/core/backend_capability_publication_host.dart)
binds this infrastructure service to the actual connection; calls before its
successful activation is attached fail. Publication grants neither consumption,
dynamic extension registration nor access to credentials or Environment services.

Initial and later providers use the same registry, ownership checks and
[selection rules](provider-routing.md#selecting-a-provider). A group handle
identifies exact owned registrations, not a list of IDs to look up later.
Adopting ready providers requires their original live registrations and matching
advertised metadata; adoption does not re-register them. An adopted subset must
include both ends of every association it touches. Every new or replacement
group must likewise contain its own association targets.

Replacement separates host selection from backend dispatch:

1. The backend prepares fresh configured routes and services. The host checks
   the expected group, candidate identities, associations, route syntax and collisions;
   even an unavailable but still registered provider occupies its ID for that
   Capability and major. Preflight does not reserve the registry.
2. The host fences **every old member before notifying retirement observers**,
   then registers fresh occurrences and binds their associations. A stale group
   handle cannot retire its replacement. Individual retirement invalidates that
   group for replacement; cleanup still targets only its surviving members.
3. After confirmed replacement the backend retires the old routes separately.
   Existing Runs keep their captured provider, model and reasoning effort; a
   later call through the stale binding fails rather than migrating. Work already
   admitted may settle on the old route. Retirement does not roll back effects.

## Replacement failures

| Outcome | What the caller may conclude |
| --- | --- |
| Candidate rejected before retirement | The healthy old registrations were not changed by the attempt. This does not validate their credentials. |
| Failure after retirement, including a collision introduced by an observer | Replacement is unavailable. Roll back new registrations acquired by this attempt only; never resurrect the old group or substitute a fallback. |
| Acknowledgement lost or unconfirmed | The mutation may have happened. Do not infer rollback or retry automatically. |

Group handles, candidate members and pending mutations are bounded; failures
must not expose request values. Mutations are serialized per activation, but
retirement does not wait in that queue: it fences pending and future publication
and cleans up initial and dynamic registrations, even if a handle was lost.
Retiring one group does not retire
the generation, unrelated providers, or extensions. See the [group lifecycle
tests](../../../packages/plugin_runtime/test/capability_runtime_test.dart) and
[mediator ownership tests](../../../app/test/core/backend_capability_publication_host_test.dart).

## Configured routes

A configured instance is a logical account or other named configuration. Its
live endpoint captures an **exact backend connection, configuration context and
service**. The context is backend-local to one generation, not a durable record
ID, Provider ID, Profile, credential or host grant. Several services may share
a context; one backend may host several contexts. Method payloads cannot
override this route. A missing, retired or unknown route fails; even the default
context must be explicitly addressed, never used as a fallback. See [ADR 0027](../../adr/0027-generation-bound-plugin-configuration-contexts.md).

[`AdeleConfigurationContextRouter.registerContext`](../../../packages/contract/lib/adele_contract.dart)
installs a service-map snapshot with a fresh identity that the router never
reuses. Its dispatchers cannot belong to another active or draining route.
Retiring a provider registration fences its binding, not every previously
extracted channel. Retiring the **route** bars new requests and stream opens
synchronously, even on those channels. Admitted work keeps its original
dispatcher and dependencies, including where stream credit and cancellation go.
A domain terminal item is not transport completion: graceful retirement waits
for stream lifetime and handler cleanup. A paused stream or hung operation can
delay release indefinitely. Whole-router shutdown instead fences all admission
and force-closes active and draining dispatchers. See the [route retirement and
shutdown tests](../../../packages/contract/test/configuration_context_router_test.dart).

For example, [OpenAI](../profiles-and-configuration/configured-instances.md#configured-openai-providers)
publishes a record's inference and catalog as one associated pair. Refresh can
preserve both Provider IDs while giving the pair fresh registrations and a new
route in the same generation. The old revision retains its credential scope
until its route drains. Startup record data does not itself publish a provider
or authorize credential access. [Settings record apply](../profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes)
is a separate, nonadvertised control: the host sends only the record ID to the
captured backend's declared handler in its default context, validating that
activation before dispatch and after the reply. It is not Capability selection
or a frontend grant.
