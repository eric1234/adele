# Configuration persistence

Role: Canonical architecture for host-owned configuration files, conditional writes and the lifetime of Settings edit views.

## What belongs in configuration

Human-editable, potentially Git-managed **global configuration** holds user
preferences and named definitions. It can outlive the plugin version or
activation that made it editable: an unavailable declaration is not permission
to discard a user's data. [ADR 0029](../../adr/0029-ordered-profile-composition-and-configuration-direction.md)
explains why deactivation retains dormant configuration.

**Local state** is frequently changing, machine-local information such as recent
Projects; **local application data** is other durable host-managed data;
**cache** is disposable and rebuildable. None is an override layer.
Protected secrets belong to app-private OS storage, not to any of these files.
[Project backing](../product-model/project-storage.md) and
[plugin-owned Session state](../plugin-system/persistence.md) have their own
owners and lifetimes; neither is a global settings store.

[`PlatformStorageRoots`](../../../packages/platform_storage/lib/adele_platform_storage.dart)
resolves the four distinct global filesystem roots for Linux, macOS and Windows,
or accepts explicit roots. It neither opens nor creates directories. The
application uses the same captured roots for startup configuration and Settings.
Choosing a location grants no plugin filesystem access and says nothing about
whether this host supports writes.

## Reading and preserving TOML

Human-editable configuration uses TOML. [`TomlDocument`](../../../packages/toml_document/lib/adele_toml_document.dart)
wraps Rust `toml_edit` in a Flutter-free, immutable Dart document boundary. It
validates and edits documents, not files. The
[scalar](../../../packages/settings_host/lib/adele_settings_host.dart) and
[record](../../../packages/settings_host/lib/src/configuration_records.dart)
adapters interpret declarations and edit the original document, not a new file
reconstructed from visible values. They own neither the parser nor the write
transaction.

Reads create no files, directories or locks and never materialize defaults. A
missing `settings.toml` supplies an empty document; a missing collection lists
no records. Looking up an absent record ID does not fabricate an empty record.
Malformed TOML, invalid UTF-8 and I/O failures are not absence or
permission to reset. A bad record gets a diagnostic alongside healthy siblings;
a failed directory scan is not an empty or successful partial collection.

Ordinary field edits change only declared values. Unknown settings, record
fields, structured properties and credential entries stay in the document, not
in the editable projection. The host rejects undeclared fields in a proposed
edit. An unsupported **known** value is an error, not an invitation to
coerce it. Unchanged documents retain exact bytes. On a real edit, preserving
comments and formatting is [best effort](../../../packages/toml_document/README.md#preservation-limits),
not byte-for-byte reproduction. See the [record preservation cases](../../../packages/settings_host/test/configuration_records_test.dart).

## Conditional file writes

[`ConfigurationStore`](../../../packages/configuration_store/lib/adele_configuration_store.dart)
checks the last observed **existence and exact bytes at the observed path**.
A missing file differs from an empty file. The unit of conflict is the whole
settings document or one whole record file, not the edited key and not the
whole collection. Even a no-op save must pass the check; success does not
rewrite the file or create a lock. A record update or delete cannot follow an
external rename or recreate a missing target. Reload to discover the same ID at
its new location.

Cooperating processes share a stable advisory lock under **local state**, outside
the possibly version-controlled configuration tree. Changed saves recheck the
baseline and publish complete, flushed content by rename on the destination
filesystem. Record creation holds the same exclusive lock across the bounded
collection scan, the semantic adapter's check for another claim on the embedded
ID, and insertion at an unoccupied filename. Two creators cannot win by choosing
different names for the same ID. Conditional deletion uses the same lock and
removes only the observed file. This is not a multi-file transaction.

A symlinked configuration root is supported. A settings-file symlink can be read
but must not be replaced by a changed save; records require regular files and
reject symlinked collection directories and file entries even for reads.
**Changed saves, record creation and changed deletions require Linux; Linux x64
is the maintained validation path.** Root resolution elsewhere is not write
support. Atomic visibility does not guarantee survival of power loss. External
editors and Git need not take the lock and can race the final check. There is
no unconditional cross-process compare-and-swap, automatic merge or blind
retry. See [file transaction tests](../../../packages/configuration_store/test/configuration_store_test.dart)
and [replacement and durability limits](../../../packages/configuration_store/README.md#replacement-and-preservation).

## Record views and conflicts

The desktop's [`GlobalSettingsService`](../../../app/lib/core/global_settings_service.dart)
leases **one retained worker** through the Flutter root isolate. Application
startup reads, scalar edits and record operations share it. The standalone
[prepared snapshot loader](../../../app/lib/core/prepared_settings.dart) is read-only, not
another writer. The worker awaits each complete request, including
asynchronous enumeration, before starting another owner's request. Separate
owners have independent baselines, not independent writers: process-scoped file
locks cannot serialize isolates in the same process.

Presentation receives immutable values, provenance and diagnostics. A `RecordView`
also names the record and its observed filename and carries an opaque revision
bound to its service owner, collection, ID and type. Only the worker has the
document and file baseline. Neither a filename nor an equal copy of the displayed
values is an edit handle. Backend record observations neither issue edit handles
nor refresh existing ones.

| Event | Effect on editing |
| --- | --- |
| Successful load, create or update | Publish a fresh view for that record. Even a successful no-op update supersedes the old revision. Confirmed deletion retires it. |
| Foreign view or superseded revision | Reject it without retiring the current revision. A scalar edit or an edit to a sibling record does not advance this record's baseline. |
| Proposed fields rejected before mutation admission, or deletion blocked by any remaining credential entry, including an unknown entry | The handle remains usable. Do not treat a filesystem failure as field validation. |
| Conflict against the current baseline, or unconfirmed record write | Fence the affected record until explicit Reload, not its siblings. A create conflict can also retire the targeted ID's existing baseline. An error after publication is not proof of rollback. Keep drafts for inspection; do not retry against fresh data. |
| Deliberate collection Reload | Revoke this owner's older views for that collection **even if reading fails or bytes are unchanged**. Only a successful read publishes replacements. Previously displayed data after a failed read is not authority to write. |

An external replacement with identical bytes is not, by itself, a file conflict.
Conversely, restoring old bytes cannot revive a retired worker revision. For
a view issued with a [saved credential presentation baseline](../contracts-and-capabilities/frontend-backend-access.md#saved-credential-presentation-access),
a same-record host mutation also fences the old view against Save or
Delete, even if another owner writes identical bytes. See the [worker revision
and cross-owner tests](../../../app/test/core/global_settings_service_test.dart)
and [conflict, draft and reload cases](../../../app/test/record_settings_dialog_test.dart).

## Record invalidation

After `GlobalSettingsService` acknowledges an ordinary Create, Update or Delete,
the host signals each matching observer once, including for a successful no-op
update. This in-memory hint carries no record data. It means a presentation may
need a [fresh observation](records.md#live-record-observations), not that bytes
necessarily changed or that a backend [applied the change](configured-instances.md#applying-confirmed-record-changes).

Observers choose declared types from their own catalog. Delivery crosses live
Settings owners only for the same normalized configuration root, collection
and type. Registration neither reads nor replays anything. Cancellation and
owner close stop delivery immediately; an admitted write that succeeds during
close can still signal other live owners.

The prewrite fence for saved credential presentations can retire authority even
if persistence later fails. It is not an acknowledgement. Failed or uncertain
writes, credential-only operations, scalar settings, reads and external edits
do not signal record observers.

## Dismissal and shutdown

Closing Settings discards presentation, not an admitted write. Reopening queues
a fresh read after admitted work. On accepted shutdown, the [application](../../../app/lib/application.dart)
fences new Settings and association requests and drains admitted work before
releasing their dependencies. The last Settings lease waits for worker exit; a
new writer may not overlap the retiring one. Rejected exit leaves the existing
owners usable. See the [dismissal and shutdown tests](../../../app/test/record_credential_application_lifecycle_test.dart).
