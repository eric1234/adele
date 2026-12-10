# ADELE Configuration Store

[`ConfigurationStore`](lib/adele_configuration_store.dart) is the internal,
Flutter-free host API for conditional writes to `<configurationRoot>/settings.toml`
and individual TOML record files. [`PlatformStorageRoots`](../platform_storage/README.md)
supplies the paths; [`TomlDocument`](../toml_document/README.md) edits the
contents in memory. Use the [Settings host](../settings_host/README.md) for
declared settings and identified records. This store does not interpret their
values, manage credentials or Project data, or give plugins filesystem access.
See the [persistence boundary](../../docs/architecture/profiles-and-configuration/persistence.md#conditional-file-writes).

## Edit a file conditionally

Given host-supplied `roots` (use scratch roots for these examples), load once,
edit the loaded document, and keep the snapshot returned by each save:

```dart
final settings = ConfigurationStore(roots);
final loaded = settings.load();
final edited = loaded.document.setScalar(['limit'], 8);
final saved = settings.save(loaded, edited);
final next = settings.save(saved, saved.document.setScalar(['limit'], 16));
```

A `ConfigurationSnapshot` contains an immutable document and a baseline for
**one path: existence and exact bytes**. A missing file loads as an empty
document with `exists == false`, without creating anything. An existing empty
file is different. Invalid UTF-8, malformed TOML and I/O failures are errors,
not permission to start from an empty document.

Even a change to an unrelated key can cause `ConfigurationConflictException`.
Timestamps are irrelevant; replacing the file with identical bytes is not a
conflict. A snapshot works across store instances for the same path, not across
paths. If the source text is unchanged, `save` still checks the baseline, but
takes no lock, rewrites nothing and returns the same snapshot. On conflict, reload and decide
whether the edit still applies. There is no automatic reload, merge or retry.

## Create, list and delete record files

`recordFile` derives `<configurationRoot>/<collectionId>/<fileName>` without
I/O. Each file has its own baseline and the same `load` and `save` workflow as
settings. Use `create` rather than testing for absence yourself. This scratch
example needs only valid TOML, not a Settings record declaration:

```dart
final file = settings.recordFile(collectionId: 'examples', fileName: 'work.toml');
final created = file.create(TomlDocument.parse('value = 1\n'));
final entries = await settings.listCollection('examples');
assert(entries.any((entry) => entry.name == 'work.toml'));
final missing = file.delete(created); // Checks the file, not the listing.
assert(!missing.exists);
```

`create` and `delete` are record-only. Create never overwrites an occupied
target, even if empty or malformed, and can create an empty file. Delete
checks the snapshot before removing the observed file; with an absent baseline
it just checks that the path is still absent, without taking a lock.

`listCollection` returns sorted, immutable immediate names and entry types. It
does not parse records, filter unexpected names or follow entry symlinks. A
missing collection lists empty; a scan error or exceeded bound fails the whole
listing, never a successful prefix. The root scan rejects ambiguous collection
names (such as `Examples` or `examples.` for `examples`) even if the canonical
directory is missing. Returned names are observations, not paths to open after
normalization. See [`ConfigurationStore`](lib/adele_configuration_store.dart)
for the portable filename grammar, alias comparison, record byte and directory
entry limits.

## Placement and Coordination

Route file operations and collection scans through **one owning isolate per
process**, off the UI isolate: a lock wait can block it. The
[desktop Settings worker](../../app/README.md#global-settings) is the application
owner. All cooperating processes must share the stable advisory lock at
`<localStateRoot>/configuration/settings.lock`, outside potentially Git-managed
configuration. Unix locks coordinate processes, not their isolates; closing a
second handle in the same process can release the lock. Do not open it in
another isolate, or delete or replace it while writers may use it. Its continued
presence does not mean it is held.

- **Mutations:** Changed saves, record creation and changed deletes take the
  same exclusive lock. Record insertion, including a changed save against absence,
  checks capacity under that lock: it needs room for a file in the collection
  and, only for a new collection, a directory in the root. With `prepareCreate`,
  the [record adapter](../settings_host/lib/src/configuration_records.dart) checks
  sibling filename aliases and embedded ID claims on the same locked listing
  before publication. Its callback must not yield or re-open the lock. The
  store's raw `create` does not establish semantic record identity.
- **Listings:** On Linux, scans take a shared lock if the lock file exists, so
  they do not count a cooperating writer's transient staging. Readers never
  create the lock. If it appears during an unlocked scan, the reader repeats
  the scan under lock, even after a scan error. Listing and subsequent file
  loads are not an atomic collection snapshot; there is no multi-file write.

## Replacement and Preservation

Changed writes require Linux; Linux x64 is the maintained validation path. A
changed save stages and flushes complete content on the destination filesystem,
rechecks the baseline, then publishes by rename without truncating the old
file. New files are private; replacements preserve ordinary permission bits,
not ownership, ACLs, extended attributes or hard-link identity. On an edit,
[TOML formatting preservation](../toml_document/README.md#preservation-limits)
is best effort, and a leading UTF-8 BOM can be lost. A no-op retains the
original bytes.

A symlinked configuration root is supported. A settings-file symlink to a
regular file permits load and no-op save, not replacement; a dangling link is
not absence. Record operations reject symlinked collection directories. Listing
reports file symlinks, but loading or mutating a record requires a regular file:
even no-ops reject links, including dangling ones. Use trusted roots: external
editors and Git need not take the lock and can race the final check. The store
does not guarantee compare-and-swap against them or confinement against hostile
path replacement.

Atomic visibility is not power-loss durability: the containing directory is not
fsynced. Interrupted staging can leave entries that count toward limits and
need explicit cleanup. An error during cleanup or unlock **can follow a
successful publication**. Reload to establish the outcome before retrying.

## Validation

The [file transaction tests](test/configuration_store_test.dart) cover conflicts,
replacement failures and bounded listings. The [writer fixture](test/fixtures/writer.dart)
exercises cross-process contention; the [Linux directory reader](lib/src/linux_directory.dart)
implements the bounded synchronous scan. For focused validation, see the
[native TOML and permission-test prerequisites](../../docs/development/toolchain/native-dependencies.md#native-toml-documents),
then run `dart tools/adele.dart test --target adele_configuration_store` from the
repository root.
