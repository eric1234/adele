# ADELE Settings Host

`adele_settings_host` is the internal, Flutter-free adapter that edits global
configuration using [public Settings declarations](../settings/README.md).
[`TomlDocument`](../toml_document/README.md) parses and edits in memory;
[`ConfigurationStore`](../configuration_store/README.md) owns the conditional
file transaction. Plugins declare settings and record types; they do not import
this adapter. It does not discover installations, compose Profiles, start a
provider or apply a saved change to a running consumer.

Use [the host library](lib/adele_settings_host.dart) for both workflows below.
Supply a `ConfigurationStore` with explicit `PlatformStorageRoots`. Keep the
catalog instances: the [prepared catalog's](../plugin_runtime/lib/src/prepared_plugin_catalog.dart)
`settings` and `records` getters construct new catalogs on each access, while
an edit snapshot belongs to the one it was created with.
Run both adapters on **one owning isolate per process**, off the UI isolate.
The record API returns futures, not an independent writer. The
[desktop Settings host](../../app/README.md#global-settings) serializes these
operations on its shared worker. Mutations that change files require Linux.

## Edit a scalar override

Given the `SettingsCatalog` from the [scalar tests](test/global_settings_test.dart)
and a new configuration root:

```dart
final persistence = ConfigurationStore(roots);
final settings = GlobalSettingsStore(store: persistence, catalog: catalog);
final limit = SettingId('dev.adele.beta.output-limit');
final loaded = settings.load();
assert(loaded.resolve<int>(limit).source == SettingValueSource.defaultValue);

final draft = loaded.setOverride(limit, 5000); // No disk change yet.
final saved = settings.save(draft);
assert(saved.resolve<int>(limit).value == 5000);
final reset = settings.save(saved.resetOverride(limit));
assert(!reset.resolve<int>(limit).hasGlobalOverride);
```

In `settings.toml`, `"dev.adele.beta.output-limit"` is one literal root key,
not a dotted path. An explicit value equal to the default is still a global
override. Reset removes the key; resolving an absent key does not write a
default. Unknown entries stay in the document. An invalid stored value raises
`InvalidSettingOverride` when resolved, not a fallback to the default. Correct
an invalid proposal (`InvalidSettingValue`) before saving. A supported scalar
can be reset explicitly; unsupported structures cannot be coerced or repaired
by the adapter. A malformed file is a load failure, not an empty configuration.
See [ordinary settings](../../docs/architecture/profiles-and-configuration/settings.md)
for provenance and when runtime consumers see the value.

## Configuration Records

Use the same `persistence` and a `RecordCatalog` (normally
`PreparedPluginCatalog.records`). This example assumes the
[OpenAI declaration](../../plugins/openai/records.schema.json) is present and
both the ID and initial filename are free; no backend or credential is needed.

```dart
final records = ConfigurationRecordStore(
  store: persistence,
  catalog: recordCatalog,
);
final providers = RecordCollectionId('providers');
final id = ConfigurationRecordId('account-a');
var record = await records.create(RecordTypeId('dev.adele.openai.api-key'), id, {
  'display-name': 'OpenAI Work',
});
record = await records.update(record, {...record.values, 'display-name': 'Office'});
assert(record.fileName == 'openai-work.toml');
final listing = await records.enumerate(providers);
assert(listing.records.any((r) => r.id == id));
final byId = await records.load(providers, id);
assert(byId.fileName == record.fileName);
await records.delete(record); // Conditional on the snapshot being edited.
```

The **collection and embedded ID** identify the record across types. The
type's `filenameField` (or the ID if omitted) determines a filename **once**, at
creation. A claimed ID or occupied destination fails creation without overwrite,
even if the occupant is unreadable. Edits target the observed file; changing a
title does not rename it. After an external rename, deliberately load or enumerate
again: an old snapshot cannot update or delete at the new path. See the
[filename and competing-create tests](test/record_creation_filename_test.dart).

`update` takes the **complete desired set of known fields**, not a patch.
Omitting an optional field removes it; a required field or structured value
must be complete. Correct invalid known values (`InvalidRecordValue`) or remove
undeclared keys from the proposal before writing. Unknown *persisted* fields
and structured properties survive because the adapter edits the original
document. Formatting and comments are [best effort after an edit](../toml_document/README.md#preservation-limits).
For hand-authored records with only optional fields, use an explicit `[values]`
table so it survives removal of the last field. See `create`, `_decode` and
`update` in the [record adapter](lib/src/configuration_records.dart) for the
file representation and [record metadata](../../docs/architecture/profiles-and-configuration/records.md#record-metadata)
for declaration rules.

### Enumeration and Safety

`enumerate` returns valid records sorted by ID alongside filename diagnostics
with the original error and the ID if readable. If multiple files claim one ID,
**all claimants are excluded**, even if one has an unavailable type or invalid
fields. If the header is unreadable, never infer the ID from the filename.
A missing collection lists empty without creating anything; a failed directory
scan or a breached collection limit fails the operation, never a successful
truncated list.

Scans are bounded and nonrecursive. Ambiguous filename aliases block use of
that location. A supplied configuration root may be symlinked, but collection
aliases, symlinked collections and record-file symlinks are rejected. The
store checks insertion under its write lock, including the adapter's check for
a competing ID. For exact limits and diagnostics see `enumerate` in the
[adapter](lib/src/configuration_records.dart), the [store implementation](../configuration_store/lib/adele_configuration_store.dart)
and the [record store tests](test/configuration_records_test.dart).

## Which snapshot is stale?

- **File edit:** Keep the snapshot returned by each successful save, create or
  update. Ordinary checks compare existence and exact bytes at the observed
  path for all of `settings.toml` or **one** record. `validateCurrent` checks
  a record without refreshing it. A no-op
  still checks its baseline; a byte-identical replacement is not by itself a
  conflict. On `ConfigurationConflictException`, inspect a fresh load before
  deciding what to keep. There is no retry or merge. An
  unconfirmed write can already be on disk. See [conditional writes and platform limits](../../docs/architecture/profiles-and-configuration/persistence.md#conditional-file-writes).
- **Desktop edit:** Presentation gets an owner-bound `RecordView` revision, not
  a file snapshot. Even a successful no-op update supersedes its view. Reload
  revokes that owner's old collection views, even if the read fails; restoring
  bytes does not revive them. See [record views and conflicts](../../docs/architecture/profiles-and-configuration/persistence.md#record-views-and-conflicts)
  and the [worker revision tests](../../app/test/core/global_settings_service_test.dart).
- **Credential capture or reservation:** Matching bytes or holding an editable
  view does not establish that this is the same file. Use the [credential checks](#credential-references)
  below, not a fresh ordinary load to make an old capture pass.

## Credential References

The only permitted credential-store import here is the SDK-only
[`package:adele_credential_store/credential_reference.dart`](../credential_store/lib/credential_reference.dart).
Use `CredentialReference.parse` for identity validation, **not** native storage
operations. A valid reference does not establish access or even local presence.
See the [dependency boundary](../../docs/architecture/dependency-rules.md#credential-storage-and-identity).

`_readCredentials` in the [record adapter](lib/src/configuration_records.dart)
reads declared slots from the optional regular `[credentials]` table. Malformed
known references invalidate the record without echoing the supplied value.
Unknown entries, including nested content, stay in TOML but not in the known
`credentials` map. `setCredentialReference(expected, slot, reference)` edits
just that declared slot; `null` detaches it. Keep its returned snapshot. Even
a no-op validates the whole record. **Any** remaining credential entry blocks
deletion, known or unknown. Detaching a reference never deletes an OS value.
The [app association coordinator](../../docs/architecture/profiles-and-configuration/credentials.md#record-association-lifecycle)
owns protected envelopes and cross-store mutation; neither is part of a record edit.

For a [startup or live capture](../../docs/architecture/contracts-and-capabilities/credential-access.md#startup-and-live-captures),
`enumerate(..., captureStartupIdentity: true)` takes file observations;
`validateStartupCurrent` rechecks that incarnation as well as the ordinary
baseline. An equal-byte replacement or change-then-restore cannot revive it.
If strict identity is unavailable, credential use fails closed; ordinary
record values need no such observation. For a [managed reservation](../../docs/architecture/profiles-and-configuration/managed-credentials.md#managed-mutation-reservations),
`validateReservationCurrent` pins the edit snapshot's file on first use and
checks that pin on later use. Neither check renews the edit view or confers a
grant. For the Linux metadata and check order, see `_startupIdentities` and
`_validateCredentialFile` in the [adapter](lib/src/configuration_records.dart)
and the [file replacement and reservation tests](test/configuration_records_test.dart).

## Validation

For adapter changes, run `dart tools/adele.dart test --target adele_settings_host`
from the repository root after [bootstrap](../../docs/development/testing.md#maintained-commands).
The tests use temporary roots and real native TOML. The SDK-only reference
import does not remove the separate credential package build hook; see the
[native prerequisites](../../docs/development/toolchain/native-dependencies.md#native-toml-documents).
No real keyring, provider or CodeForge build is needed for this target.
