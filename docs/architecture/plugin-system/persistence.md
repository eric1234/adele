# Plugin-owned state and persistence

Role: Canonical architecture

Sharing a Project database does not make a plugin's data part of the product
model. Core owns Session identity, Task membership, the permanent strategy ID
and the Environment association. The strategy owns its history and state; other
plugins can retain state for the same Session without implementing that strategy.
Each plugin owns its schema, migrations, validation and interpretation.
Deactivation leaves its tables and version metadata intact. Reopen still needs
the Project provider, but restoring the graph neither resolves its stored
strategies nor initializes their tables.

[Project storage](../product-model/project-storage.md) owns backing and graph
publication; [configuration persistence](../profiles-and-configuration/persistence.md)
owns global settings and definitions. Credentials, live execution grants and
window layout do not become plugin Session data because a plugin uses them.
[ADR 0033](../../adr/0033-durable-project-storage-and-provider-backing.md) and
[0034](../../adr/0034-plugin-owned-relational-session-storage.md) explain the
choice of host-owned SQLite and plugin-owned relational state.

## Access and lifetime

[`ProjectStorageService`](../../../packages/project_storage/lib/adele_project_storage.dart)
is backend infrastructure, not a selectable Capability or a Run service. A
published Session or Environment selects its Task's open Project. Both routes
use the host's single connection for that Project. Neither requires strategy
resolution or Environment materialization; the Environment route needs no
Session. The caller supplies neither an owner nor a database path or handle.
[`ProjectStorageHost`](../../../app/lib/core/project_storage_host.dart) derives
schema ownership from the actual backend connection and rechecks its
[generation grant](../contracts-and-capabilities/infrastructure-access.md#project-relational-storage)
at service entry. Backend retirement rejects calls that have not entered;
a replacement needs fresh access. Storage confers no file, process, model,
tool or approval authority.

**The address selects a database, not a set of permitted rows.** Plugins must
scope their queries and mutations to the intended records and must not redefine
or mutate another owner's state. They may reference core identities. The host
coordinates schema versions, restricts statement classes, bounds query results
and owns transactions. Those checks protect the connection, not individual
owners against hostile SQL: the host does not enforce table prefixes or row
isolation.
The trusted development-only [Session Evaluator](../../../plugins/session_evaluator/README.md#ownership)
deliberately reads selected internal schemas, including Chat and Command Tools,
without initializing or migrating them. That diagnostic dependency does not
make private tables a public integration contract.

Durable backing survives Project reopen. For an **explicitly volatile** Project,
`durableOrTemporary` opts into host-owned temporary storage for that live Project
lifetime, including across backend replacements. It cannot make the Project
reopenable. Only an explicit `isDurableSession` false result identifies a
volatile Session; missing, closed, corrupt or unsupported storage is not a
reason to reset state or switch backing. An atomic batch can commit before its
reply is lost. Reconcile against authoritative state rather than assuming
rollback or automatically replaying the mutation. There is no transaction
spanning plugin writes, Run completion and external effects. See the
[service guide](../../../packages/project_storage/README.md#ensure-read-and-conditionally-write) for
conditional writes and the [host tests](../../../app/test/core/project_storage_host_test.dart)
for backing selection, rollback and revocation.

## Participation

The following participants use the same infrastructure. What must commit
together depends on the operation.

### Environment establishment

An unpublished Environment cannot address storage. A provider that requires
initial rows can instead return a bounded insert plan during establishment.
The host validates the exact captured provider/backend, prepares its schema
separately, and commits the inserts **with** the Task and primary Environment
before publishing either. An unused schema or external provider effects may
remain after failure, not partially published records. Restore does not replay
the plan. This is a [creation contract](../product-model/environment-lifecycle.md#prepared-establishment-state),
not an initialization hook. Git uses it for the original comparison commit and
original branch. Its [anchor reader](../../../plugins/git/packages/backend/lib/src/git_task_anchor_store.dart)
checks the stored association against the invocation's Environment. Worktree
restore uses operational provider state; it does not recreate a missing baseline.

### Session selections

[Agent Configuration](../../../plugins/agent_configuration/packages/backend/lib/src/agent_selection_backend.dart)
and [Model Configuration](../../../plugins/model_configuration/packages/backend/lib/src/model_preset_selection_backend.dart)
each store a revision and the selected global record ID, not the definition, a
strategy change or a live binding. Both support temporary backing. Clearing
advances the revision so an old writer cannot mistake a cleared choice for an
untouched Session. The delete operation itself does not enumerate or update
Sessions.
Raw reads never change the selection, even for a deleted ID. Both backends
support lazy resolution: only a complete catalog can replace a null or deleted
choice with the first configured record, or clear a deleted final choice.
Resolution is not a Session creation hook and does not create definitions.

Both selectors resolve on mount and when opening choices. The mounted Agent
selector also resolves through its selection service after acknowledged Agent
[record changes](../profiles-and-configuration/persistence.md#record-invalidation),
even when a confirmed empty catalog hides the control. These signals do not
observe selection storage. Model Preset still uses manual Refresh for Settings
changes.

New Run preparation resolves independently, even without mounted selectors.
Within each plugin, the selector and Run contributor share per-Session sequencing
for resolution, not cached observations. An uncertain write requires a raw read
for reconciliation, not another potentially mutating resolution.
A separate configuration grant supplies each plugin's definitions. At Run
preparation, Agent Configuration resolves instructions
and Model Configuration supplies a
[model preference](../profiles-and-configuration/configured-instances.md#model-presets); neither a
selector's visibility nor a later edit changes an already captured Run.

### Review handoff

Diff owns the bounded pending collection, edit versions and immutable anchors.
An anchor records the original Environment, comparison, path, side, range and
displayed source context; it is neither a current file read nor a Git approval
revision. Editing a comment cannot move the anchor or approve a change; Git's
index remains authoritative for staging. Pending edits support temporary
backing; **submission requires durable storage**.
[`ReviewDraftServiceImpl.prepareReview`](../../../plugins/diff_viewer/packages/backend/lib/diff_viewer_backend.dart)
freezes the complete saved collection at its revision under one submission ID.

Diff owns delivery and scheduling attempts. The Session's compatible strategy
owns the accepted occurrence and receipt. Chat atomically retains a user entry,
its counter and the structured submission without consuming the draft. An exact
repeat yields the same receipt; changed content under that ID conflicts. Only a
confirmed matching receipt clears the original pending comments. Scheduling is
separate: a lost reply is not permission to start a second Run. Inspection reads
the accepted originals, not current files or text parsed from the model-facing
message. The [acceptance contract](../execution-model/feedback.md)
and [cross-plugin reopen test](../../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart)
cover reconciliation without replay.

### Command transcripts

The Environment provider executes the process. [`CommandTranscriptStore`](../../../plugins/command_tools/lib/src/command_transcripts.dart)
owns its decoded stdout/stderr history and completeness, keyed to the Session,
Run and host-issued tool invocation before terminal Run history exists. It
commits chunks with their positions and seals capture before tool success. The
bounded model result and generic Run activity are not the full transcript.
Durable or temporary Project backing lets a compatible backend read history
without the old process grant. An abandoned capture is interrupted or
unconfirmed history, not a recoverable process; disabling the plugin installs
no native reader.

### Chat history

[`ChatSessionStore`](../../../plugins/chat_strategy/packages/backend/lib/chat_strategy_backend.dart)
loads and validates canonical state on first access. Defaults apply only when
state is absent. The durable source is SQL, not a generation's cache. For an
explicitly volatile Session, ordinary Chat state stays in memory; structured
feedback has no volatile substitute. Instructions and the exact draft belong
to the Session; the host's [Run invocation limit](../profiles-and-configuration/settings.md#run-invocation-limit)
does not. Draft submission commits one user entry, advances its counter and
clears the draft together, before publishing to the cache; it does not start a Run.

Chat associates a newly materialized Run only when the final history entry is
an unassociated user entry, before a terminal record exists. The Run ID is
not a foreign key to [terminal history](../execution-model/evidence.md#terminal-run-retention),
evidence of completion, or authority to resume execution. Assistant history
stays staged until the host acknowledges `completed`; Chat
then commits before merging it into canonical history. If that write fails,
the host's completed Run remains completed without a confirmed Chat append.
The [Chat backend](../../../plugins/chat_strategy/packages/backend/README.md#sequencing-and-lifecycle)
owns these settlement rules, not a distributed commit or replay protocol.
