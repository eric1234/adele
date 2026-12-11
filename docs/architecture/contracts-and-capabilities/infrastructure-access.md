# Generation-scoped infrastructure access

Role: Canonical architecture

A backend needs no active Run to use infrastructure. [`PluginBackendHost.startPlugin`](../../../packages/plugin_runtime/lib/src/backend_connection.dart)
calls `createInfrastructureServices` with the actual connection. Bootstrap
supplies one opaque `hostInfrastructureContext` for that generation;
[`bindInfrastructure`](../../../packages/plugin_backend_support/lib/adele_plugin_backend_support.dart)
addresses only host-installed services on its allowlist. Neither installation
nor readiness grants access. This is live authority, not durable configuration,
a Profile or an invocation token. It grants no execution, model, tool, approval,
filesystem or Environment-facet authority.

Backend activation rollback or retirement, stop, close and termination revoke the
grant before asynchronous cleanup. Pending calls settle without waiting for
service code. Late replies are rejected; a same-ID replacement needs a fresh
grant. Ending an operation or retiring only some registrations leaves the grant
intact. Closing a standalone activation ends its connection and revokes the grant.
See the [activation lifetime tests](../../../packages/plugin_runtime/test/extension_runtime_test.dart).

## Service-specific grants

[`AdeleRuntime`](../../../app/lib/core/adele_runtime.dart) supplies Project
storage and local-state lookup for each normal backend connection, without
dispatching by plugin ID. [Application bootstrap](../../../app/lib/core/application_plugin_bootstrap.dart)
installs the other services independently:

- [Capability consumption](capability-consumption.md#call-a-peer-from-a-prepared-backend): declared IDs and majors permit context-free unary calls to an exact peer registration. No general peer RPC or enclosing operation authority crosses the [consumer host](../../../app/lib/core/backend_capability_host.dart); see the [compiled consumer tests](../../../app/test/core/backend_capability_integration_test.dart).
- [Capability publication](publication-and-routing.md#publishing-and-retiring-provider-groups): normal bootstrap continues the right to advertise one's own providers, not to invoke peers. The [publication host](../../../app/lib/core/backend_capability_publication_host.dart) requires attachment to the exact successful activation, not a consumer declaration ([ownership tests](../../../app/test/core/backend_capability_publication_host_test.dart)).
- [Credential access](credential-access.md): the [credential host](../../../app/lib/core/backend_credential_host.dart) requires separately declared manual-read or managed slots on consumed record types. It checks captured installation, record and slot scope. A nonsecret observation cannot authorize a secret read; there is no vault enumeration ([authority tests](../../../app/test/core/backend_credential_host_test.dart)).

### Backend local-state location

[`BackendLocalStateService.getLocalStateRoot()`](../../../packages/plugin_backend_support/lib/backend_local_state.dart)
returns a path, not permission to write. Lookup takes no selectors and neither
inspects nor creates directories. The [host](../../../app/lib/core/backend_local_state_host.dart)
rechecks the grant at entry, then delegates to the [internal platform policy](../../../packages/platform_storage/lib/adele_platform_storage.dart).
Plugins do not import or duplicate that policy. [Lookup tests](../../../app/test/core/backend_local_state_host_test.dart)
cover lazy resolution and failures that disclose no paths or environment values.

### Backend configuration observation

[`AdeleConfigurationClient.currentRecords()`](../../../packages/plugin_backend_support/lib/adele_backend_configuration.dart)
is a selector-free unary read. It requires nonempty validated `consumesRecordTypes`
on the exact prepared installation and a live Settings reader. The [host](../../../app/lib/core/backend_configuration_host.dart)
checks access before and after the read. It returns bounded nonsecret records
and `isComplete`, or a fixed failure without host diagnostics. An unavailable
read is not an empty success; observation neither applies configuration nor
captures credentials. See [observation semantics](../profiles-and-configuration/records.md#live-record-observations)
and the [scope and late-result tests](../../../app/test/core/backend_configuration_host_test.dart).

<a id="session-scoped-relational-storage"></a>

## Project relational storage

[`ProjectStorageService`](../../../packages/project_storage/lib/adele_project_storage.dart)
is generated infrastructure, not a selectable Capability or Run service. The
[host](../../../app/lib/core/project_storage_host.dart) binds schema ownership to
`PluginId(connection.pluginId)`. Callers cannot supply an owner, Project override,
database path or SQLite handle. [Plugin persistence](../plugin-system/persistence.md)
owns state semantics; [Project storage](../product-model/project-storage.md) owns backing.

**Admission.** A canonical, published Session or Environment selects its Task's
open Project database. Neither route resolves a strategy or provider. Environment
addressing needs no Session, never substitutes the Task's primary Environment,
and does not restore or materialize one. Unknown or provisional identities fail.
Transport can queue a call, so storage rechecks `validateInfrastructureContext`
at service entry and the [lifecycle](../../../app/lib/core/product_lifecycle.dart)
checks the live graph before synchronous SQLite work. Admitted work finishes
before disposal; work still queued at revocation or lifecycle close fails. No
grant stays live to drain storage during shutdown.

**Backing.** Each schema, query or mutation call requires an explicit mode.
`durable` rejects volatile Projects. `durableOrTemporary` uses durable backing
where it exists; only an explicitly volatile Project gets a host-owned temporary
on-disk SQLite database. It retains identities and plugin rows across backend
replacement in the live Project; orderly close removes it. It does not make the
Project reopenable or promise crash recovery. `isDurableSession` is false only for a published
Session in an explicitly volatile Project, even after temporary storage is in
use. It classifies backing, not database health. Missing identities and a closed
lifecycle fail; storage errors never trigger a reset or fallback to memory or temporary backing.

**Transactions and results.** The private [Project database](../../../app/lib/core/project_database.dart)
enforces the same rules for both selectors:

- Schema version is the migration list length. The host checks **all** statements for [the `CREATE TABLE` syntax supported by `ensurePluginSchema`](../../../app/lib/core/project_database.dart) before executing any. Pending migrations and owner-version updates commit together; invalid or newer versions fail rather than downgrade.
- A query is one read-only `SELECT` with named parameters and unique column names. Parameters and immutable row maps admit only strings, integers and null. More than 1,000 rows or 1 MiB of encoded row data fails the response rather than truncating it. This bounds a response, not a Session's history.
- Named-parameter `INSERT`, `UPDATE` or `DELETE` statements commit as one host-owned transaction. An unsupported statement, SQL error or non-null `expectedRows` mismatch rolls back the batch. Success follows commit; a lost reply is not proof of rollback. Reconcile retained state rather than automatically replaying. There is no transaction spanning plugin writes, Run completion and external effects.

**The address selects a database, not permitted rows.** Plugins must scope SQL
to the intended records and respect other owners' tables; foreign keys to core
identities are allowed. Statement checks protect transaction and connection
integrity, not other owners' data against hostile SQL. There is no table-prefix enforcement, row isolation,
SQL parser sandbox or OS sandbox for native code. See the [contract tests](../../../packages/project_storage/test/project_storage_test.dart)
and the [host tests for both routes, rollback, limits and revocation](../../../app/test/core/project_storage_host_test.dart).

An [Environment establishment plan](../product-model/environment-lifecycle.md#prepared-establishment-state)
is data, not storage access through a provisional ID. The host checks the
registration and backend captured before establishment again at commit admission;
same-ID replacement cannot revive the plan. After separate schema preparation,
bounded inserts commit with the Task and primary Environment before publication.
A later storage request cannot join that transaction ([establishment tests](../../../app/test/core/environment_initial_state_lifecycle_test.dart)).
