# Project storage

Role: Canonical architecture

A [Project](../product-model.md#project) provider describes placement; the
host opens and confines the database; each schema owner defines the meaning of
its rows. These are separate decisions. A plugin that selects a Project does
not allocate its identity, and a plugin that stores state need not know a path.

## Provider-selected backing and confinement

The [backing descriptor](../../../packages/core_extensions/lib/project_provider.dart)
must identify the selected source unchanged and a source-relative database
file. The [Local Directory provider](../../../plugins/local_directory_project/packages/backend/lib/local_directory_project_backend.dart)
chooses `.adele/data.db`; that is not a core convention. Headless opening
requires the exact Project provider from this lifecycle, not a picker. UI
opening also captures the selector and its [same-installation backend](../plugin-system/presentation.md#project-selector-ownership).
The host checks both before and after picking and again after asynchronous
provider preparation. Cancellation creates nothing. Failure or retirement
cannot select a replacement inside the operation.

[`ProjectDatabase`](../../../app/lib/core/project_database.dart) independently
requires an existing absolute local `file:` directory supported on this host:
no network authority, query or fragment. It resolves the selected root, then
validates a relative forward-slash file path beneath it. Traversal, URI or
absolute syntax, unsafe components, links in backing parents and links at the
database or SQLite sidecars are rejected. The host creates missing backing
parents only along the confined path. This is **preflight confinement**, not protection
against hostile concurrent filesystem replacement. The descriptor grants no
ambient filesystem access or SQLite handle. See the [path and sidecar cases](../../../app/test/core/project_database_test.dart).

## Opening and publication

Opening is not one transaction. After final selection validation, the following
work is synchronous so a generation change cannot interleave with publication:

1. **Prepare storage.** The host retains one connection per open Project and
   uses explicit SQL. `MigrationCoordinator` applies each owner's pending
   migrations and version changes transactionally, leaving other owners' tables
   and metadata alone. Product's version 1 is the current pre-release baseline,
   not an upgrade path from development schemas. Malformed or unsupported core
   storage must fail, never reset, downgrade or switch to volatile storage.
2. **Commit identity and source.** An empty Project table receives a new ID;
   an existing Project keeps its ID without consulting the allocator. Moving
   the source with its database refreshes the stored URI. The old URI must be
   valid local-source data but need not exist on this host. Reopening the same
   backing and source in one lifecycle returns the published Project; a
   conflicting open location for that ID fails rather than retargeting live work.
   See the [identity, move and close tests](../../../app/test/core/durable_project_lifecycle_test.dart).
3. **Validate before publishing.** For a fresh open, `loadProductGraph` parses
   only the product graph. Every Task must belong to the Project and have one
   finalized primary Environment. Every Environment and Session must belong to
   a restored Task, each Session must have exactly one same-Task Environment
   association, and each terminal Run record must have a restored Session.
   `loadExecutionRestoreSet` separately reads sealed and unsealed activity and
   validates it against the product records. Unsealed activity needs a Session,
   not a fictitious terminal record. The [lifecycle coordinator and live store](../../../app/lib/core/product_lifecycle.dart)
   check values, relationships, duplicates and conflicts with published IDs
   before publishing *either* restore set. The store owns the product graph;
   lifecycle retains the [restored execution evidence](../execution-model/evidence.md#restore-and-publication) separately.

If any restore check fails, **nothing from the new graph becomes live** and the
existing graph is unchanged. That is not a rollback of the earlier identity or
source commit, a separately committed schema, or created directories. Conversely,
retirement after successful publication does not invalidate the Project. See the
[corrupt and conflicting graph cases](../../../app/test/core/durable_session_lifecycle_test.dart).

Opening reads the graph without allocating replacement IDs, resolving stored
strategies, initializing plugin state or asking Environment providers to restore.
It does not select a Task, repair a checkout or resume a Run. Product lifecycle
close stops admission, rejects late publication and drains accepted Project
opens before closing the databases. [Runtime close](../../../app/lib/core/adele_runtime.dart)
starts backend teardown without waiting for those opens and waits for both cleanups.
This does not force a picker closed or promise bounded cancellation.

## Storage scope and limits

Product tables retain semantic identities, relationships, opaque provider-state
snapshots and terminal outcomes, not live bindings or tokens. Execution evidence,
[presentation preferences](../profiles-and-configuration/presentation-state.md#session-presentation-preferences)
and [plugin state](../plugin-system/persistence.md) have separate schema owners
even on the same connection. The [database source](../../../app/lib/core/project_database.dart)
is the reference for tables and constraints, not a public plugin API.

A published Session or Environment addresses its Task's Project backing. An
Environment needs no Session; a provisional Environment cannot select storage.
Addressing the database neither materializes the Environment nor grants access
to files or processes. [Project relational storage](../contracts-and-capabilities/infrastructure-access.md#project-relational-storage)
defines generation-scoped grants, statement limits and why selecting a database
is not row-level isolation.

`createProject` is explicitly volatile, even for a local directory URI. It has
no relational backing by default. Only for such a Project, `durableOrTemporary`
can lazily create one host-private on-disk database unrelated to the source
path. It mirrors published Project, Task, Environment, Session and association
rows, including Tasks with no Sessions, so plugin foreign keys work. Later
changes to those records commit there before live publication. A [required
establishment plan](environment-lifecycle.md#prepared-establishment-state) can
select this same backing before the new Task publishes.

Temporary backing follows the live Project across backend replacements, not
their grants: a replacement needs fresh access. It does not change
`isDurableSession`, make the Project reopenable, or retain terminal Run records
or public activity on disk. Orderly close removes the temporary directory and
sidecars; crash cleanup is not promised. For a durable Project **both access
modes use its durable backing**. Creation, SQL or cleanup errors remain errors,
never signals to select another database or memory. See the [storage-host tests](../../../app/test/core/project_storage_host_test.dart).

[ADR 0033](../../adr/0033-durable-project-storage-and-provider-backing.md)
records the backing decision; [ADR 0034](../../adr/0034-plugin-owned-relational-session-storage.md)
extends it to Session associations and independently owned relational state.
