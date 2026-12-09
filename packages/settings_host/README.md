# ADELE Settings Host

`adele_settings_host` is an internal, Flutter-free adapter connecting the public
[`adele_settings`](../settings/README.md) scalar and record declarations to
[`ConfigurationStore`](../configuration_store/README.md) and
[`TomlDocument`](../toml_document/README.md). It owns no file transaction, parser,
native build, plugin discovery, or runtime reconfiguration mechanism.
Its only credential-store import is the SDK-only
`package:adele_credential_store/credential_reference.dart` identity entrypoint,
not native storage operations.

See [configuration architecture](../../docs/architecture/profiles-and-configuration.md)
for ordinary settings versus Profiles, named records, and domain state, and
[dependency rules](../../docs/architecture/dependency-rules.md) for the public/host
boundary. Plugins may use `adele_settings`, not this package.

## Host Workflow

Supply a `SettingsCatalog` assembled from independent declarations and a
`ConfigurationStore` configured with explicit storage roots:

```dart
import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_settings_host/adele_settings_host.dart';

final host = GlobalSettingsStore(
  store: ConfigurationStore(roots),
  catalog: catalog,
);
final id = SettingId('dev.adele.example.output-limit');
final loaded = host.load();
final initial = loaded.resolve<int>(id);
final edited = loaded.setOverride(id, 5000);
final saved = host.save(edited);
final reloaded = host.load();
assert(reloaded.resolve<int>(id).value == 5000);
final reset = host.save(saved.resetOverride(id));
assert(reset.resolve<int>(id).source == SettingValueSource.defaultValue);
```

The catalog in this example must declare `id` as an integer accepting `5000`.
Operations are synchronous. Preserve CFG2's **one owning host isolate per process**
coordination and route work off the desktop UI isolate; constructing several
independent writer isolates is not supported. The desktop's
[`GlobalSettingsService`](../../app/lib/core/global_settings_service.dart) leases
one retained worker for scalar settings and records, shared across application
owners. Its asynchronous request loop awaits each complete operation before
admitting the next, including record scans. Closing an owner fences new requests
and drains admitted operations; the last lease awaits worker exit.

`GlobalSettingsSnapshot` is an immutable pending document plus its last loaded or
saved whole-document baseline. Edits do not touch disk. `exists` describes that
baseline; `document` exposes immutable TOML for inspection. The successful `save`
result becomes the next baseline. Snapshots must use the same catalog instance,
and CFG2 rejects saves to a different configuration file. New adapter construction
and reload need no runtime or plugin backend.

## Stored Overrides

Overrides occupy root-level **literal** fully qualified keys in CFG2's existing
`<configurationRoot>/settings.toml`:

```toml
"dev.adele.example.enabled" = true
"dev.adele.example.output-limit" = 5000
"dev.adele.example.mode" = "detailed"
```

Each ID is passed to TOML operations as a one-element key path. Unquoted dotted
keys describe nested tables instead and are unrelated to this representation.
Enums are ordinary TOML strings. Defaults stay in declarations: loading an absent
file, resolving defaults, and resetting an absent key create no files or locks.
Setting a value equal to the default still creates an explicit global override.
Reset removes the key, not writes the default, and returns default provenance.

Only requested known settings are read and validated. Unknown/unavailable owners'
entries, including unsupported structures, remain untouched and cannot invalidate
independently known settings. Invalid known scalar values produce
`InvalidSettingOverride` with the setting ID and violation. Unsupported known TOML
types also become this diagnostic; they are never treated as absence. Malformed
TOML, native loading failures, UTF-8 errors, and I/O failures retain the underlying
document/store errors.

`setOverride` validates the new value before editing (`InvalidSettingValue` on
failure). Existing unsupported TOML or a different scalar type fails explicitly;
there is no structural conversion/repair. An explicit same-type replacement or
reset of a supported scalar can correct an invalid range/enum value. Reset of
unsupported structures fails too. No load/resolve operation repairs or rewrites
anything, and nullable settings are not supported.

## Configuration Records

`ConfigurationRecordStore(store: ConfigurationStore(roots), catalog: records)`
provides headless CRUD in one explicit configuration root. The `RecordCatalog`
normally comes from `PreparedPluginCatalog.records`; this adapter does not scan
installations or import plugins. The root can be supplied from
`PlatformStorageRoots.configurationRoot`; it is not a process-global constant.

```dart
final records = ConfigurationRecordStore(store: persistence, catalog: catalog);
final providers = RecordCollectionId('providers');
final id = ConfigurationRecordId('account-a');
var record = await records.create(
  RecordTypeId('dev.adele.openai.api-key'),
  id,
  {'display-name': 'OpenAI Work'},
);
// record.fileName is 'openai-work.toml'; updates still use that location.
record = await records.update(record, {'display-name': 'Renamed Work'});
final collection = await records.enumerate(providers);
final reloaded = await records.load(providers, id);
await records.delete(reloaded);
```

`create` requires an unoccupied semantic ID in the collection and an unoccupied
initial filename. The adapter derives the basename from the type's `filenameField`
or, when omitted, the submitted record ID. Callers cannot override that choice.
An occupied destination is protected even if its contents cannot be parsed.
`load(collection, id)` discovers the embedded ID;
it returns an immutable `ConfigurationRecordSnapshot` with `id`, actual `fileName`,
`type`, `collection`, typed known `values` and `credentials`, the native
document, and a private conditional baseline. Absence is
`ConfigurationRecordNotFound`, not an empty valid record. Snapshots belong to the
same catalog instance and exact file path; successful updates return the next
baseline. Reconstructing the store and explicitly loading recovers persisted data.

Updates supply the complete desired known-field set. Required fields must remain
present; omitted optional fields are removed, not defaulted. False, zero and
permitted empty strings remain explicit values. Unknown desired fields are rejected, while unknown
persisted keys, tables and comments are retained by the native scalar editor. A
snapshot cannot change its record type, collection or ID. Delete removes just that
file, not credentials, other records, a mask or a cascading exclusion. It rejects
any remaining credential entries as described below.

Desired-field validation happens before document edits or filesystem access.
Unknown desired keys produce `ConfigurationRecordFormatException`; invalid known
values and unsupported document edits produce `InvalidRecordValue` before writing.
This includes an incomplete structured value or an undeclared component in a
desired value. A component is never merged from the snapshot to fill a gap.
These known prewrite failures leave the snapshot usable for a corrected update.
Do not infer prewrite safety from `ConfigurationRecordFormatException` alone:
filesystem alias checks use the same exception and remain a separate failure.

### File Format

For example, `providers/openai-work.toml` can contain:

```toml
recordVersion = 2
recordId = "account-a"
recordType = "dev.adele.openai.api-key"

[values]
display-name = "OpenAI Work"
endpoint = "https://api.openai.com/v1"

[credentials]
api-key = "cred_00000000000000000000000000000000"
```

The collection directory scopes the embedded `recordId`, which must satisfy
`ConfigurationRecordId`. Neither filename nor display name supplies semantic
identity. Records require integer version `2`, a declared type belonging to the
exact collection, and a regular `values` table (not an inline table or array). Values are literal
field keys. Unknown header/values content is not interpreted. A structured field
occupies a regular subtable, with one scalar entry per declared component. For
example, a Model Preset stores its `model` field as:

```toml
[values.model]
provider-id = "dev.example.provider.work"
model-id = "Team-A/Research:V2"
```

Only declared components appear in `snapshot.values['model']`. An update edits
those leaves in declaration order on the original native document. It does not
replace the subtable: comments, unknown components and unrelated tables follow
the same preservation rules as scalar edits. Both identifiers are saved with
the rest of the record in one conditional write. Inline tables, arrays, missing
required components and invalid known values fail rather than being repaired or
defaulted. The shared public field validator owns type, integer-bound and enum
checks; there is no endpoint/provider-specific logic.
Use an explicit `[values]` table for optional-only records: removing the last
dotted key can discard its implicit parent in the native editor. Such an update
fails with `InvalidRecordValue` before saving, including when a later field edit
encounters the missing parent. It never repairs the structure or publishes a
record without the required table.

### Credential References

`[credentials]` is an optional regular table; absence and an empty table are valid
and are not materialized by reads. Keys for declared slots must contain valid
`CredentialReference` strings, never secret values. Missing slots remain absent.
Manual and managed slots use the same `cred_` reference format. The slot kind
comes from the validated declaration, not the TOML. A managed payload, operation
state and revision stay in protected storage; changing them under an unchanged reference
does not edit the record. A declaration change does not migrate protected contents.
Malformed known references or a nonregular credentials table produce attributable
`ConfigurationRecordFormatException` diagnostics without echoing the supplied
credential value. Unknown keys and nested content are not parsed as references or
adopted as declarations, and survive ordinary value and known-slot edits.

`ConfigurationRecordSnapshot.credentials` is an immutable
`Map<RecordCredentialSlotId, CredentialReference>` of known associations.
`hasCredentialEntries` includes all direct entries, including unknown nested tables
and arrays. `delete` throws `ConfigurationRecordCredentialsPresent` if any remain;
there is no implicit OS deletion, unknown-reference cleanup or bypass flag.

`setCredentialReference(expected, slot, reference)` changes only one declared slot;
null removes it. The native document API creates a missing regular table explicitly,
not by appending text, and preserves unrelated content. Changes, no-ops and removal
use the same conditional whole-record baseline as ordinary values.
`validateCurrent(expected)` checks that baseline without writing or replacing the
snapshot, returning `expected` on success. Conflicts require deliberate reload.
Neither operation accesses the keyring or authenticates a provider. The
[app-private association coordinator](../../docs/architecture/profiles-and-configuration/credentials.md#record-association-lifecycle)
owns authorization, protected bindings, OS mutation ordering and partial-failure
recovery; this adapter owns only nonsecret persistence.

`enumerate(collection, captureStartupIdentity: true)` separately captures strict
file observations for host-authorized backend reads. `validateStartupCurrent`
checks that original observation around the ordinary conditional baseline check,
without refreshing the snapshot or writing record contents. The maintained Linux
implementation batches GNU `stat` calls around enumeration and retains device/inode,
nanosecond change/modification times, size and mode privately. Unavailable identity
is a fixed `ConfigurationStartupIdentityUnavailable`, not permission to use a weaker
baseline. Ordinary enumeration and editable `validateCurrent` semantics are unchanged.
`validateReservationCurrent` pins the incarnation on first use of an edit
snapshot for a managed mutation and checks it on subsequent calls. It never
refreshes the edit handle or turns it into a startup capture.
This adds no vault access, second configuration writer or cross-process CAS. Exact
generation permissions, mutation fencing and protected-envelope decoding remain
with the [application coordinator](../../docs/architecture/profiles-and-configuration/credentials.md#backend-credential-delivery).

### Enumeration and Safety

Record operations use bounded, nonrecursive directory scans. On Linux,
creation checks aliases and competing embedded IDs **under the store's exclusive
insertion lock**; other operations scan under its shared listing lock. Neither
sees a cooperating writer's staging files. The actual reads and
transactions remain synchronous on the owning host isolate; no additional actor
is created. Desktop collection loading and creation route through the established
Settings worker using this adapter and the same underlying store as scalar
settings, never a second UI-isolate writer. The service exposes immutable known
values and filename/record-ID diagnostic messages, not documents or conditional
baselines. It preserves whole-operation errors, including
`ConfigurationConflictException` for occupied identities, without retry or merge.

`enumerate` returns immutable records sorted by semantic ID and diagnostics
sorted by filename. A bad file does not hide healthy siblings. Each diagnostic retains the filename,
collection, record ID when valid, and original error: malformed TOML, invalid
UTF-8, schema violations, file I/O failures and size limits remain distinguishable.
Unexpected entries are reported, never followed as records. Directory-wide I/O or
enumeration-limit failures reject the operation instead of returning an empty or
successful truncated list. A missing root/collection creates no artifacts.

Only validated lowercase portable collection and file names form paths. Case and
trailing-dot/space filename aliases block operations on that location. Multiple
files claiming the same ID in one collection are all excluded, even if a claiming
file's type is unavailable or its fields are invalid. A syntactically unreadable
file gets a filename diagnostic, not a guessed ID. The filesystem store rejects
collection aliases and collection and record-file symlinks; the explicitly supplied
configuration root may itself be symlinked. Every mutation uses the existing stable
configuration lock and independent file baseline. Stale updates/deletes, including
no-op updates, require explicit reload, with no retry or field-level merge.
A snapshot never follows a moved file. After an external rename within a
collection, load or enumerate again to edit at the newly observed location.

The underlying store bounds each record at 1 MiB and scans at 1024 immediate entries
per configuration-root/collection directory, including unrelated entries. These
limits include the entry a create will add: capacity is rechecked inside the
existing write lock before creating a collection or staging, so cooperating
creates cannot overflow either directory. Full directories still permit existing
record updates/deletes; a full root permits new records in an existing collection
with room. No hidden/unexpected user names are excluded from the count. These
are fixed safeguards, not quotas or a query API. A collection result additionally
retains at most 16 MiB of valid record source; exceeding that bound rejects the
whole result, not a successful truncated list. External path changes after the
scan can still race observation; the established CFG2 uncooperative-writer and
protected-root limitations below apply. This is not an OS sandbox.

The real OpenAI declaration stores only nonsecret configuration and references and
does not start or reconfigure a provider. Secret values remain external. No Profiles,
record editing UI, secret entry, schema migrations, or runtime consumption is
implemented here.

## Preservation and Limits

All saves use CFG2's conditional-save API. Stale writes, including stale no-ops,
propagate `ConfigurationConflictException` without reload, merge, or overwrite.
Equal-value edits and absent resets preserve the original document; an unchanged
save checks the baseline but does not rewrite bytes or create a lock.

Comments, unrelated keys, and unknown values retain TOML's existing best-effort
preservation. Actual edits can normalize line endings or scalar spelling, and
removing a key can remove its attached comments. All
[CFG2 placement, lock, permissions, symlink, and durability limits](../configuration_store/README.md#placement-and-coordination)
remain unchanged. Only configuration and CFG2's local-state lock are used, never
local application data/cache or Project storage.

Linux x64 is the validated native/persistence path; changed saves on macOS and
Windows remain unsupported by CFG2. The standard transitive native TOML hook
requires pinned Rust, but no CodeForge build. Independently loaded backend AOT
native-asset packaging remains unvalidated and unchanged. A successful save does
not mean an active plugin, provider binding, or in-flight Run adopted the value.
Prepared discovery belongs to `plugin_runtime`. Profiles/Projects, Settings UI,
secrets, watching, automatic merging, and runtime application boundaries are not
implemented by this adapter.

## Validation

After bootstrap with the [native prerequisites](../../docs/development/toolchain/native-dependencies.md#native-toml-documents):

```sh
dart tools/adele.dart test --target adele_settings_host
```

Run `dart analyze --fatal-infos` in this package for focused analysis. Tests use
isolated temporary roots and the actual CFG2 store with Rust TOML, not mocks. The
public semantic target `adele_settings` needs no Rust/native preparation.
`configuration_records_test.dart` publishes the OpenAI, Agent and Model Preset
schemas through the stock preparation helper, discovers them without executable startup, and
exercises independent records using real native TOML and conditional persistence.
It also covers credential-reference edits, unknown-content preservation, malformed
known entries, deletion guards, and conflicts shared with ordinary value edits.
A test-only job declaration covers Boolean, bounded integer and enum reuse.
The desktop's
[`global_settings_service_test.dart`](../../app/test/core/global_settings_service_test.dart)
covers worker-side record loading/creation, immutable presentation results,
malformed siblings, native persistence, cross-owner scalar/record serialization,
and shutdown fencing/draining using the existing process-lock fixture.
