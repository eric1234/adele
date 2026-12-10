# ADELE Plugin Backend Support

Native plugin backends import `package:adele_plugin_backend_support/adele_plugin_backend_support.dart`
for startup data and host calls. This [public pure-Dart library](lib/adele_plugin_backend_support.dart)
exports the facades below and the generated clients for the [Capability consumer](lib/capability_consumer.dart)
and [local-state](lib/backend_local_state.dart) services. Its only production
dependency is `adele_contract`. Do not import host internals: provider selection,
grants, configuration and protected storage belong to the host. See the
[plugin dependency rules](../../docs/architecture/dependency-rules.md#plugin-dependencies).

## Host Calls

Create **one** `AdeleHostRequestMultiplexer(send: responsePort.send)` per backend
generation. Share it across configured services. Choose the binding by lifetime:

| For this client | Bind with |
| --- | --- |
| Host service for an admitted operation | `bind(hostInvocationContext: ..., serviceId: ...)` with that operation's invocation. Settlement, cancellation or retirement ends access. |
| Installed infrastructure service | `bindInfrastructure(hostInfrastructureContext: ..., serviceId: ...)` with **this generation's bootstrap** context. Access survives individual calls, not generation retirement or disconnect. |

Binding selects a service; it does not grant it. A configuration route or Session
ID cannot stand in for either context. Never persist a context or reuse it on a
replacement. Both bindings support generated unary and server-streaming clients.
Streams open on listen; pause withholds further credit. Cancelling a subscription
does not undo producer effects.

Send readiness before awaiting reverse calls. Check `hostRequests.handleResponse(message)`
first in the command loop; if it returns true, do not forward that message.
**Keep receiving** while forward dispatch is pending: its reverse reply or stream
control can arrive on the same port. On shutdown `hostRequests.close()` settles
pending calls; do this **before** awaiting `router.close()` or dispatcher cleanup.
The [Model Configuration entrypoint](../../plugins/model_configuration/packages/backend/bin/model_configuration_backend.dart)
shows the loop. For transport changes see the [multiplexer](lib/adele_plugin_backend_support.dart),
[response and stream tests](test/host_request_multiplexer_test.dart) and
[reverse-call lifetime](../../docs/architecture/contracts-and-capabilities/operation-authority.md#reverse-unary-and-streaming-calls).

### Contextual Unary Services

To serve a unary Capability that needs the caller's host grant, register an
`AdeleContextualServiceDispatcher` under the service's configured route. Its
`createDispatcher` factory gets an `AdeleBackendOperationContext` for **one**
call. Build a fresh implementation and generated dispatcher there, binding
the host client with `context.bind(serviceId)`. [Git's review approval handler](../../plugins/git/packages/backend/bin/git_backend.dart)
does this for its buffered-process client; the semantic method takes no token.
Calls can overlap: never store a shared "current context". The channel is
request-only; missing invocation metadata and stream openings are rejected.
The context expires before the reply or delegate cleanup. Closing the wrapper
expires all its contexts immediately, then drains admitted calls and their
cleanup; it does not close the shared multiplexer. See the [dispatcher tests](test/contextual_service_dispatcher_test.dart).

### Local-State Path Lookup

For a host-selected path:

```dart
final localState = BackendLocalStateServiceClient(hostRequests.bindInfrastructure(
  hostInfrastructureContext: infrastructureContext,
  serviceId: backendLocalStateServiceId,
));
final root = await localState.getLocalStateRoot();
```

Lookup takes no selectors, creates nothing and grants no write or persistence
authority. The path need not exist. [Session Evaluator](../../plugins/session_evaluator/packages/backend/bin/session_evaluator_backend.dart)
uses the result to locate its output; the [location policy](../../docs/architecture/contracts-and-capabilities/infrastructure-access.md#backend-local-state-location)
stays with the host.

## Bootstrap Settings

Read resolved scalar values with [`AdeleBackendSettings.fromBootstrap`](lib/adele_backend_settings.dart).
For example, [Chat Strategy](../../plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart)
calls `read<int>(chatMaxModelInvocationsSettingId)`. A missing or wrongly typed
value fails; there is no coercion, lookup or default here. The reader requires
an explicit settings map (possibly empty) and copies its bool, int and String
values. Host resolution happens before startup; this snapshot never changes.

## Bootstrap Records

Use [`AdeleBackendRecords.fromBootstrap(bootstrap).records`](lib/adele_backend_records.dart)
for the original generation's nonsecret, deeply immutable records. The reader
requires an explicit list, even when empty. Each record carries its collection,
type, ID and declared ordinary values, not a credential reference or a live
provider binding. The two readers also accept native input via
`AdeleBackendSettings(values)` and `AdeleBackendRecords(records)`. They check
structure, not declarations. [Startup projection](../../docs/architecture/profiles-and-configuration/records.md#backend-record-snapshots)
can omit invalid entries; unlike a live read, startup `records` has no
completeness flag.

## Current Records

For a fresh **nonsecret** observation, construct [`AdeleConfigurationClient`](lib/adele_backend_configuration.dart)
with `hostRequests` and the bootstrap `hostInfrastructureContext`. After ready,
`await client.currentRecords()` reads current persisted data for this
installation's nonempty `consumesRecordTypes`. It takes no selector. Use
`AdeleRecordObservation.records` for present records. Only `isComplete: true`
supports treating an omitted ID as absent from this observation; even an empty
partial result does not prove deletion. A scan or projection failure throws
`AdeleConfigurationFailure`, not empty or truncated success. Observation does
not update startup data, apply a configuration, publish providers or authorize
credential access. See [observation semantics](../../docs/architecture/profiles-and-configuration/records.md#live-record-observations)
and the [observation tests](test/backend_configuration_test.dart).

## Capability Consumption

To make a context-free unary call to a peer, [declare the Capability ID and
major](../../app/test/core/backend_capability_integration_test.dart) in the backend's
`consumesCapabilities`. Construct [`AdeleCapabilityConsumer`](lib/adele_capability_consumer.dart)
with `hostRequests` and `hostInfrastructureContext`. After ready,
`discover(id, major)` lists compatible provider metadata in host selection order;
it grants no channel. Resolve once, specifying the expected service from your
semantic contract and optionally a `providerId` instead of the host default.
For a single Resource Inspector call, using the contract from the
[AOT peer consumer](../../app/test/fixtures/backend_capability_consumer.dart):

```dart
final access = await consumer.resolve(
  resourceInspectCapability.id.value, resourceInspectCapability.majorVersion,
  expectedServiceId: resourceInspectorServiceId,
);
if (access == null) return null; // No provider; do not substitute one.
try {
  return await ResourceInspectorServiceClient(access.requestChannel).inspect(resource);
} finally {
  await access.release();
}
```

`access.provider` is metadata. The `AdeleResolvedCapability.requestChannel`
calls the **exact registration** with no enclosing invocation grant; the generated
client decodes its values and declared failures. Incompatibility or denial fails
without fallback; a handle never follows a replacement. Provider retirement blocks
new calls; release also blocks late success without cancelling provider effects.
Keep new peer calls out of initialization and shutdown; recursive or cyclic
composition is unsupported. See [peer-call lifetime](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#call-a-peer-from-a-prepared-backend)
and the [selection, declared failure and release tests](test/capability_consumer_test.dart).

## Capability Publication

[`AdeleCapabilityPublisher`](lib/adele_capability_publisher.dart) takes `hostRequests`
and `hostInfrastructureContext` and manages only **this backend's** provider
registrations. Normal application backends get this grant independently of
consumption; standalone hosts must install the mediator. Publish after activation,
not during initialization or shutdown. Sending ready does not mean the host has
registered the group yet; an early call fails `notReady`.

[OpenAI's configured refresh](../../plugins/openai/packages/backend/lib/src/openai_configured_refresh.dart)
replaces a record's inference and catalog providers together:

1. Prepare the candidate services on a fresh `router.registerContext(...)` route.
   Never swap the implementation under an old context. Group exposures with their
   association targets.
2. For original ready registrations, `await publisher.adoptAdvertised(old.exposures)`
   obtains an exact group without re-registering it. Use `publisher.publish(...)`
   for a new group; `await oldGroup.replace(candidate.exposures)` returns the
   **new** handle. Keep that handle. `retire()` on the old one cannot remove it.
3. After confirmed replacement or group retirement, retire the old **route**
   separately. Keep its configured resources, including its credential capture,
   until admitted calls, streams and cleanup drain. Do not block the receive
   loop on retirement. Existing Run bindings do not migrate.

Check `AdeleCapabilityPublicationFailure.kind`: `rejected` preserves a healthy
old group; `replacementUnavailable` means the old group is retired and the
replacement is unavailable. An explicit pre-mutation refusal such as `capacityExceeded`
permits a later caller-initiated retirement attempt. `outcomeUnknown` confirms
neither success nor rollback: do not retry or discard resources that may still
be in use. See [replacement failures](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#replacement-failures)
and the [exact-group tests](test/capability_publisher_test.dart).

## Credential Reads

Construct [`AdeleCredentialClient`](lib/adele_backend_credentials.dart) with the
generation's `hostRequests` and `hostInfrastructureContext`. Declare named slots
on record types your installation **owns and consumes**: `consumesCredentialSlots`
is for manual `secret-text` reads; `managesCredentialSlots` is for `managed`
contents. Neither grants the other. No credential is needed just to read records.

For a manual slot, `client.readCredential(collection: ..., recordType: ...,
recordId: ..., slot: ...)` returns a secret from the **startup scope**. The
[OpenAI API-key configuration](../../plugins/openai/packages/backend/lib/src/openai_configured_provider.dart)
uses those selectors on demand; a refreshed provider uses `capture.readCredential`
on its own live capture instead. Do not fall back to a startup key if a captured
read fails. `AdeleCredentialFailure.kind` distinguishes an unattached slot
(`notConfigured`) from confirmed absence in local storage (`missingLocally`).
Stale configuration, unavailable storage and invalid binding are failures, not
absence. Reads never repair a binding. Report the fixed failure kind, not raw
frames or exceptions. Keep secrets out of argv, ordinary configuration, exposures
and logs; release cannot erase a delivered string. See [confidentiality and provider use](../../docs/architecture/contracts-and-capabilities/credential-access.md#confidentiality-and-provider-use).

### Live Captures

- **Before ready:** `credentials.takeStartupManagedCapture(bootstrap)` synchronously
  adopts the optional **managed-only** `AdeleCredentialCapture` without a host request. Absence
  returns `null`; a malformed or duplicate handoff fails. Adopt once with this
  generation's multiplexer and share it. Select from the capture's **own records**:
  its scan can differ from ordinary bootstrap records. If unused, release it
  *after sending ready*, while the receive loop can process its acknowledgement.
  See [OpenAI's startup handoff](../../plugins/openai/packages/backend/bin/openai_model_provider_backend.dart).
- **After ready:** `await credentials.captureCurrentConfiguration()` pairs fresh
  immutable `records` and `isComplete` with authority only for slots actually
  granted, without reading their contents. Completeness describes records, not
  authentication. A plain `currentRecords()` observation cannot be upgraded.
  A fresh capture neither redirects the manual startup reader nor repairs an
  older capture.
- **On last use:** `await capture.release()`. Release immediately blocks new
  access and late delivery; repeat calls join the same future even on failure.
  Do not persist or transfer a capture. Retention is bounded (`captureCapacity`);
  the startup managed handoff counts too. An acknowledgement does not promise
  that pending OS work has finished or capacity is already reusable. See
  [host lifetime](../../docs/architecture/contracts-and-capabilities/credential-access.md#release-retirement-and-late-results)
  and the [capture and release tests](test/backend_credentials_test.dart).

### Managed Credentials

Select a captured collection, record type, record ID and slot with
`capture.managedCredential(...)`. Selection reads nothing. `await selection.read()`
returns evidence, not permission to rotate a remote credential:

| Observation | What to do |
| --- | --- |
| `AdeleManagedNotConfigured` | `attach(payload)` if the record should acquire an association. |
| `AdeleManagedMissingLocally` | `establish(payload)` under the same confirmed-missing association, or `forget()` it. A locked store is not missing. |
| `AdeleManagedReady` | `payload.reveal()` for deliberate use; reserve before mutation. `forget()` conditionally removes the local association. |
| `AdeleManagedInterrupted` | No payload accessor. `beginRecovery()` for exclusive access to the retained contents, or `forget()` locally. Neither tells you what happened remotely. |

**To rotate a ready credential:** await `ready.beginMutation()` **before**
contacting the external service. Only its acknowledged reservation proves the
host obtained exclusion and verified pending contents. Settle once: `commit(replacement)`
on known success, `confirmNoEffect()` only on conclusive evidence of no external
effect, or `abandon()` on an uncertain external outcome. Abandon leaves pending
contents for recovery. A timeout or lost acknowledgement is not proof of rollback;
do not replay the mutation. After `reconciliationRequired`, `selection.reconcile()`
checks **local** storage. If still interrupted, only the recovery reservation
reveals the pending payload. Commit explicitly resolved contents or abandon;
recovery has no `confirmNoEffect()`.

`await observation.release()` when finished; doing so does not retire an admitted
reservation. Recapture after attachment or detachment, including a partial
change on failure. Unconfirmed allocation or settlement fences and releases the
known capture. If you stop awaiting admission yourself, explicitly release it.
If release cannot be confirmed, never reuse the capture or assume host cleanup
has finished; generation retirement revokes remaining authority. Report fixed
`AdeleManagedCredentialFailure.kind` values, never revealed contents or native
errors. See the [managed facade](lib/src/managed_credentials.dart),
[OpenAI's use of mutation and recovery reservations](../../plugins/openai/packages/backend/lib/src/siwc_store.dart),
[reservation and uncertain-outcome tests](test/managed_credentials_test.dart)
and [managed mutation and recovery rules](../../docs/architecture/profiles-and-configuration/managed-credentials.md#managed-mutation-reservations).

## Validation

From the repository root: `dart tools/adele.dart test --target adele_plugin_backend_support`.
The [package tests](test/) exercise the public clients and dispatchers without
native storage. For credential release on real backend retirement, see the
[application's AOT cases](../../app/test/core/backend_managed_credential_aot_cases.dart).
