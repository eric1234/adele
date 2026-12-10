# Environment lifecycle

Role: Canonical architecture

A published [Environment](../product-model.md#environment) records a Task, role,
provider identity and immutable provider-state snapshot. Core validates the
snapshot as structured data, not the provider-specific meaning of its fields.
The record answers *which context belongs to this Task*. It is not evidence
that the provider is available, a checkout exists or a caller may execute there.

## Task establishment

[Core Task lifecycle](../../../app/lib/core/product_lifecycle.dart), not Task
Browser, captures one Environment provider and allocates provisional Task and
primary Environment IDs. An explicit provider ID selects only that provider;
when omitted the current [registry selection rule](../contracts-and-capabilities/provider-routing.md#selecting-a-provider)
chooses the initial binding. Neither path permits fallback after capture.
The provider establishes resources and returns data;
it cannot publish either identity. After establishment, core rechecks that the
lifecycle is open, the Project is canonical, the IDs remain free and the
provider and result match the captured registration. A registration or captured
backend generation retired before commit cannot be replaced, even under the
same ID.

Core publishes the Task and finalized primary Environment together and only
then retains the live materialization. If the Project has a database, both
records commit before publication. A provisional Environment is never stored.
Preparation, validation or SQL failure publishes neither record; later retirement
does not undo successful publication. A provider may already have created a
worktree or bound a resource. There is no generic release/destruction contract:
database rollback is not rollback of provider effects. See the [durable Task
and Environment lifecycle tests](../../../app/test/core/durable_task_environment_lifecycle_test.dart).

### Prepared establishment state

A provider that needs initial rows to exist **with** the new identities can
return an immutable `EnvironmentInitialState`: an optional table-definition
baseline and bounded inserts with named scalar parameters and required affected
row counts. This is establishment-only data, not a callback, schema-owner
claim, storage grant or later Task-created event. The host derives the owner
from the exact registration's backend **before** calling the provider; a label
in a descriptor or result is not provenance.

The host prepares schema in a separate transaction (definitions only, no
data-producing `CREATE TABLE AS SELECT`), then revalidates the captured owner
and binding. `ProjectDatabase.insertTaskWithPrimaryEnvironment` commits both
core records and all required plugin inserts in one transaction. A failure may
leave unused schema but not partial semantic rows. Without a plan, establishing
a volatile Task needs no database; with a plan it uses [the Project's temporary
backing](project-storage.md#storage-scope-and-limits), never a storage-error
fallback. Ordinary Environment-addressed plugin writes are available only
after publication and cannot join this transaction.

For example, Git retains its original comparison commit and expected branch as
Git-owned rows, not operational state that restore should recreate. See the
[`EnvironmentInitialState` bounds](../../../packages/environment/lib/adele_environment.dart),
[admission and rollback tests](../../../app/test/core/environment_initial_state_lifecycle_test.dart)
and [Git's placement and retained state](../../../plugins/git/README.md#placement-and-retained-state).

## Provider state and restoration

Project reopen loads the semantic record **without materializing it**. When a
caller explicitly needs a live Environment, `EnvironmentRuntime.materialize`
can reuse a valid materialization or restore through a fresh binding to the
**recorded** provider ID. Another available provider is not a substitute.
Missing support leaves the record intact. Restore cannot return or replay an
initialization plan. The [Git restore rules](../../../plugins/git/README.md#restoration-and-moves)
are an example of provider policy, not generic Project opening behavior.

Restore may refresh only the provider snapshot, preserving Environment and Task
IDs, role and provider ID. Core commits the refresh to any durable or existing
temporary backing before replacing the live snapshot. **Retention precedes the
final readiness check**: if that exact binding is now stale, the caller does not
get usable access, but the committed snapshot is not rolled back. Conversely,
a failed write leaves the previous snapshot and publishes no new materialization.
The provider may already have bound live resources, so retrying in that same
generation need not work. The [restore and refresh-failure cases](../../../app/test/core/durable_task_environment_lifecycle_test.dart)
distinguish the two outcomes.

## Live access

For Session work the host captures the [canonical Session/Environment
association](../product-model.md#session-and-environment-authority) before
provider work. `CapturedSessionEnvironment` checks Session, Task, Project and
Environment membership. An authorized facet comes from that Environment's exact
materialization. Transported IDs, provider eligibility and storage grants do not
authorize Environment I/O. A retained binding or facet does not migrate to another
generation. [Operation-scoped host calls](../contracts-and-capabilities/operation-authority.md)
define how the host grants just the service needed, not an OS sandbox.

### Process and shell execution

| Form | What it means in the selected Environment |
| --- | --- |
| Buffered binary process | One bounded, noninteractive invocation with literal arguments and binary input. A complete result includes separate stdout and stderr and an actual exit code; timeout or incomplete I/O fails. [Buffered-process admission](../contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment) grants the callable one service, not the pane a generic process API. |
| Foreground direct process | Execute a program and literal argument vector, without an implicit shell. Output observations stream before explicit process completion; stream close alone is not an exit status or proof of complete output. |
| Noninteractive shell command | The selected provider describes an optional interpreter profile for that Environment. Description is not permission to execute. The tool retains the profile; execution requires the expected profile still to match. No alternate interpreter or host-local shell is substituted. This does not create a terminal. |

These operations do not imply each other or follow from read access. For exact
I/O, failure and cleanup contracts see the [Environment package](../../../packages/environment/README.md);
for actual process supervision see the [stock Git provider](../../../plugins/git/README.md#filesystem-and-processes).

### Interactive terminal resources

A terminal is a non-durable resource of one Environment and provider generation.
Explicit host-authorized creation may materialize that Environment; it creates
no Session or Run and borrows no tool token. The current [shared Console](../plugin-system/presentation.md#shared-console)
gets the Environment from the presented Session's association, never a primary
fallback. Browsing, opening the Session or checking eligibility starts nothing.

The [native terminal owner](../../../app/lib/terminal/environment_terminal_owner.dart)
retains the materialization, output subscription and emulator. Hiding a view
revokes its interaction, not the resource: output and emulator replies may
continue, and Sessions sharing the Environment can see the same terminal.
Closing or retiring the captured binding fences input and replies. A retained
screen, disconnect or cleanup timeout is not evidence of successful process
termination. There is no arbitrary reattachment, migration to a replacement
or restart recovery of terminals or their transcripts. The [terminal contract](../../../packages/environment/README.md#interactive-terminals)
owns stream and handle semantics; see the [terminal owner tests](../../../app/test/environment_terminal_owner_test.dart)
for the distinction between view lifetime and resource lifetime.
