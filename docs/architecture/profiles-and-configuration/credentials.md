# Credentials and secrets

Role: Accepted architecture for protected storage, record associations, saved Settings controls and the configuration side of backend credential access.

A saved record can name a credential without containing it. Neither the record,
the reference nor a slot declaration grants access, authenticates an account, or
selects a provider. This is the [separation from Profiles and ordinary configuration](../../adr/0029-ordered-profile-composition-and-configuration-direction.md#decision).
For rotating plugin-owned contents, see [managed credentials](managed-credentials.md);
for what a prepared backend can request, see the [credential access contract](../contracts-and-capabilities/credential-access.md#which-slots-can-a-backend-use).

## Protected storage

TOML stores a nonsecret [credential reference](../../../packages/credential_store/lib/credential_reference.dart),
not the protected value. Code that needs only this identity uses the separate
reference library, not native storage operations. The reference is independent
of owner, record name, account and generation. It can travel to a machine that
has no matching value. Secret material does not belong in serialized settings, Project
or plugin state, installation metadata, artifact identities, logs or history.

The app-private [CredentialService](../../../app/lib/core/credential_service.dart)
serializes uncached operations and verifies mutations. Its [native adapter](../../../app/lib/core/native_credential_storage_adapter.dart)
opens the OS store off the UI isolate. Linux x64 Secret Service is the only
enabled backend. The OS provider owns persistence, unlock prompts and at-rest
protection; encrypted transport is not an at-rest guarantee. Unsupported or
inaccessible storage fails explicitly, without a file or in-memory fallback.
There is no plugin vault API, enumeration, startup probe, automatic retry or
unlock deadline. See the [native boundary](../../../packages/credential_store/README.md#backend-and-build)
and [disposable Secret Service validation](../../development/testing/native.md#disposable-secret-service).

## Record association lifecycle

A record's optional regular `[credentials]` table holds references under declared
slot keys, separate from ordinary `[values]`. A malformed *known* reference makes
the record unavailable. Unknown entries, including nested tables, survive edits
without being adopted as slots. **Any entry blocks ordinary deletion**, even
when the value is missing locally. Forget declared associations first; unknown
entries may require deliberate TOML correction and Reload. Editing TOML cannot
delete an OS value. See the [record adapter](../../../packages/settings_host/lib/src/configuration_records.dart)
and [association and deletion tests](../../../app/test/core/record_credential_service_test.dart).

The app's [RecordCredentialService](../../../app/lib/core/record_credential_service.dart)
checks the Settings owner's saved record revision and declared slot. A backend
uses an original capture instead, never an editable record handle. Neither caller
chooses the native key or reference. The **protected envelope** must match the
declared kind (`secret-text` or `managed`), owner, type, collection, immutable
record ID, slot and reference. Copying a valid reference to another slot does not
transfer the secret. A malformed or foreign envelope fails validation; it cannot
be repaired, overwritten or deleted as though the slot were empty.

The **whole encoded envelope** must fit before either store changes. Reads check
the actual stored bytes; nothing is truncated to fit. The [native capacity](../../../packages/credential_store/lib/protected_value_limits.dart)
is distinct from policy for association contents and delivery.

| Manual operation | Order and consequence |
| --- | --- |
| Check | No reference means no OS read. An attached reference may be verified present, confirmed missing locally, or unreadable. Locked, corrupt, ambiguous or failed storage is **not** absence. Check returns status, not the secret or proof it works. |
| Attach / establish locally | Attach conditionally saves a fresh reference **before** creating the protected value. A failed create can leave the reference in TOML. Establish locally reuses an existing reference only after confirming absence; it never overwrites. |
| Replace | Require a valid bound value, replace it under the **same** reference, and verify exact contents by read-back. A missing local value is not an invitation to create one. |
| Forget | Validate and delete a present bound value, confirm absence, **then** conditionally detach the reference. A confirmed missing value can be detached without deletion. Failed detachment can leave a dangling reference; it does not undo OS deletion or revoke remote credentials. |

Each local association workflow holds the shared Settings admission gate, including
during a keyring wait. Before replacement or deletion the credential queue checks
the actual protected binding; after preflight the coordinator rechecks the
whole-record baseline just before the OS mutation. A rejected precondition is not an uncertain
write. Once an invoked mutation cannot be verified, further mutations of **that
reference** are fenced locally. Explicit **Reconcile** checks the actual bound
value or confirms absence; presence alone does not verify a replacement. It does
not retry the operation. Configuration conflict requires **Reload**, not keyring
reconciliation. See [preconditions and uncertain outcomes](../../../app/test/core/credential_service_test.dart).
There is no cross-process keyring compare-and-swap or transaction spanning TOML
and protected storage; external edits can race a completed check.

## Record credential management

Global Settings generates credential controls only for declared slots on **saved**
records. Opening, reopening, navigating and reloading do not inspect the vault.
Manual slots start unchecked. Check enables actions appropriate to the local
observation above; Forget requires confirmation. Secret input is masked, never
prefilled and never saved with ordinary drafts. Cancel, collapse, navigation,
dismissal and settlement (including failure) clear the input. Status and failures
must not display references, envelopes, secrets or native error text. Dropping
controllers and redacting diagnostics do not zero immutable strings or runtime
copies. See the [controls](../../../app/lib/ui/settings/record_credential_controls.dart)
and [Settings dialog tests](../../../app/test/record_credential_settings_dialog_test.dart).

Adopt the latest acknowledged record handle, **including one returned with a
partial failure**, only for that record. Preserve its unsaved ordinary fields
and sibling records' baselines; do not merge fields or reload the collection
behind the user's back. A stale/configuration failure blocks that record until
deliberate Reload with the usual dirty-draft confirmation. [RecordCollectionPanel](../../../app/lib/ui/settings/record_collection_panel.dart)
also keeps credential acknowledgements distinct from runtime apply results.

A managed slot without a presentation is informational. If declared, the owning
frontend's control mounts only in that saved record's expanded details. Missing
frontend, backend or saved authority leaves it unavailable, never a manual editor.
The control receives the saved ID and a scoped owning-backend bridge, **not**
draft fields, an edit handle or credential access. A host mutation of that record,
even by another owner, withdraws new admission on the [old saved baseline](../../../app/lib/core/saved_record_authority.dart).
Ordinary Save/Delete cannot reuse it even if the bytes match again. Same-reference
managed rotation does not retire the ordinary view. If the control owns runtime
publication, admitting its mutation invalidates the previous apply acknowledgement;
it does not enqueue another apply or make the control's outcome an apply receipt.
See the [saved presentation access contract](../contracts-and-capabilities/frontend-backend-access.md#saved-credential-presentation-access)
for the exact mount, permitted methods and settlement of an already-admitted call.

## Application retention and shutdown

The [application](../../../app/lib/application.dart) owns the credential service
and pairs it lazily with its Settings owner and association coordinator. Closing
Settings drops presentation, not an admitted write; reopening reads through the
retained owner. Pending or rejected exit does not close the owners. Accepted
shutdown fences new Settings and association work synchronously, retires managed
reservations, and drains admitted local workflows, captures and reads before
releasing the worker and closing the credential dependency. A blocked OS prompt
can delay the drain indefinitely. Fencing a caller is not cancellation or rollback.
See [dismissal, rejected exit and shutdown tests](../../../app/test/record_credential_application_lifecycle_test.dart).

## Live credential captures

**Same snapshots, different privileges.** The [Settings worker](../../../app/lib/core/global_settings_service.dart)
projects immutable ordinary records and, only for granted slots, retains a private
batch from the *same validated record snapshots*. References, bindings, file
baselines and mutation epochs are not in the backend's record values. The
[credential host](../../../app/lib/core/backend_credential_host.dart) binds the
actual batch to the exact prepared installation and connection generation.
Copying a projection, matching IDs, consuming the record type or calling
[currentRecords()](../contracts-and-capabilities/infrastructure-access.md#backend-configuration-observation)
does not mint, refresh or transfer that authority.

The manual startup reader stays with its original records. A managed startup
capture selects from **its own scan**; ordinary startup records can differ. After
readiness an explicit live capture can pair fresh records with the slots actually
granted. It does not redirect startup reads, upgrade an older capture, access the
vault or alter Settings edit baselines.

Only eligible records present in a capture can be used. A malformed sibling need
not hide healthy records; incomplete, even empty, is not proof of deletion. A
failed scan or over-limit projection yields no capture, not truncated success.
Completeness proves neither credential presence nor authentication. See the
[startup grant tests](../../../app/test/core/backend_credential_host_managed_cases.dart)
and [startup and live capture contract](../contracts-and-capabilities/credential-access.md#startup-and-live-captures).

## Backend credential delivery

A [manual slot read](../contracts-and-capabilities/credential-access.md#reading-a-manual-slot)
checks the original record and association before and after the OS
wait, without holding the Settings writer across it. It validates the manual
kind and full protected binding; a nonreconciling read cannot clear uncertainty.
Just before delivery the root isolate checks liveness and the worker's mirrored
per-record mutation epoch. Host changes that advance this epoch wait for root
acknowledgement before proceeding, so even a change after the worker postcheck
can fence delivery.

The worker pins the file's canonical location and incarnation as well as its
bytes. Rename, deletion, type/reference changes, equal-byte replacement and
change-then-restore cannot transfer or revive a stale capture. A same-reference
**manual** replacement advances the record epoch even when TOML is unchanged;
unaffected records retain their authority. Supported root aliases share mutation
identity, and retargeting an alias does not retarget access. Failure to establish
file identity denies the read, not the ordinary projection, and does not by
itself prove permanent staleness. To use a renamed or changed record, capture
afresh. See [file validation](../../../packages/settings_host/lib/src/configuration_records.dart)
and [authority, rename and delivery-race tests](../../../app/test/core/startup_credential_authority_test.dart).

Release fences new access and late results for that capture; generation retirement
revokes that connection's authority. Neither cancels OS I/O, retracts an HTTP
request already started, nor erases a delivered secret from a backend. These
checks are not isolation from trusted native code, an atomic multi-file snapshot
or a subscription to external keyring changes. Capture neither applies a record
nor publishes a provider. The contract owns [bounded retention and drain](../contracts-and-capabilities/credential-access.md#release-retirement-and-late-results)
and [confidentiality at delivery](../contracts-and-capabilities/credential-access.md#confidentiality-and-provider-use).
