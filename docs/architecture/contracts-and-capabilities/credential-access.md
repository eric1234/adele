# Backend credential access

Role: Accepted architecture for a prepared backend's credential grants and their lifetime.

The credential service lets a backend read a manual secret or manage plugin-owned
contents. It grants no credential enumeration, filesystem or native store access.
[Infrastructure access](infrastructure-access.md#backend-configuration-observation)
owns the generation grant and nonsecret record observations. A
[saved credential presentation](frontend-backend-access.md#saved-credential-presentation-access)
can call its backend, not exercise that backend's grant.

## Which slots can a backend use?

For a type the exact installation owns and lists in `consumesRecordTypes`,
`consumesCredentialSlots` requests reads of named `secret-text` slots;
`managesCredentialSlots` requests lifecycle access to named `managed` slots. Neither
implies the other. The [prepared catalog](../../../packages/plugin_runtime/lib/src/prepared_plugin_catalog.dart)
rejects invalid grants for the backend component. With both grants absent or
effectively empty, [bootstrap](../../../app/lib/core/application_plugin_bootstrap.dart)
does not install `adele.credentials`.

On each bounded unary call, transport checks the actual connection generation
and service allowlist. The [credential host](../../../app/lib/core/backend_credential_host.dart)
checks collection, record type, record ID and slot *within* its captured scope.
The caller cannot supply an owner, generation, configuration context, native key,
path, credential reference or revision to select a different association.

## Startup and live captures

- **Manual startup reader:** `AdeleCredentialClient.readCredential` stays bound
  to the generation's original startup records and manual grant.
- **Managed startup handoff:** A managed-granted backend can adopt one detachable
  managed-only capture before readiness, without a reverse request. Its own scan
  can differ from the ordinary startup records; those records cannot replace it.
- **Explicit live capture:** After readiness, `captureCurrentConfiguration()`
  takes no selectors and captures the slots actually granted. It neither updates
  earlier captures nor redirects the startup reader.

The host takes immutable nonsecret records and private bindings from the same
validated snapshots, without vault access. `isComplete` reports omissions, not
credential presence or authentication. If all entries were omitted, an empty
result is partial; a failed scan or projection returns no capture. Neither
`currentRecords()` nor copying records mints authority. The
handle is private to the [client facade](../../../packages/plugin_backend_support/lib/adele_backend_credentials.dart);
do not persist, replay or transfer it. See [live credential captures](../profiles-and-configuration/credentials.md#live-credential-captures).

## Reading a manual slot

The [association reader](../../../app/lib/core/record_credential_service.dart)
checks the original record and slot kind before vault access, rechecks after the
OS wait, and validates liveness and freshness before delivery. The protected
value must match the owner, type, collection, record, slot, reference **and
manual kind**. A changed record or replaced association requires fresh authority;
restoring the old bytes cannot revive a stale capture. Unchanged siblings remain usable.

An unattached slot is distinct from an attached reference confirmed missing
locally. Locked or unverifiable storage, invalid binding, staleness and an
uncertain mutation are failures, not absence. Manual reads never repair or
reconcile; an uncertain mutation calls for explicit Settings reconciliation.
See [configuration freshness](../profiles-and-configuration/credentials.md#backend-credential-delivery)
and the [authority and race tests](../../../app/test/core/startup_credential_authority_test.dart).

## Managed observations and reservations

Selecting a managed slot on a live capture does not read it. Reading returns
**evidence** bound to the installation, connection, capture, collection, type, record and slot,
never the protected envelope. An unattached slot allows conditional attachment;
confirmed local absence allows establishment under the same association or
Forget. A ready observation can reveal the payload; an interrupted observation
cannot. Forget conditionally removes local state, not remote credentials.
Recapture after attachment or detachment, including a partial change on failure.

**Reserve before external mutation.** Observing a ready payload does not
authorize rotation. The host takes exclusive access to the association,
revalidates the observation and reads back the newly written pending state.
Only an acknowledged reservation authorizes external work on that mutation. It
can settle once: commit a replacement as ready, restore the old contents on
conclusive evidence of no external effect, or abandon and leave the value pending.
Timeout, cancellation and malformed replies are not evidence of no effect.

After an unconfirmed write, ordinary reads cannot clear uncertainty. Explicit
reconciliation checks *local* state: a lost acknowledgement can conceal a ready
replacement; verified pending state still needs recovery or conditional Forget.
Only an exclusive recovery reservation reveals pending contents for reconnection
or cleanup. It can commit an explicitly resolved replacement or abandon, not
confirm no effect or replay the earlier operation. The host cannot determine
what happened remotely or recover a replacement the plugin never received.

The [managed facade](../../../packages/plugin_backend_support/lib/src/managed_credentials.dart)
exposes the conditional operations; the [dispatcher](../../../app/lib/core/backend_managed_credential_host.dart)
and its [host tests](../../../app/test/core/backend_credential_host_managed_cases.dart)
show which capture can invoke them. [Configuration architecture](../profiles-and-configuration/managed-credentials.md#managed-mutation-reservations)
owns exclusion, revision validation and protected-state transitions.

## Release, retirement and late results

Capture release synchronously fences local admission and late delivery; repeated
calls join even on failure. The host stops admission without waiting for an
unlock prompt. Releasing an issued handle again is safe; foreign or unissued
handles are denied. A released capture reports stale rather than returning a late
secret; a retired generation reports unavailable at the host. Sibling captures and the
manual startup reader remain independent.

The host bounds captures, observations, reservations and outstanding calls per
connection, counting pending allocations. The detachable startup capture counts;
the manual reader does not. Release acknowledgement need not mean reusable
capacity: cleanup must be confirmed and admitted work drained. Exhaustion does
not evict live authority; there is no expiry or automatic refresh. Releasing an
observation spares reservations and evidence already in use by admitted work.

If managed allocation or settlement is ambiguous, the facade releases the
**known capture**, not a handle from a suspect reply, and does not retry. Capture
release discards observations and abandons unresolved reservations. Startup
failure, activation rollback and generation retirement revoke authority without
plugin acknowledgement. Transport settles pending responses before asynchronous
cleanup. The host suppresses late secrets and grants; Settings and the coordinator
drain local I/O before disposal or release of exclusion, without waiting for
external work. A write not yet invoked can be fenced; a late failure cannot undo
an invoked write. Replacement generations inherit no reservation.
See [client failure tests](../../../packages/plugin_backend_support/test/managed_credentials_test.dart)
and [AOT retirement tests](../../../app/test/core/backend_managed_credential_aot_cases.dart).

## Confidentiality and provider use

The service delivers secrets only in explicitly authorized successful responses,
never in startup records or Settings, argv/environment, ready metadata, descriptors, TOML,
logs or history. Text must be nonempty, NUL-free, strict UTF-8; the complete
protected envelope must also fit. Nothing is normalized or truncated. Failures
retain fixed categories, not raw frames, native exceptions, references or payloads,
even in diagnostic strings. Revocation neither cancels an OS prompt nor erases
delivered secrets. There is no zeroization guarantee or native-code sandbox.
See the [shared-host integration tests](../../../app/test/core/backend_credential_integration_test.dart).

[Configured OpenAI](../../../plugins/openai/packages/backend/lib/src/openai_configured_refresh.dart)
illustrates the consumer boundary. API-key inference and catalog use the revision's
startup or captured manual reader, never startup fallback; configured ChatGPT
shares a lazy authentication owner on a managed capture. Startup and refresh do
not read secrets. Old routes retain their scopes until admitted work drains.
Cancellation or generation retirement during a read fences subsequent HTTP;
failure produces a safe provider or catalog error, not an account switch.
