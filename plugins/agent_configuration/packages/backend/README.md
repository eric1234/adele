# Agent Configuration backend

The [AOT entrypoint](bin/agent_configuration_backend.dart) serves the selector's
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
Reading or clearing needs no catalog; setting a non-null ID requires a fresh
observation containing that ID. The catalog check and Project write are not one
transaction: a definition can disappear after validation.

Updates compare the caller's observed revision and [conditionally write](../../../../packages/project_storage/README.md#ensure-read-and-conditionally-write) one row.
Every acknowledged update advances the revision, even a reselect or clear;
clearing retains the row so a stale writer cannot treat it as untouched. A
known prewrite mismatch is `stale_revision`. After transaction submission, a
missing acknowledgement is `outcome_uncertain`, not proof of rollback. Reread
authoritative state before another change; never replay the write. The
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
Run-bound source while registered. It uses the selection and catalog services,
not an Environment grant. The host retains the returned material; the backend
keeps no Run cache. See [Instructions during a Run](../../README.md#instructions-during-a-run)
for the effect of user changes, or the [capture tests](test/agent_inference_context_backend_test.dart)
for exact Markdown, empty results and failed lookups.
