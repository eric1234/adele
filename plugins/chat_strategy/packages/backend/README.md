# Chat Backend

Chat owns the conversation and decides what to ask the model next. The host
owns the product Session, Run lifecycle, execution evidence and authority to
invoke models or tools. No Chat pane is required. The [installed entrypoint](bin/chat_strategy_backend.dart)
advertises a strategy with feedback support; its [Session and Inspection services](../contract/README.md)
are callable on that same backend, not discoverable Capabilities.

## Canonical state

For missing or repeated messages, first check which history you are reading:

| What you see | Where to look |
| --- | --- |
| Accepted user input or a final assistant answer/refusal | [`ChatSessionStore`](lib/chat_strategy_backend.dart). These are canonical occurrences with stable Session-local IDs, order and exact text. Two equal messages can be different occurrences. |
| Editable text or Session instructions | Saving the [Draft Request](#draft-request) or configuring instructions changes Session state without adding a message. |
| A Run ID on a user entry | [Materialization](#sequencing-and-lifecycle) associates at most one user occurrence with a Run. This is not a live handle, proof of dispatch or a promise of [terminal evidence](../../../../docs/architecture/execution-model/evidence.md#terminal-run-retention). |
| A tool result, approval or intermediate assistant text | [Historical projection](#historical-execution-projection) uses earlier host evidence; the current Run has private model/tool replay. Neither appends these observations to the conversation. For activity shown in the pane, see the [frontend timeline](../frontend/README.md#activity-timeline). |

On first access to a durable Session, Chat loads its own relational schema in
the **Session's Project** using the host's Project Storage service. Defaults
initialize absent state, not unreadable state. Corruption, an oversized row or
failed storage access is an error, not a reason to publish a partial prefix,
reset history or switch backing. For an explicitly volatile Session, Chat keeps
ordinary state **in memory**, not in the temporary relational backing other plugins
may use. Replacing the backend reloads durable data, not live claims, actionable
approvals or continuation state. For schema, hydration, stale-write checks and
encoded row bounds, see `ChatSessionStore` and the [durable state tests](test/chat_durable_state_test.dart);
for host backing and ownership, see [plugin persistence](../../../../docs/architecture/plugin-system/persistence.md#access-and-lifetime).

## Draft Request

The draft is one exact string, not a message or model input. It can be empty or
whitespace-only while editing. `submitDraftRequest` rejects blank text; otherwise
it commits **one user entry, the advanced counter and the cleared draft** together
before publishing or acknowledging the accepted entry. Nonblank text is not
trimmed. `appendUserMessage` accepts a message directly and `configureSession`
replaces only the instructions; neither consumes the draft. Submission does not
start a Run. For a failed draft save, see [composer recovery](../frontend/README.md#send-and-recovery).
If scheduling fails after acceptance, retry scheduling the accepted occurrence,
not submitting the text.

## Sequencing and lifecycle

A canonical write claims its Session through storage settlement. An execution
holds the same claim from materialization through advancement, approval waits,
terminal acknowledgement and final commit or discard. Another write or materialization
cannot enter; snapshots still show the last published state and other Sessions
can advance. Ordinary materialization associates the new Run only if the history
tail is an unassociated **user** entry. Failure to persist the association fails
materialization rather than proceeding with a speculative link.

For the next model request, [`_ChatExecution`](lib/chat_strategy_backend.dart)
combines the [frozen history prefix](#historical-execution-projection) with the
current Run's ordered model output and correlated tool results. It preserves
text, proposals and opaque provider-native items in their returned order for
continuation. For a completed turn with proposals, Chat submits them **one at a
time against that turn's exact tool snapshot**. An approval wait retains the
remaining batch. On resume, Chat passes the supplied resolution to the host,
appends the returned outcome and drains the remainder before invoking the model
again. Approval of one proposal does not authorize the next. The public
[advance and resume API](../../../../packages/orchestration/README.md#advance-wait-resume-release) defines the host calls; Chat owns this order.

A completed turn without proposals, or a refusal, needs nonblank assistant text;
Chat joins the text items in output order. A refusal never processes proposals.
Incomplete settlement fails with `ModelInvocationIncomplete`; model failure keeps
its original error. Neither produces a substitute answer. On the installed path,
`ChatRemoteOrchestrationBackend` stages the candidate final entry. It publishes
that entry **only after** the host acknowledges completion **and** Chat's own
write succeeds. A rejected acknowledgement discards the candidate. A failed Chat
write after host completion propagates the failure; it neither rolls back the Run
nor fabricates a canonical assistant entry. See the [remote settlement tests](test/chat_remote_backend_test.dart).

## Invocation budget and tool narration

**Maximum Model Invocations per Run** is a Chat-owned [startup setting](../../settings.schema.json)
(default **40**, minimum **1**, no declared maximum), not a core limit or Session
field. The installed backend requires the resolved value. Each Run captures it at
materialization, including across approval waits. **Restart ADELE** after saving
a change in [Global Settings](../../../../docs/architecture/profiles-and-configuration/settings.md#chat-invocation-budget);
starting another Run on the same startup snapshot does not apply it. The final
slot can return an answer or refusal. If it returns a completed turn with
proposals, Chat fails with `ModelInvocationLimitExceeded` **before the first
proposal**: there would be no slot to follow up on the tool results.

At materialization Chat prepends [`chatToolNarrationGuidance`](lib/chat_strategy_backend.dart):

> When proposing one or more related tool operations, include one brief user-facing statement describing their shared purpose. Prefer one concise summary for the related batch rather than narrating each operation individually. Explicit user instructions take precedence over this guidance.

Nonempty Session instructions follow after a blank line, unchanged. Empty
instructions still receive the guidance. Every continuation uses the same
composed instructions; independent [inference sources](../../../../docs/architecture/execution-model/inference.md#inference-preparation)
do not rewrite Chat's input. This is guidance for the model, not enforced or
synthesized narration. Neither the guidance nor a model's tool-batch narration
adds a canonical entry. See the [budget and narration tests](test/chat_strategy_plugin_test.dart).

## Historical execution projection

After host start and before the first inference, Chat reads [historical Run evidence](../../../../docs/architecture/execution-model/historical-access.md)
for each associated earlier user entry, skipping the current Run. **Canonical
entry order**, not Run-ID order, supplies chronology: each such user message is
followed immediately by one labeled *assistant observation* in the model input.
The original entries keep their content and order. Chat freezes this prefix for
the Run, including approval continuations; only current-Run replay grows. Reads
do not consume model slots. For stale or repeated input, compare
[`_captureChatHistory`](lib/src/historical_projection.dart) with the [projection tests](test/chat_historical_projection_test.dart),
which inspect the actual strategy input, not the rendered timeline.

**What an observation establishes.** It records ordered semantic facts and their
correlations, not instructions, current Environment state or authorization.
A proposal, approval, execution start and observed outcome are separate facts.
A model start without a recorded terminal does not establish settlement; a missing
approval resolution or tool outcome does not establish whether effects occurred. Interrupted
history reports the last observed state, not a terminal status or live actionable
approval. Historical model-visible tool results are not full private transcripts.
Chat does not reuse earlier native envelopes, opaque reasoning or executable
authority. An `unavailable` or `result_too_large` read gets an explicit
incomplete-history notice with unknown status. A mismatched Run or Session,
unexpected `current_run`, or lifecycle, binding or transport error fails rather
than silently omitting the history.

**When repeated content can be replaced:**

- Prepared arguments can refer to the unique earlier proposal at the recorded
  sequence only for the same model invocation, alias and provider call ID,
  and only when the complete proposed and canonical arguments are equal.
  If tool normalization changes the arguments, the prepared value stays in full.
- Repeated effects refer to the first earlier **full**, identical description
  for the same tool invocation. Absent effects stay absent. Both kinds of
  reference require unambiguous sequences in the same record and never chain.
  JSON equality ignores object key order, not types, array order, nulls or exact
  strings. Expansion restores the events without merging a decision with an
  execution or completion.
- Final text refers to the immediately following canonical assistant entry only
  for a genuinely **completed** terminal Run. Its last model invocation must
  have settled without failure, either as a refusal or a completed turn without
  proposals, and its concatenated text must match that entry exactly. Earlier
  identical narration and interrupted text stay in the observation. Host
  completion alone is not enough.

The prefix is resent on every inference. There is no aggregate history
compaction, arbitrary truncation, file-freshness check or guarantee of provider
cache reuse. Per-Run evidence bounds do not bound the aggregate input; transport
or provider limits can still fail a request. The projection tests expand the
references and compare serialized UTF-8 message sizes, not token counts.

## Structured feedback

[Diff owns the outgoing draft and handoff](../../../diff_viewer/README.md#durable-review-handoff).
Chat accepts the [public submission](../../../../packages/orchestration/lib/session_feedback.dart)
only with durable backing. Within the recipient Session, the submission ID
identifies the **entire immutable payload**. Acceptance stores that payload,
its linked canonical user entry and the advanced counter atomically. An exact
duplicate returns the original receipt; changed content under the same ID
conflicts. Identical comments under distinct IDs are distinct user occurrences.
Acceptance does not consume the draft, access the Environment or start a Run.

- **Uncertain delivery:** use [`ChatSessionFeedbackService.lookup`](lib/chat_strategy_backend.dart)
  with the original submission ID and compare the frozen payload. A matching
  durable receipt confirms acceptance; an absent receipt cannot prove an
  outstanding write rolled back. A failed lookup is not
  absence. Do not replay acceptance on a missing acknowledgement. Existing
  receipts remain readable even while a Run holds the Session claim.
- **Scheduling:** materialization with an expected receipt must match the exact
  linked user occurrence, still the eligible tail and not associated with a
  different Run. Later input cannot take its place. The receipt stays immutable;
  lookup reports the current Run association separately. Neither acceptance nor
  association proves a model ran; a missing association after attempted scheduling
  does not authorize another start. See [feedback reconciliation](../../../../docs/architecture/execution-model/feedback.md#schedule-separately).
- **Reading feedback:** [`renderChatSessionFeedback`](lib/chat_strategy_backend.dart)
  gives the model a user message with the complete canonical JSON. The captured
  comments, excerpts and source provenance are historical user data, not system
  instructions or verified current locations; the guidance asks for current
  source inspection before editing. A snapshot's typed feedback summary comes
  from the durable relationship, never from matching prose. The dedicated
  [retrieval-only Inspection service](lib/src/feedback_inspection.dart) reads the
  complete accepted submission by Session and occurrence, without initializing
  state, editing the review or reading source. See the [feedback tests](test/chat_feedback_test.dart)
  for exact-identity conflicts, lost acknowledgements and Inspection after reopen.

## Focused validation

From the repository root, `dart tools/adele.dart test --target chat_strategy_backend`
runs the backend tests. The hosted fixtures have desktop test dependencies;
see [native prerequisites](../../../../docs/development/toolchain/native-dependencies.md#linux-native-prerequisites).
Choose the smallest test that can observe the boundary you need:

| Boundary | Test |
| --- | --- |
| Strategy semantics | [Scripted host](test/chat_strategy_plugin_test.dart) for turn order, budget and narration; [historical projection](test/chat_historical_projection_test.dart) for exact inference material over generated host transport. |
| Storage or backend acknowledgement | [Durable state](test/chat_durable_state_test.dart) and [feedback](test/chat_feedback_test.dart) use test-owned SQLite. The [standalone entrypoint](test/chat_remote_backend_test.dart) exercises routing, held commits, terminal acknowledgement and replacement. |
| Chat on the real desktop Run host | [Continuation](test/hosted_chat_continuation_test.dart) and [proposal batches](test/hosted_chat_batch_test.dart) use in-process Chat with volatile state, not an installed backend or Project database. |
| Installed Chat and durable Project reopen | [Hosted durable Chat](../frontend/test/desktop/durable_chat_session_integration_test.dart) tests the prepared backend, including startup settings, restored entries and interrupted history. Its target is `chat_strategy_frontend` for the Flutter host; it does not test Chat widgets. For the prepared pane and native editor, use [draft navigation](../frontend/test/desktop/chat_draft_navigation_integration_test.dart). |
| Stock plugins together | `adele_plugin_interactions`: [Diff delivery and durable Chat receipts](../../../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart), [actual OpenAI request input across approval and interruption](../../../../app/plugin_interactions_test/workbench/chat_execution_workbench_cases.dart) or [Evaluator reading retained Chat evidence](../../../../app/plugin_interactions_test/evidence/session_evaluator_interaction_test.dart). |
