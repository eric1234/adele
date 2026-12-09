# Managed credentials

Role: Accepted architecture for protected managed contents, conditional local changes and exclusive authority across an external credential mutation.

Use a managed slot when the owning plugin interprets and renews the payload.
The host protects opaque contents and checks which association can change; it
does not implement the plugin's authentication protocol. A [manual secret-text
slot](credentials.md#record-association-lifecycle) cannot be used to read a
managed envelope. Nor does a [saved slot presentation](credentials.md#record-credential-management)
receive the backend's managed grant. The [backend contract](../contracts-and-capabilities/credential-access.md#managed-observations-and-reservations)
owns connection-scoped observations and reservations; this page explains what
local state makes those operations safe.

## Managed contents and revisions

Keep three identities distinct: the **record revision** names an edit baseline,
the **reference** in TOML names an association, and the **managed revision**
names protected contents in a particular state. The managed revision and state
are persisted only inside the [bound envelope](credentials.md#record-association-lifecycle),
not in TOML, startup records or a separate journal. Replacing or restoring a ready
value writes a fresh revision even if the payload is identical. Moving it to
pending must not reduce the capacity for its retained payload.

An observation is evidence, not a lock or permission to rotate a remote
credential. It is bound to its original coordinator, record, slot and reference;
for a backend, also its installation, generation and capture. Another owner can
read the same durable state but cannot reuse that evidence. Only a **ready**
observation can return a payload for ordinary use. No reference, confirmed
missing local value, and interrupted (pending) state are distinct. Inaccessible
storage, invalid binding, stale configuration and uncertain writes are not any
of those observations. See the [local operations](../../../app/lib/core/managed_record_credentials.dart),
[capture adapter](../../../app/lib/core/captured_managed_credentials.dart) and
[binding and revision tests](../../../app/test/core/record_credential_managed_cases.dart).

**Changing an association** uses the same conditional record boundary as a manual
slot. Attach a fresh reference before creating the ready value; establish locally
only under an existing reference after confirming absence. Forget requires a
matching stored observation or freshly confirmed absence under that reference;
confirm local deletion before detaching. It neither revokes a remote session nor
undoes a deletion if detachment fails. A backend must explicitly recapture after
attachment or detachment, including a partial change on failure. Its original
capture never follows the reference or acquires a Settings edit handle.

**Changing protected contents under the same reference** does not write TOML,
issue a new record view, advance the record-wide credential epoch, invalidate
manual captures, or schedule provider apply. Replacement checks the actual
envelope's binding, revision, state and payload inside the credential queue and
verifies the exact new value. A stale observation is a precondition failure,
not a write to reconcile. This conditional *local* operation is not authority
to contact an external service.

## Managed mutation reservations

Two callers can observe the same ready revision. To prevent both acting on it,
**every managed operation**, even observation, reconciliation or Forget, uses
one exclusive [association lock](../../../app/lib/core/managed_association_lock.dart).
The key derives from declared owner, type, collection, immutable record ID and
slot. Filename, reference, revision and payload are not part of it, so edit,
rename, detach or process restart cannot acquire a different lock for the same
slot. On maintained Linux x64, acquisition excludes other local owners even
through aliases of the lock directory. Across processes the lock belongs to the
**open file description**: a process-associated lock can be dropped by closing
another descriptor for the same file. Cooperators must not unlink or replace
the lock file. Contention reports busy; failure to establish exclusion reports
unavailable. Neither permits proceeding without the lock.
See [cross-process and alias tests](../../../app/test/core/managed_association_lock_test.dart).

Acquire the **association lock first**, then Settings admission, then the
serialized credential operation. Only the association lock spans external work;
the caller does not hold the Settings writer, OS-operation queue or a read lock
for an entire inference. Other records can change during the external wait.

| At this point | What is authorized |
| --- | --- |
| Begin from ready | Under exclusion, revalidate the exact observation. Store the retained payload as **pending** with a fresh revision and read it back exactly. Only a **verified and acknowledged** live reservation permits the caller to start the external mutation. Seeing pending or losing the acknowledgement grants nothing. |
| External outcome is known | The original live reservation can commit replacement contents as **ready** with a fresh revision. It may instead restore the retained contents as ready, also with a fresh revision, **only on conclusive evidence of no external effect**. The plugin classifies that outcome, not the host. |
| Timeout, cancellation, disconnect or abandonment | None proves no effect. Abandoning releases exclusion without restoring ready, cancelling remote work or retrying. Process death likewise leaves pending unless settlement was actually written. The pending revision identifies the interrupted operation; there is no lease expiry. |
| Reconcile an unconfirmed protected write | Under exclusion, explicitly read the actual bound value and check current configuration. Verified ready may be a replacement whose acknowledgement was lost. Verified pending still requires recovery; checking local state proves nothing about what happened remotely. |
| Recover an interruption | Once exclusion is available, validate the exact interrupted contents. **Only the exclusive recovery reservation** discloses the retained pending payload for reconnection or cleanup; admission leaves it pending. Commit externally resolved contents as ready with a fresh revision, or abandon. Recovery cannot replay or confirm no effect for the original operation. Conditional local Forget is an alternative to recovery, not remote revocation. |

[Settlement](../../../app/lib/core/managed_mutation_coordinator.dart) consumes
the exact live authority once, before awaiting local work. Recheck the original
record file incarnation and mutation epoch as well as the slot, reference and
pending contents; do not adopt a refreshed handle. An unrelated record edit is
harmless, but a same-record edit, rename or byte-identical file replacement can
invalidate settlement. A collection Reload also retires its editable Settings
baseline, not an independent live backend capture. A fresh authorized observation
can explicitly recover a still-bound pending value at its new location.

**Before native invocation**, a failed guard or oversized replacement makes no
write; if pending was already admitted it remains pending. **After invocation**,
failure to verify the result fences further mutation of that reference locally until reconciliation;
neither the exception nor a final failed file check proves rollback. Revoking
the reservation fences an uninvoked settlement and late delivery, but must drain
an invoked write before releasing exclusion. Revoking one capture abandons its
unresolved reservations without affecting sibling captures. Owner shutdown
retires all of its reservations and
drains local work without waiting for the remote caller, repeating a request or
handing authority to a replacement generation. See [interruption and settlement
races](../../../app/test/core/record_credential_reservation_cases.dart) and
[backend revocation and lost acknowledgements](../../../app/test/core/backend_credential_host_managed_cases.dart).

This guarantee is for cooperating ADELE processes sharing the local-state and
protected-storage domain. It is not native keyring compare-and-swap or a
transaction with TOML or a remote service. Outside writers can race a check;
tampering, storage rollback and sudden power loss are not covered. The host
cannot retrieve a remote replacement never received, erase a delivered payload,
or certify that opaque replacement contents authenticate.
