# Agent Configuration backend

The [AOT entrypoint](bin/agent_configuration_backend.dart) serves the
[catalog and selection contracts](../contract/lib/agent_configuration_contract.dart)
and a separate Run-bound instruction source. It reads global definitions via
host configuration and stores Session choices via Project storage. Neither
service exposes a model tool or executes an Agent.

## Reading definitions

[`AgentCatalogBackend.readAgents`](lib/agent_configuration_backend.dart) calls
[`currentRecords()`](../../../../packages/plugin_backend_support/README.md#current-records) for each request. The [installation](../../../../tools/backend_artifacts.dart)
opts into its own [Agent record type](../../records.schema.json), not peer
definitions or credentials. The catalog returns immutable definitions in stable
ID order, preserving strings and mapping absent optional fields to null. It
forwards `isComplete`: a present ID is usable even if other records were
omitted. Only a complete observation establishes absence. A read or projection
failure returns no snapshot, not startup data or a previous success. See
[live record observations](../../../../docs/architecture/profiles-and-configuration/records.md#live-record-observations)
and the [hosted catalog tests](../frontend/test/desktop/agent_catalog_integration_test.dart).

## Selection storage

[`AgentSelectionBackend`](lib/src/agent_selection_backend.dart) owns the
`adele_agent_selections` table. Each row ties a published Session to a nullable
global record ID and a revision. No row means no selection at revision zero.
The [selection service](../contract/lib/agent_configuration_contract.dart) exposes three operations:

- `readSessionSelection` returns the stored snapshot without reading Agents or
  changing the selection, even if the selected definition has been deleted.
- `updateSessionSelection` explicitly writes against the caller's revision. A
  non-null ID must appear in a fresh observation. An explicit clear needs no
  catalog. Even a reselect or repeated clear advances the revision.
- `resolveSessionSelection` reads stored state and one fresh catalog. A complete
  observation preserves a present ID and replaces a missing or null ID with
  the first choice, or null if empty. Only a change writes: an empty catalog
  leaves an untouched Session at revision zero. An incomplete observation never
  writes. Present IDs remain usable; an omitted ID is unresolved. Failed reads
  or invalid observations are not empty catalogs.

Resolution returns the stored snapshot, completeness and choices ordered by
trimmed full name (record ID if blank) using case-sensitive `String.compareTo`,
then by ID. Choices contain only IDs and authored names. The selector calls
`resolveSessionSelection` on mount, on opening the choices and after acknowledged
Agent [record changes](../../../../docs/architecture/profiles-and-configuration/persistence.md#record-invalidation),
even while hidden. Deletion does not enumerate Sessions or rewrite their
selections. A mounted selector can reconcile its own Session before the next
Run. A rename alone does not advance the selection revision.

Run capture calls `resolveSessionSelectionWithDefinition` on the same backend
instance. This returns the definition from that observation without a second
catalog read. The dispatchers can overlap, so automatic resolutions for one
Session wait for each other to settle, including on failure. Each then reads
storage and the catalog afresh. Other Sessions, raw reads and explicit updates
do not join this queue. Neither resolution path provisions Agent definitions.

Both write paths [conditionally write](../../../../packages/project_storage/README.md#ensure-read-and-conditionally-write)
one row against the observed revision. Each acknowledged write advances it once;
clearing retains the row so a stale writer cannot treat it as untouched. The
catalog read and Project write are not one transaction: a definition can
change after observation. A known prewrite mismatch is `stale_revision`. After
transaction submission, a missing acknowledgement is `outcome_uncertain`, not
proof of rollback. Use `readSessionSelection` before another change; never
replay the write or use a potentially mutating resolution as a read. The
[selection tests](test/agent_selection_backend_test.dart) distinguish these
cases from corrupt rows and exhausted revisions, which fail without reset.

Durable Project backing survives backend replacement and Project reopen. Only an
explicitly volatile Project uses temporary backing for the live Project
lifetime; durable storage failure does not switch it to memory or temporary
storage. Core Project and Session restoration do not require this plugin. See
[plugin-owned persistence](../../../../docs/architecture/plugin-system/persistence.md#session-selections)
and the [hosted selection suite](../frontend/test/desktop/agent_selection_integration_test.dart)
for real transaction races, lost replies, replacement and reopen.

## Inference source

[`AgentInferenceContextBackend.captureRun`](lib/src/agent_inference_context_backend.dart)
implements `dev.adele.plugin.agent-configuration.instructions`, a required
Run-bound source while registered. It resolves selection even without a mounted
selector and needs no Environment grant. A partial catalog must contain the
selected Agent. An unresolved selection or unconfirmed write fails preparation;
a confirmed empty catalog or whitespace-only instructions contribute nothing.
The host retains the returned material; the backend keeps no Run cache.
See [Instructions during a Run](../../README.md#instructions-during-a-run)
for the effect of user changes, or the [capture tests](test/agent_inference_context_backend_test.dart)
for exact Markdown, empty results and failed lookups.
