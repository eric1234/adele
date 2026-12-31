# Declarative configuration records

Role: Canonical architecture for identified configuration, its authoring surface
and nonsecret backend observations.

A record is a durable definition, such as an Agent or a Model Preset. A plugin
declares a type; ADELE validates, stores and presents its records. The
declaration does not create any instances. A saved record is not a Profile,
credential, live provider, selected Session model or Run. Records currently
belong to the global configuration layer. There is no implemented Profile
overlay or record merge.

## Record metadata

**Collection, type and record ID answer different questions.** A collection
groups types for users (for example, **Providers**). The exact prepared
installation owns the type and supplies the meaning of its fields. A record ID
identifies one definition within a collection **across all types**, regardless
of its title or file location. A shared collection is not shared plugin
authority. The catalog rejects duplicate type IDs or conflicting collection
labels rather than choosing an installation. Optional record schemas are
discovered independently from scalar schemas and executable components. For a
new type, start with the [Agent declaration](../../../plugins/agent_configuration/records.schema.json),
[`RecordTypeDefinition`](../../../packages/settings/lib/src/records.dart) and
[prepared record schema tests](../../../packages/plugin_runtime/test/prepared_records_schema_test.dart).

A field has a local ID, not a global setting ID. Scalar fields reuse the
[scalar validators](../../../packages/settings/lib/adele_settings.dart), without
defaults or coercion. Required means present; nonblank is a separate constraint.
Omitting an optional field is not supplying `false`, `0`, an empty string or
`null`. A required field can instead declare a flat structure of required scalar
properties and a contributed editor. It is **one value**: every proposal must
contain exactly the declared properties; order is immaterial. Its parts are
not independent settings and cannot be saved separately. On disk, unknown fields
and unknown properties beside the declared ones are preserved on update, not
exposed as editable values. Host validation applies both before writing and
when reading persisted values; an editor's approval is not validation.

The collection directory identifies the collection; the TOML header identifies
the record and its type. **Neither filename nor title is an alternate ID.** A
`displayField` supplies the title (otherwise, or if blank, the observed filename
does). Titles need not be unique. Independently, a `filenameField` can name the
file **at creation only**. Both refer to required string fields. Without a
filename source the initial name derives from the record ID. An unusable or
occupied initial name needs correction; it never licenses an overwrite or a
silent suffix. The authored value itself is not normalized. For exact rules see
`RecordTypeDefinition.initialFileName` and the [creation filename tests](../../../packages/settings_host/test/record_creation_filename_test.dart).

Changing the name field later does not rename the file or reapply filename
constraints. An external rename to another valid name within the collection
preserves the embedded identity and references to it. A fresh lookup can find
the new location; an old edit handle or credential capture does not follow it.
If two readable headers claim the same ID, **neither wins**, even if only one
has a known type and valid values. The host attributes the conflict to the
files, not to an arbitrary winner. No mutation or credential access can be
based on that ambiguous lookup. Other valid records remain usable. See the
[host adapter](../../../packages/settings_host/lib/src/configuration_records.dart)
and [record store tests](../../../packages/settings_host/test/configuration_records_test.dart).

Manual and managed credential slots are separate declarations, not ordinary
fields. For example, the [OpenAI types](../../../plugins/openai/records.schema.json)
share a collection but declare different credential lifecycles. A slot does not
grant vault access, and creating a record does not authenticate. For managing
an association on a **saved** record rather than editing its draft, see
[credential management](credentials.md#record-credential-management) and
[saved presentation authority](../contracts-and-capabilities/frontend-backend-access.md#saved-credential-presentation-access).

## Creating and editing records

Global Settings lists valid records by collection alongside diagnostics for
individual files it could not interpret. Unknown types, invalid values and
ambiguous records stay on disk, without mutation controls or automatic repair.
A directory-wide failure is not an empty list. Add and Edit use the same type
declaration. The host generates a stable random ID for each new type's draft;
headless creators supply an explicit ID. Editing cannot change the collection,
type or ID. Navigation retains per-type creation drafts and separate drafts for
existing records. An already-authored optional empty string survives unrelated
edits; explicit removal writes absence, not a sentinel.

- **Create** inserts without overwriting. A known filename-only conflict with an
  editable name can be corrected in the same draft. An ID conflict, write-time conflict or uncertain
  outcome requires Reload. Seeing the attempted ID afterwards is not proof
  that this attempt created the file. If the attempted file's occupant cannot
  be identified after an uncertain create, the attempt remains blocked. Reload
  does not silently assign a new ID or retry.
- **Save** conditionally replaces the complete *known* field set against the
  loaded record. Omitted optional fields are removed; unknown contents are not
  discarded. **Delete** requires confirmation and removes the whole file, not a
  tombstone. It is blocked while any credential entries remain, including
  unknown ones. Both operations use the captured whole-record baseline, not a
  fresh lookup by title, filename or ID.
- **Reload** confirms before discarding dirty existing-record drafts in this
  collection. A successful read replaces their baselines, not creation drafts
  or other sections. A failed read retains the last display and drafts, but the
  old handles cannot write. Pre-write validation errors are correctable;
  conflicts and unconfirmed writes preserve drafts and block further writes to
  the affected record until Reload. No automatic merge, retry or optimistic
  success. Dismissing Settings drops drafts without cancelling an admitted write.

The [collection panel](../../../app/lib/ui/settings/record_collection_panel.dart)
and [dialog tests](../../../app/test/record_settings_dialog_test.dart) own draft
behavior. For a stale Save or Delete see [record views and conflicts](persistence.md#record-views-and-conflicts);
for runtime effects after a confirmed write see [targeted apply](configured-instances.md#applying-confirmed-record-changes).

## Record field editors

Without a contributed editor, the host can present ordinary scalar fields from
metadata. Naming a contributed editor selects the live frontend registration
from the **exact installation that supplied this field declaration**. Matching
an ID, a scalar type or a namespace prefix does not suffice. A missing, failed
or retired presentation leaves the field's editor unavailable. It neither
invalidates an otherwise valid value nor authorizes a substitute editor.

A [`SettingsFieldDraft`](../../../packages/ui/lib/settings_field_editor.dart)
lets the editor read **its own** field and propose a complete replacement at
the revision it observed. The host copies and bounds the proposal, checks the
live mount, editability and revision, and validates against the declaration.
There is no sibling access, component patch, mutable host map or submit
operation. Optional absence is readable; unsetting is a host action, not a
null proposal. A rejected proposal changes neither value, revision nor
transient field context. Navigation, dismissal and retirement revoke retained
callbacks. Even an accepted proposal changes only the draft: Create or Save is
the host's persistence operation. See the [field editor host](../../../app/lib/ui/settings/record_field_editor_host.dart)
and [compiled editor tests](../../../app/test/prepared_settings_field_editor_test.dart).

For a browser such as the [Model Preset's editor](../../../plugins/model_configuration/records.schema.json),
[associated Capability access](../contracts-and-capabilities/capability-consumption.md#capture-an-associated-provider-in-a-field-editor)
requires its own explicit grant. It gives neither general execution authority
nor access to the editor's backend, and no sibling editor or form behavior
inherits it.

## Record form behavior

A type may separately name one [form behavior](../../../packages/ui/lib/settings_form_behavior.dart)
from its exact owning frontend. Unlike a field editor, this synchronous operation
observes a copy of **all declared ordinary draft values** and bounded transient
context from accepted field proposals. It receives no edit handle, store,
credential, backend or execution access. An omitted field is absent from the
draft projection; an input not yet representable may appear as null, never as a
persistable null. Reconfirming the same field value may update its transient
context without constituting an authored change.

The result changes **presentation**, not the schema: it can enable fields,
restrict declared enum choices or offer guidance. Excluding an existing choice
does not erase it. Only on an actual draft value change may the behavior also
request clearing one optional enum. The [host](../../../app/lib/ui/settings/record_form_behavior.dart)
validates the entire result before applying either the presentation or the
clear, without feeding the clear back into the hook. A missing, failed or
retired behavior leaves the declared controls and a diagnostic, not a different
implementation or a silent edit. Context is scoped to the form presentation;
neither observations nor presentation overrides persist with the record. The
[compiled form tests](../../../app/test/prepared_settings_field_editor_test.dart)
exercise rejected clears and same-value observations.

## Backend record snapshots

A backend can opt in to types declared by **its own prepared installation** via
`consumesRecordTypes`. No opt-in means no collection read. An invalid opt-in
fails that backend, not independent declarations or frontends. A type from a
different installation cannot satisfy it, even under a matching namespace. The
desktop's [Settings worker](../../../app/lib/core/global_settings_service.dart)
enumerates the corresponding collections without changing UI edit baselines.
Backend startup receives an immutable list of **only** the authorized, validated
records, ordered by collection, type and stable ID. Each carries those identities
and its declared ordinary values. Optional absence stays omission. Filenames,
unknown data, diagnostics, credential references and protected contents stay
out of the payload. Loading ordinary records does not read the vault.

Valid empty or missing collections yield an empty list without creating files.
Malformed individual records are omitted with attributable host-side diagnostics;
healthy siblings still reach the backend. The startup list does **not** include a
completeness flag. Failure to enumerate a collection or to fit the bounded
projection fails this backend's read; the host does not truncate to fit. The
snapshot is fixed for the generation; edits do not update it, restart a backend
or grant access to credentials. Shutdown fences pending starts before they can
publish a late backend. See the [projection and installation checks](../../../app/lib/core/prepared_records.dart),
[transport limits](../../../packages/plugin_backend_support/lib/adele_backend_records.dart)
and [startup/current projection tests](../../../app/test/core/startup_record_projection_test.dart).

## Live record observations

A running backend may explicitly request `currentRecords()` under its
[generation-scoped infrastructure grant](../contracts-and-capabilities/infrastructure-access.md#backend-configuration-observation).
The host fixes the scope to that exact installation's nonempty opt-in; the
request cannot choose a plugin, type, collection or context. It enumerates
current data afresh, through the same worker, without a Settings Reload or
change to any previous snapshot. Each call is a finite observation, not a
subscription. A host-side [record invalidation](persistence.md#record-invalidation)
provides neither this observation nor authority to request it. Serialization
orders host operations, not all external changes across files.

| Live read result | What the consumer can conclude |
| --- | --- |
| Complete, including a clean empty list | All valid records in the authorized selection were observed. An omitted ID was absent from this observation. |
| Incomplete (`isComplete: false`) | Present records are positive evidence. Diagnostics in any scanned collection, even for a file whose owner cannot be identified, mean an omitted ID is **not evidence of deletion**. An all-invalid collection can yield an incomplete empty list. Details stay on the host. |
| Read fails | A collection failure, exceeded scan or projection limit, or unavailable generation is neither partial nor empty success. No result authorizes an inference about absence. |

The [observation host](../../../app/lib/core/backend_configuration_host.dart)
checks the generation on admission and again after the read. Retirement fences
new calls and late publication without claiming to cancel worker I/O. Observing
a record cannot mint or refresh [credential authority](credentials.md#live-credential-captures),
register or retire a provider, or change a Run. Interpretation and any
[application of a change](configured-instances.md) are separate operations.
