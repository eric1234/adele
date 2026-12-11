# ADELE Settings

`adele_settings` is an experimental public, pure-Dart package for declaring and
validating configuration. `SettingsCatalog` resolves a scalar preference from
its default and an optional global override. Use `RecordCatalog` for named
records: each has an identity within a collection and values checked against a
plugin-owned type. Both catalogs hold immutable declarations, not user data.

Import `package:adele_settings/adele_settings.dart` for both APIs. For prepared
plugins, the [runtime catalog](../plugin_runtime/lib/src/prepared_plugin_catalog.dart)
discovers the JSON schemas and supplies the installation owner. Constructing a
declaration here neither registers a plugin nor applies configuration at runtime.

## Declare and resolve a scalar setting

The [Source Editor folding preference](../../plugins/source_editor/settings.schema.json)
is a complete plugin declaration. Its Dart equivalent shows how a caller can
resolve it without loading a file:

```dart
import 'package:adele_settings/adele_settings.dart';

final folding = SettingDefinition<bool>(
  id: SettingId('dev.adele.source-editor.enable-folding'),
  owner: SettingOwnerId('dev.adele.source-editor'),
  label: 'Enable Code Folding',
  category: 'Editor',
  section: 'Display',
  type: const BooleanSettingType(),
  defaultValue: false,
);
final catalog = SettingsCatalog([folding]);
final inherited = catalog.resolve<bool>(folding.id); // false, defaultValue
final explicit = catalog.resolve<bool>(
  folding.id, globalOverrides: {folding.id: false},
); // false, global; hasGlobalOverride is true
```

Use the stable ID, not a label or section, for lookup. The ID must be beneath
its `SettingOwnerId` at a dot boundary. The owner is a namespace, not proof of
plugin authority. `SettingsCatalog` sorts declarations by ID and rejects
duplicates rather than choosing an owner. Defaults and overrides use the same
[scalar validators](lib/adele_settings.dart): booleans, native integers,
strings (optionally constrained), or exact enum strings rather than their
display labels. Values are not coerced.

To reset, omit the key on the next resolution. A present `null` or invalid
override for the requested setting throws `InvalidSettingOverride`; it does
not select the default. Unrelated keys in the map are not inspected. See the
[resolution tests](test/settings_test.dart) for typed lookups and provenance,
or [ordinary settings](../../docs/architecture/profiles-and-configuration/settings.md)
for when the application uses a resolved value.

## Author a record type

Start with the [Agent record schema](../../plugins/agent_configuration/records.schema.json).
For its Dart counterpart, [`RecordTypeDefinition`](lib/src/records.dart), choose
a type ID beneath the declaring `PluginId`, a collection ID and label, a type
label, and an ordered list of fields with local IDs. Scalar fields reuse
`SettingType` validation but have **no defaults**. Required means the key must
be present, not that its text must be nonblank. Omit optional fields that have
no value; `false`, `0` and `''` are authored values when valid, and `null` is not.

For example, given the prepared Agent type `agentType`:

```dart
final records = RecordCatalog([agentType]);
final agent = records.definition(
  RecordTypeId('dev.adele.plugin.agent-configuration.agent'),
);
final id = ConfigurationRecordId('reviewer');
final values = agent.validate(id, {
  'name': 'Code Reviewer',
  'instructions': 'Check the proposed change.',
}); // optional description is absent
final initialName = agent.initialFileName(id, values); // code-reviewer.toml
```

`displayField` supplies the title; without a nonblank title the host shows the
observed filename. `filenameField` separately supplies the initial name. Both
refer to required ordinary string fields. `initialFileName` derives a portable
basename **only at creation** (from the record ID if no filename field is
declared). Changing the title does not rename the saved file or change the
record ID. That ID is unique within
the collection across types, not derived from the title. `RecordCatalog`
accepts types sharing a collection if their collection labels agree exactly;
it rejects duplicate type IDs or conflicting labels.

- **Structured value:** The [Model Preset schema](../../plugins/model_configuration/records.schema.json)
  uses `StructuredRecordFieldType` for one model selection. Declare a required
  field with a contributed editor owned directly by the type's plugin. Supply
  the complete flat map of declared scalar properties, not a patch or extra
  keys. Neither an editor nor `formBehavior` replaces validation.
- **Credential association:** The [OpenAI record types](../../plugins/openai/records.schema.json)
  declare `RecordCredentialSlotDefinition`s in `credentialSlots`, not `fields`.
  Choose `secretText` for manually entered text or `managed` for a payload the
  plugin interprets and the host protects. Only a managed slot can name a
  saved-record presentation. Slots contain neither a secret nor a reference and
  grant no access; the application owns the [association lifecycle](../../docs/architecture/profiles-and-configuration/credentials.md#record-association-lifecycle).
- **Validation result:** `validate` returns an immutable map of known fields in
  declaration order or throws `InvalidRecordValue` identifying the bad field.
  It ignores unknown top-level keys. Do not serialize the result as a replacement
  document: the [Settings host](../settings_host/README.md) rejects attempts to
  edit undeclared fields and preserves unknown persisted fields and properties.

For exact ID rules, use the [public ID validator](../plugin_api/lib/src/public_id.dart)
for namespaced IDs and the record constructors for local IDs. The [record tests](test/records_test.dart)
exercise structured fields, initial filenames, credential slots and catalog conflicts.
For record identity and editor behavior, see [record metadata](../../docs/architecture/profiles-and-configuration/records.md#record-metadata).
The [application](../../app/README.md#global-settings) hosts Settings widgets,
credential operations and runtime application of changes; this package has no
TOML, conditional file persistence or native dependency.

For changes to these declarations, the focused test target from the repository
root is `dart tools/adele.dart test --target adele_settings`.
