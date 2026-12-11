# ADELE Project Storage

`adele_project_storage` is the public, pure-Dart contract for storing a plugin's
relational state in a Project database. The plugin owns its schema and what its
rows mean; the host owns the connection, transactions and backing. This is not a
selectable Capability, a Run service, a filesystem API or a SQLite handle.

## Service

Bind [`ProjectStorageService`](lib/adele_project_storage.dart) through the
backend generation's infrastructure context, as in the [Agent Configuration
backend entrypoint](../../plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart).
The [host](../../app/lib/core/project_storage_host.dart) derives the owner from
that connection's plugin ID, not the request. A retired generation loses access;
its replacement needs a fresh binding.

Use a **published Session or Environment** to select its Task's open Project
database. The two routes reach the same database for the same Project. An
Environment needs no Session or materialization, but a provisional ID is not an
address. **Selecting a database does not scope the rows in a query.** Include
the intended identity in your SQL, operate on your own tables, and do not
redefine or mutate another owner's state. Foreign keys to core identities are
supported. For state that must commit *with* creation of a Task and its primary
Environment, use an [establishment plan](../../docs/architecture/product-model/environment-lifecycle.md#prepared-establishment-state),
not a later storage call.

Choose a backing policy on every schema, query and transaction call:

- Use `ProjectStorageAccessMode.durable` for work that must survive reopen.
- Use `durableOrTemporary` only when live-Project retention is sufficient. An
  explicitly volatile Project can then get host-private, on-disk temporary
  storage shared across backend replacements. A durable Project still uses its
  durable database. Failure never permits switching to temporary backing or
  memory. `isDurableSession` returns `false` for a published Session in a
  volatile Project, not for a failed lookup. It is not a storage health check.

### Ensure, read and conditionally write

[`AgentSelectionBackend`](../../plugins/agent_configuration/packages/backend/lib/src/agent_selection_backend.dart)
is a worked example. To implement the same pattern for a plugin-owned record:

1. Call `ensureSchemaForSession(sessionId, migrations, mode)` with the owner's
   ordered migration scripts. Each list entry advances that owner's version by
   one. The host checks the supported `CREATE TABLE` forms before applying
   pending migrations. A rejected script or SQL error must not partially install
   either tables or version metadata.
2. Use `queryForSession` with a read-only `SELECT`, for example
   `WHERE session_id = :session` with `{':session': sessionId}`. The prefix is
   part of the parameter name. Read `RelationalRow.values` and validate its
   meaning for your schema. No matching rows is different from a failed read.
   Use distinct column names and page large results: exceeding the row or byte
   limit fails the response rather than truncating it.
3. Submit the related changes as one bounded batch with `transactionForSession`.
   For an edit, include the observed revision in the `UPDATE` predicate, advance
   the revision, and set `RelationalStatement.expectedRows` to `1`. A stale
   revision then matches no row and the **whole batch** rolls back. Use `null`
   only if the number of affected rows is immaterial. An unsupported statement
   or SQL error also rolls back the batch.

Use `queryForEnvironment` and its schema and transaction counterparts with an
Environment ID instead; the SQL and backing rules are the same. See
[`GitTaskAnchorStore.enrollForEnvironment`](../../plugins/git/packages/backend/lib/src/git_task_anchor_store.dart)
for a conditional insert that needs no Session.

A commit can succeed before the caller loses its acknowledgement. Reconcile
against retained state; do not assume rollback or automatically repeat the
write. No transaction spans plugin state, host Run completion and external
effects. See [plugin-owned state](../../docs/architecture/plugin-system/persistence.md#access-and-lifetime)
and [Project backing](../../docs/architecture/product-model/project-storage.md#storage-scope-and-limits)
for the ownership and lifetime rules.

## Validation

- [Public declarations](lib/adele_project_storage.dart) and [contract tests](test/project_storage_test.dart): parameter and row values, response limits, generated transport and selectors. The maintained target is `dart tools/adele.dart test --target adele_project_storage`.
- [`ProjectDatabase`](../../app/lib/core/project_database.dart): `ensurePluginSchema`, `queryPluginRows` and `executePluginTransaction` define the exact SQL restrictions. The [host tests](../../app/test/core/project_storage_host_test.dart) exercise both address forms, rejected SQL, atomic rollback, result limits and revocation.
- [Compiled infrastructure](../../app/test/core/backend_capability_integration_test.dart) and [hosted Chat persistence](../../plugins/chat_strategy/packages/frontend/test/desktop/durable_chat_session_integration_test.dart) exercise real backend access and retained state. For Environment establishment and Project move/reopen, use the [test ownership map](../../docs/development/testing/ownership.md#choose-the-owner).
