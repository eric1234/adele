# Durable execution evidence

Role: Canonical architecture

Core retains what it observed during a Run, not a recipe for continuing it. An
execution checkpoint can exist before there is a [product Run record](../product-model.md#terminal-run-history).
Only the terminal record answers how the Run ended; only the execution evidence
answers which model, tool, and approval observations were retained. Neither is
the strategy's Session history.

## Observations and activity

The internal `RunJournal` orders events within one live Run. The application's
[activity projection](../../../app/lib/core/run_activity_projection.dart) turns
those events into immutable public `RunActivitySnapshot` values. The snapshot,
not the journal, is the storage boundary. Subscribing to or detaching from its
read-only source neither drives execution nor determines which facts commit.

Public activity distinguishes Run lifecycle, model invocations and completed
output items, proposals and their resolution or rejection, policy and approval,
tool progress and outcomes. Failure is data, not an exception object or stack.
Occurrence sequences retain their original Run-local identities, including gaps
where raw text deltas were omitted. Provider-native envelopes and terminal
metadata, where present, are opaque evidence. Retention alone never establishes
[historical item replay](inference.md#historical-item-replay). The [orchestration contract](../../../packages/orchestration/README.md#run-activity)
owns the public values. Tool-owned detail need not be present: for example, the
[Command transcript](../plugin-system/persistence.md#command-transcripts) owns
the full decoded output, not the generic tool progress or bounded result.

## Checkpoint and dispatch

For a durable Project, the host checkpoints at execution boundaries: start,
wait and resume; model start, completed items and observed settlement or failure;
and proposal, policy, approval, dispatch, progress and outcome observations.
An approval request and the transition to waiting checkpoint together. A raw
terminal wire item alone does not establish a valid model settlement or tool
outcome: the host records the collector's result. Neither UI rendering nor
shutdown is required to record a checkpoint.

An **acknowledged checkpoint** is a successful synchronous SQLite commit. The
execution owner (`dev.adele.execution`) shares the [per-Project database](../product-model/project-storage.md)
with product, but owns its own version-1 relational schema. Each Run's activity
root references its canonical Session, with a latest observed sequence and an
optional link to the same Run and Session in the terminal product table. It needs
no placeholder product row. Identities, relationships and ordered occurrences
are relational; JSON is for structured fields, not a serialized journal or
snapshot. The [private schema](../../../app/lib/core/execution_evidence_schema.dart)
owns exact tables and constraints; this pre-release baseline does not provide
migrations or transitional reads for obsolete development shapes.

Each transaction extends the committed observations: insert new occurrences,
record newly observed model settlement, and advance the root. The host validates
identity, ordering, unique sequences, lifecycle, payloads, and provenance (for
example, which model output supplied a proposal). A committed fact cannot be
replaced, truncated, reordered, or backfilled into an earlier gap. A crash can
lose observations that never committed, not expose half a checkpoint. Validation
allows an unfinished model, unresolved approval, or tool without an outcome; it
does not invent missing events to make a snapshot complete. See the [validator](../../../app/lib/core/execution_evidence.dart)
and [prefix and corruption tests](../../../app/test/core/execution_evidence_test.dart).

**Tool execution-start evidence must commit before the host calls the executable**,
even when `execute()` can produce a synchronous effect. A failed required
checkpoint prevents dispatch at that boundary. It latches the failure for the
Run: no further advancement, checkpoints, or terminal retention. The failure
surfaces, without a synthetic model failure, tool outcome, or terminal state.
A primary execution error takes precedence over a secondary recording error.
There is no retry or fallback to memory. Conversely, even a committed start
does not prove that an effect occurred or finished; a recorded approval alone
does not prove dispatch. Cancelling a stream cannot undo an external effect.

## Terminal Run retention

The [application Run wrapper](../../../app/lib/core/orchestration_host.dart)
checks the actual `AgentRun.state` when start or approval resume settles, not
whether the strategy returned normally. Close checks again after draining
detached host work, which can settle a deferred failure. Only `completed`,
`failed`, or `cancelled` qualifies; closing a waiting Run does not decide its
approval, cancel it, or mark it abandoned. At the accepted application-exit
cutoff an already-terminal Run gets its remaining retention attempt while
storage is open. Late callbacks cannot extend the committed evidence.

`retainTerminalRun` takes an explicit `RunRecord` **and** terminal snapshot.
Their Run ID, canonical Session and terminal state must agree. One transaction
reconciles any existing prefix, inserts the terminal product record and final
evidence, and seals the matching root. Lifecycle publishes both only after
commit. On transaction failure neither is published; an earlier committed
prefix survives unchanged. The wrapper marks the attempt *before* recording:
cleanup still runs but never retries or rewrites the live state. A sole storage
error reaches the caller; if advancement also threw, its error wins. The
[lifecycle tests](../../../app/test/core/durable_run_lifecycle_test.dart) cover
both error paths, pre-dispatch failure, exit and fresh-process restore. Explicitly
volatile Projects retain terminal data in memory only, even if a plugin has
requested temporary SQLite backing.

Only after publication can the host associate the exact terminal snapshot with
live replay provenance. The Run adapter must recognize the actual terminal
metadata of every invocation in the [selected exchange](historical-access.md#selecting-an-exchange)
and prove one common non-null provider replay scope throughout it. An excluded
suffix needs no provenance and contributes no native items. The
[association](../../../app/lib/core/model_provider_host.dart) holds the canonical
Session, registration identity, selected model and opaque scope, not a binding,
credentials or another copy of the outputs. It is neither activity nor a database
field. A fresh open restores evidence, **not** this association. See [ADR 0036](../../adr/0036-live-historical-item-replay.md).

**Host completion is not a Chat commit.** Installed Chat stages the assistant
answer, waits for the host's `completed` acknowledgement, then commits the entry
in its own transaction before making it canonical. That acknowledgement is a
live state transition, not acknowledgement of terminal Run storage. If the
Chat insert fails, the caller sees the error; a successful host seal still
records `completed` and its observed model output, not `failed` or a canonical
Chat answer. A previously committed initiating user-entry/Run association
remains valid. A lost write acknowledgement is not proof of rollback: read the
owner's retained state rather than retrying. See [ADR 0034](../../adr/0034-plugin-owned-relational-session-storage.md#plugin-state-and-failure-boundaries)
and the [durable Chat integration test](../../../plugins/chat_strategy/packages/frontend/test/desktop/durable_chat_session_integration_test.dart).

## Restore and publication

On a fresh open, [the database](../../../app/lib/core/project_database.dart)
loads the product graph and separately validates **all** sealed and unsealed
activity, including orphan rows. Every terminal product row needs exactly one
matching seal. An unsealed root needs a restored Session and no terminal product
row. A terminal-only query cannot skip corruption in unfinished evidence.
Bad evidence or an identity conflict fails the whole [publication](../product-model/project-storage.md#opening-and-publication)
without resetting storage or changing the live graph; it does not roll back the
earlier Project identity/source commit.

| What was retained | What a fresh open can report |
| --- | --- |
| A sealed activity root and matching terminal record | `terminal`, with the actual product outcome and its immutable activity. |
| An unsealed root with no terminal record | `interrupted`, with the last observed `created`, `running`, or `waiting` state unchanged. This is a historical classification, not a fourth terminal outcome. |
| No evidence for this Run | No recovery result. Absence does not establish that execution never started. |

The [lifecycle coordinator](../../../app/lib/core/product_lifecycle.dart) exposes
terminal activity separately from fresh-open recovery. A current-process checkpoint
is not interrupted history. Recovery needs no plugin tables, strategy, execution
provider, Environment materialization or new Run ID. It restores no active Session
claim, pending approval, continuation state, binding, token or workbench selection.
There is no automatic resume, replay, pruning or cross-Run chronology.

## Presentation history

Session activity presentation reads the host's retained activity directly, not
the [strategy projection](historical-access.md). The host validates the exact
Session and Run and can issue a fresh presentation-local, read-only handle.
`live`, `terminal`, and `interrupted` describe presentation status; an old
`waiting` observation neither occupies a Session nor enables an approval button.
Chat uses the initiating user entry to place activity without altering canonical
message order or promoting incomplete model text to an assistant answer. An
interrupted Run remains visible even if no model output was recorded.

[Activity Inspection](../plugin-system/presentation.md#activity-inspection)
uses original model/output occurrences, including unfinished ones. Interpreted
presentation receives safe native presentation data, not raw envelopes. Reading
or dismissing a card does not change the evidence or grant approval, replay or
navigation authority. See the [Session activity tests](../../../app/test/session_execution_activity_test.dart).
