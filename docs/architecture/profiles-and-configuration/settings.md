# Ordinary settings

Role: Canonical architecture for scalar declarations, Global Settings and the
values delivered to runtime consumers.

## Ordinary configuration resolution

Core or a plugin declares what a setting means; ADELE owns validation,
resolution and persistence. A declaration is immutable data: a stable setting ID
under an owner namespace, a type and valid default, and product-facing labels and grouping.
The ID, not the label or category, identifies the persisted preference. The host
does not execute plugin code to compute a default, validate a value or draw an
ordinary editor. See [`SettingDefinition` and `SettingsCatalog`](../../../packages/settings/lib/adele_settings.dart)
for the scalar types and constraints, and the [resolver tests](../../../packages/settings/test/settings_test.dart)
for the meaning of a present override.

**Today the only layers are the declared default and an optional global
override.** Reading a default does not write it. A present, valid override wins
even if equal to the default: the effective value has **Global**, not **Default**,
provenance. A present but invalid known value is an error for that setting, not
inheritance, coercion or permission to substitute the default. Unknown entries
are not interpreted or removed. Reset removes the override, so a subsequent
change to the default can take effect.

Under the accepted [Profile model](../profiles-and-configuration.md#ordinary-configuration-resolution),
additional layers are eligible **per setting**. A future layered editor should
identify the scope being edited and explain inherited values. Scope, alternative
merge rules and application timing are not fields in today's scalar declaration;
it supports neither explicit null nor compound values. See
[ADR 0029](../../adr/0029-ordered-profile-composition-and-configuration-direction.md)
for the decision behind this distinction.

## Settings ownership and UX

Open **Global Settings > Preferences** to edit a scalar. The application's
catalog combines core declarations with those of prepared plugins. The editor
needs no open Project, Session or running plugin component. Categories and
sections describe product concepts, not plugin boundaries. Search and section
navigation preserve unsaved drafts. A custom editor must use the same host validation and persistence
semantics; it is not a second settings store. [Record forms](records.md#creating-and-editing-records)
are a separate surface in this dialog, not collections of scalar overrides.

The editor reads current persisted configuration on open. It keeps the last
resolved value and provenance distinct from the draft. **Save** validates and
writes that setting's explicit global override; **Reset** removes a supported
override. **Reload** rereads Preferences and discards its scalar drafts. None
of these actions replaces the startup values already in use.

A malformed file or I/O failure is not an empty configuration. An invalid
known override has no effective value to display; reset it if its stored shape
allows removal, otherwise correct the file and Reload. A conflicting save
leaves the external edit intact. A lost write acknowledgement is different: the
write may already have reached disk. After either failure the editor keeps the
last loaded values visible and requires Reload, not retry or merge.
Installation metadata repairs require restart, not a configuration Reload.
See the [scalar panel](../../../app/lib/ui/settings/scalar_settings_panel.dart),
[dialog tests](../../../app/test/global_settings_dialog_test.dart) and
[persistence boundary](persistence.md) for the worker and conditional writes.

## Startup snapshots

Discovery reads optional [prepared declarations](../plugin-layout.md#prepared-installation-snapshot)
before activation. The installation supplies the declaration owner; a schema
cannot name another owner. A malformed schema is diagnosed independently of
other installations and executable components. Conversely, an executable startup
failure does not remove valid declarations from Settings. Duplicate IDs reject
aggregation rather than letting discovery order decide. See the
[prepared schema tests](../../../packages/plugin_runtime/test/prepared_settings_schema_test.dart).

At desktop startup the host resolves the scalar catalog once through its Settings
worker. Core and independently activated plugin components read their own values
from the **same** [`PreparedSettingsSnapshot`](../../../app/lib/core/prepared_settings.dart).
The frontend can read its declared scalars through a read-only bridge; backend
bootstrap receives a [copied immutable map](../../../packages/plugin_backend_support/lib/adele_backend_settings.dart)
of its resolved values. Both projections require the **exact prepared
installation and its declarations**. A matching ID prefix or a rediscovered
installation with the same ID confers no access. Neither consumer gets native
documents, filesystem access, other plugins' values or a settings mutation API.

An invalid value for a declared plugin setting prevents only that plugin's
components from activating. If the whole file cannot be read or the scalar
catalog cannot be aggregated, components with declarations cannot obtain their
snapshot; components with no declarations can still start. A missing or invalid
schema is not by itself an executable failure, but a consumer requiring an
undeclared or unresolved value fails rather than inventing one. See the
[bootstrap owner](../../../app/lib/core/application_plugin_bootstrap.dart) and
[prepared Settings tests](../../../app/test/prepared_settings_test.dart).

Writing a setting changes persisted configuration; the owner defines **when it
affects work**. There is no file watcher or general live reconfiguration here.
For example, Source Editor reads its [folding preference](../../../plugins/source_editor/settings.schema.json)
when constructing an editor from the startup snapshot. Opening another editor
in the same application still uses that snapshot. The [Conservative policy setting](../../../plugins/conservative_tool_policy/settings.schema.json)
controls whether that policy is expected at startup, not whether its plugin is
active or a particular tool call is allowed. [Authorization composition](../execution-model/tools-and-authorization.md#authorization-composition)
owns those invocation decisions. Named records may instead have an explicit
[targeted apply boundary](configured-instances.md#applying-confirmed-record-changes).

## Run invocation limit

In **Global Settings > Preferences > Agents / Execution**, **Maximum Model
Invocations per Run** sets the [per-Run invocation ceiling](../execution-model/inference.md#per-run-invocation-ceiling).
The [core declaration](../../../app/lib/core/prepared_settings.dart),
`dev.adele.core.execution.max-model-invocations`, accepts a positive integer and
defaults to `80`. It is available even with no plugins installed.

The host captures the effective value at startup. An invalid or unavailable
limit prevents Run admission rather than allowing unbounded execution. Changes
require restarting ADELE, even for later Runs. The limit is neither Chat Session
state nor a persisted per-Run preference.

If you saved an override for `dev.adele.plugin.chat-strategy.max-model-invocations`,
reapply it under the core setting. The retired key remains unknown settings-file
content, not an alias.
