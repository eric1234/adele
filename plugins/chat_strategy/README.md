# Chat Strategy

Chat is an independently activatable stock plugin. Its pure-Dart
`chat_strategy_backend` contributes `dev.adele.strategy.chat` through the public
`adele_orchestration` extension point. Its plugin identity is
`dev.adele.plugin.chat-strategy`; its registration identity is
`dev.adele.plugin.chat-strategy.orchestration`.

The plugin has three packages: pure-Dart `packages/contract`
(`chat_strategy_contract`), pure-Dart `packages/backend`
(`chat_strategy_backend`), and Flutter `packages/frontend`
(`chat_strategy_frontend`). The root implementation package is retired.
Backend and frontend depend on the contract, never on one another.

## Activation And State

The backend entrypoint `packages/backend/bin/chat_strategy_backend.dart` owns
its router and advertises only the existing orchestration strategy extension.
The plugin-internal `ChatSessionService` remains callable on that same backend
router without a capability advertisement or semantic provider discovery.
Both dispatchers share one generation-local `ChatSessionStore`. Installed Chat
receives a generated Project storage client through its required host
infrastructure context and lazily loads durable canonical state on first access.
Schema and persistence details belong to the [backend map](packages/backend/README.md).
Chat-owned `ChatRemoteOrchestrationBackend` composes the unchanged public F3f
`RemoteOrchestrationBackend`, with fresh operation-scoped host calls on start/resume.
Each exact remote execution runs the existing sequencing implementation against
an execution-local copy of canonical history and configuration. Its final
assistant entry is persisted and published only after F3f returns an acknowledged
completed advancement. While the terminal host transition or subsequent SQL
commit is pending, canonical snapshots
still contain only previously accepted history. Rejected or mismatched terminal
acknowledgements discard the candidate rather than exposing or rolling back a
fabricated final entry. The canonical Session claim spans commit or discard as
well as execution close; accepted user entries and prior history remain intact.
Storage failure after host completion leaves Chat's canonical cache unchanged
and propagates the failure; it does not pretend the already-completed Run was
rolled back. No static production activation is needed.
Backend availability is independent of the frontend and model credentials.
The [normal product workbench interaction](../../docs/development/testing.md#focused-normal-product-workbench-checks)
checks a missing or corrupt Chat component in a private installation: sibling
backends and presenters stay available, with no native replacement for Chat.
With Chat active, the same suite checks that changing independent editor panes
preserves the saved draft and that pane cleanup failure does not replace the Run
or repeat the OpenAI request. Select that suite for concurrent Chat Sessions
with separate Command captures and approvals, shell versus direct argv through
OpenAI continuations, and opening live or historical Command Output from Chat.
The workbench also checks what OpenAI actually sends: replay across approvals,
semantic history after an interruption, captured Agent instructions, and the
exact user input from edited or pasted Markdown. The Responses endpoint and
credentials are local fixtures, not a substitute provider. For navigation while a
draft save is pending or rejected, use the [Chat frontend's draft navigation checks](../../docs/development/testing.md#focused-chat-draft-navigation-checks).
Use the workbench interaction for stock registrations alongside unrelated frontend
contributions and for shutdown with model work or an approval pending in a hidden
Chat Session. Generic additive discovery belongs to the desktop [prepared frontend
activation suite](../../app/test/prepared_frontend_activation_test.dart), not to Chat.

Create a canonical Session from an exact executable strategy registration in
`orchestrationStrategyContributions`, independently of frontend availability.
Creation choices use the strategy's optional `displayName` with strategy-ID
fallback, not a presentation registration. Opening an existing canonical Session
remains available without its frontend, backend, or any Main Content panes; it
does not materialize an Environment or start a Run.
For execution, application core looks up that Session by `SessionId` and
materializes the resolved or explicitly pinned contribution with
`OrchestrationStrategyHostContext(session: ..., host: ...)`. Callers do not
select another strategy ID after Session creation.
The product `Session` retains its canonical identity and selected strategy;
Chat owns conversation, configuration, and Draft Request separately in its backend
store. The Draft Request is an exact String, used as Markdown by the rich frontend.
The returned execution exposes only the public `start` and `resolveApproval`
operations, not a Chat-specific loop implementation.

`ChatSessionServiceClient` and `ChatSessionServiceDispatcher` are generated from
the annotated contract through `dart tools/adele.dart generate`. The public API is:

```dart
Future<ChatSessionSnapshot> snapshot(String sessionId);
Future<ChatEntry> appendUserMessage(String sessionId, String content);
Future<void> setDraftRequest(String sessionId, String content);
Future<ChatEntry> submitDraftRequest(String sessionId);
Future<void> configureSession(String sessionId, String instructions);
```

`ChatSessionSnapshot` contains immutable `entries`, `instructions`,
and `String draftRequest`. Each `ChatEntry` contains
`String id`, `String role` (`user` or `assistant`), `String content`, and required
nullable `String? runId`. The Run association can be non-null only for a user entry;
it is semantic identity, not a live execution or opaque presentation handle.
An optional `ChatEntryFeedback` carries only `kind`, `submissionId`, and
`commentCount` for accepted structured reviews. It comes from the durable accepted
submission's link to that user occurrence, never from text recognition. Ordinary
user/assistant entries have no feedback metadata, even if their content looks like
a formatted review. This metadata survives acceptance without a Run, later Run
association, backend replacement, and durable reopening.
`ChatEntryId` is a plugin-owned opaque occurrence identity, transported as a string
to keep interpreted DTOs
simple. IDs are allocated at append, unique within a retained Session, and
stable across later snapshots and durable reloads even when messages have
identical content.
After successful remote materialization, Chat associates the final history entry
with that Run only when it is an unassociated user occurrence, committing before updating its caches. This can
precede terminal history and does not imply that evidence is already available.
See the [backend map](packages/backend/README.md) for association and cleanup.

Only the strategy can append a final assistant answer or refusal; the service
exposes no assistant/history-replacement operation. Blank messages are rejected
without trimming valid content. Native items, tool proposals, intermediate
assistant text, and tool results remain outside canonical history.

`setDraftRequest` replaces the mutable plain-text draft without trimming, including
empty or whitespace-only editing states. `submitDraftRequest` rejects blank
content but otherwise retains the exact draft as one canonical user entry and
clears the draft atomically. Durable submission commits the entry, counter, and
empty draft in one SQLite transaction before publishing backend memory or
returning the accepted entry. A failed write leaves all three unchanged. Direct
`appendUserMessage` remains for already-accepted programmatic messages and never
changes the draft; configuration also leaves it intact. Draft restoration does
not start a Run. The [backend map](packages/backend/README.md) defines hydration,
the unchanged v1 baseline, and the existing storage-readability bound.

`configureSession` replaces only Session instructions. Stock source-tool/approval
guidance is `chatDefaultInstructions` in the backend, not a host/frontend default.
The authoritative [`settings.schema.json`](settings.schema.json) declares
`dev.adele.plugin.chat-strategy.max-model-invocations` with default 40 and minimum 1,
without an upper bound. The contract exports `chatMaxModelInvocationsSettingId`
for explicit callers. Both `ChatStrategyPlugin` and `ChatRemoteOrchestrationBackend`
require a positive `maxModelInvocations` constructor argument, independently of
their Session store. Installed startup reads the host-resolved setting through
`AdeleBackendSettings`; missing or invalid values fail rather than selecting a
plugin-local default. The budget is not Session state or persisted Chat data.
Each execution captures its instructions and immutable budget at materialization.
A differently configured plugin/backend can use the same store for later Runs;
it cannot alter existing executions, including tool or approval waits. Installed
settings are a backend-generation startup snapshot, not live reconfiguration.
Materialization claims
the Session until execution close finishes, including approval waits and terminal
host settlement. Appends, draft edits/submission, configuration, and another
materialization cannot change a claimed Session. Idle durable writes also retain
the claim through SQL acknowledgement before publishing new canonical state. Snapshots and other
Sessions remain usable.
The service returns declared `ChatSessionFailure` codes `session_busy`,
`invalid_session`, or `invalid_content`.
Storage and corruption failures are not translated into invalid-input failures
or hidden by volatile fallback.
The remote execution owner closes on terminal settlement or errors; explicit
release and backend shutdown also release the claim without resolving approvals.
The in-process `ChatStrategyPlugin.activate` helper is retained for backend/host
fixtures; those callers must close each execution before reconfiguring or
appending the next prompt.

The generated service ID is `chat.session` and orchestration route is `chat`.
The owning frontend uses its exact backend channel. Explicit native consumers
and remote integration tests create `ChatSessionServiceClient` from
`connection.channelFor(defaultConfigurationContext, chatSessionServiceId)` on
the captured connection/context, not through the capability registry. Generic
app activation therefore registers no semantic Chat Session service.

`ChatFeedbackInspectionService.readAcceptedFeedback(sessionId, occurrenceId)` is
a separate generated retrieval-only service, `chat.feedbackInspection`, on that
same installation. It returns the complete accepted review after validating the
canonical Session/user entry and immutable submission relationship. Its generated
Chat DTOs preserve public Session feedback semantics; persistence still uses the
existing canonical feedback codec, not a second JSON format. See the
[backend map](packages/backend/README.md#structured-feedback) for validation and
safe declared failures.

The [hosted durable Chat suite](packages/frontend/test/desktop/durable_chat_session_integration_test.dart)
in `chat_strategy_frontend` checks Inspection *before* Chat state exists. An
uninitialized canonical Session and a missing Session both return `unavailable`
without creating a schema, Session state, activity or Run. This case installs
Local Directory and Chat only; it does not use the suite's usual Git worktree.
The [durable feedback interaction](../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart)
in `adele_plugin_interactions` instead starts with a real Diff submission and
checks Chat acceptance, scheduling and retained receipt/occurrence relationships.
See [focused durable review commands](../../docs/development/testing.md#focused-durable-review-checks).
For the mounted Diff and Chat panes, use the [prepared Diff/Git review interaction](../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart).

## Tool Narration Protocol

Chat automatically prepends the strategy-owned `chatToolNarrationGuidance` to
the captured Session instructions:

> When proposing one or more related tool operations, include one brief
> user-facing statement describing their shared purpose. Prefer one concise
> summary for the related batch rather than narrating each operation
> individually. Explicit user instructions take precedence over this guidance.

`_ChatExecution` composes this once at Run materialization, separating nonempty
Session instructions with a blank line and preserving their exact bytes. Empty
Session instructions still receive the guidance; explicit Session instructions
do not erase the protocol. Every inference receives the same composed
`StrategyInferenceMaterial.instructions`, including continuations after tool
outcomes and approval resolution, without accumulating extra copies. Later
Session instruction edits apply only to newly materialized Runs.

This is model-facing guidance, not enforced narration or synthesized assistant
output. It adds no history entry. Model narration accompanying proposals, native
items, proposals, and outcomes remain Run-local replay; final assistant text
continues to enter canonical history unchanged. Presentation and activity
rendering are outside this protocol.

## Execution Boundary

Chat projects canonical conversation entries with earlier associated Run activity,
followed by private current-Run semantic items, into each model request. It captures
historical evidence once after host start, places labeled semantic observations
after the initiating user entries in canonical order, and reuses that immutable
prefix through continuations and approval resume. Matching committed final answers
are not duplicated; missing or oversized evidence is explicitly incomplete, never
fabricated successful work. The [backend policy](packages/backend/README.md#historical-execution-projection)
owns representation, final-answer matching, error handling, and context limits.
History is model-facing only and adds no canonical entries or instruction source.
For current-Run continuation, Chat retains model output order and opaque
native metadata, drains tool proposals sequentially against the exact snapshot
returned with that model turn, and waits for each result before the next
proposal. Approval pauses the batch; resolving it appends the host's semantic
outcome and drains the remainder before another model invocation. Each later
approval remains independent.

The [Chat and Conservative Policy interaction](../../docs/development/testing.md#focused-tool-authorization-checks)
uses the stock strategy, a prepared Policy backend and a deterministic model to
check approval waits, whether the tool executes, and the outcome in Chat's next
model request. The policy's decision table and the host's composition rules are
tested separately; this interaction needs neither OpenAI nor a Chat frontend.

Incomplete settlement fails with `ModelInvocationIncomplete`. Failed model turns
retain their original error. Refusal never processes observed proposals. A
completed turn without proposals requires nonblank assistant output. A proposal
batch in the final permitted model slot fails with
`ModelInvocationLimitExceeded` before any proposal is processed, leaving room
for a model continuation after every batch that does run.

The public host owns lifecycle transitions, binding validity, inference,
journaling, proposal resolution, policy, approval authorization, and tool
execution. Chat consumes semantic results only and validates the binding before
appending final assistant output and completing. Production contract/backend
packages have no kernel, concrete provider, Flutter, or internal runtime dependency.
The [hosted sequencing checks](../../docs/development/testing.md#focused-hosted-chat-sequencing-checks)
in `chat_strategy_backend` exercise Chat's model continuations and ordered batches
against the real desktop Run host with a scripted model. They require neither
an installed backend nor the Chat frontend. Standalone entrypoint tests exercise generated
forward/reverse transport, advertisements, canonical IDs, configuration, active
mutation guards, approvals, terminal/error cleanup, and shutdown. Internal
execution-evidence checks belong to the host adapter's tests.

Chat submits `StrategyInferenceMaterial` with its composed Chat guidance and
Session instructions, ordered history projection, and Run-local replay. It
neither registers nor discovers context sources in production. A continuation
receives Chat's own instructions followed by independent source material, without
changing Chat's semantic input. For example, the host can reuse the selected
Agent's instructions while the [root `AGENTS.md` source](../agents_md/README.md)
rereads the Session Environment. Chat neither reads Agent Settings nor controls
source freshness. See [inference preparation](../../docs/architecture/execution-model.md#inference-preparation)
for ordering, capture lifetimes, and failure semantics.

## Main Content Presentation

Chat directly contributes to public `adele_ui`'s `mainContentContributions` through
its prepared `mainContent` descriptor. Its registration is
`dev.adele.plugin.chat-strategy.presentation`, with ordinary order 100, initializer
`initializeChatMainContent`, and pane entrypoint `buildChat`. Core injects no
strategy renderer and reserves no order value. Chat participates in the same
[grouped composition](../../docs/architecture/plugin-system.md#grouped-main-content)
as other contributors; zero panes leave a generic empty workspace.

The initializer reads only `readMainContentContext()`'s captured
`{sessionId, strategyId, taskId}` and opens local pane `chat` only when the strategy
matches the public `chatStrategyId`. A mismatch opens nothing and acquires no
execution or backend services. Chat needs no separate Agent Interaction plugin
or exclusive renderer resolver to participate.

The descriptor explicitly requests `sessionExecution: true` and
`richDocumentEditor: true`, allowlists
`chat.session`, and declares `strategyAffinity: 'owningBackend'`. For the actual
pane, core `PreparedSessionServices` validates exact contribution/installation
ownership, the sibling backend's actual strategy registration origin, and any
retained controller's captured strategy before granting services. Missing or
mismatched services fail that pane locally without blocking independent groups or
canonical navigation; neither IDs nor affinity metadata alone grant authority.

Navigation only looks up an existing core execution owner. An explicit request for
execution services acquires one lazily through `SessionExecutionOwners.getOrCreate`
after affinity capture. Chat's owning-backend request pins that exact strategy;
independent presentations do not gain a universal navigation-time pin. Controllers
and Runs remain core-owned, not resources of the pane or service binder. See the
[application service map](../../app/README.md#grouped-main-content).

The frontend package owns mixed message/activity rendering and the prompt/Send composer. It uses
Flutter without importing the headless Chat implementation, application code, or
`agent_kernel`. Normal Linux checkout tooling compiles it to prepared EVC before
app run/build. Runtime activation only loads prepared bytecode; it never compiles
source or falls back to an app-owned native Chat view. Preparation and deployment
inputs are documented in [`app/README.md`](../../app/README.md#prepared-chat-frontend).

The evaluated frontend owns its generated `ChatSessionServiceClient` through the
public owning-backend bridge. It restores the composer from the canonical draft
and coalesces edits into sequential saves, retaining unsaved local text on failure.
Send flushes the latest local draft before atomic submission and then asks the
separate Session execution bridge to start a Run. Acceptance clears the composer;
if scheduling fails, Send retries the already-accepted entry even with an empty
composer, without another submission. History refresh cannot overwrite a newer
local draft. See the [frontend map](packages/frontend/README.md) for save/retry
and presentation-lifetime details.

Chat registers the existing generic prepare-to-deactivate hook on its contributed
pane. Actual Session departure aggregates pane hooks while settlement services
remain live; a failed draft write keeps the pane and local text retryable. Changing
pane focus, title, order, or width is not departure. Accepted navigation or frontend
retirement revokes pane access without closing an independently owned Run.

The accepted entry ID anchors view-local activity to that exact occurrence. On
hydration, a persisted user entry's `runId` can reopen retained live/waiting,
terminal, or interrupted activity through `openSessionRunActivity` where no live
handle is already present. The host validates Session scope and issues a fresh
read-only handle; Chat stores no handle
or execution authority in canonical history.
Semantic Session-state revisions around hydration and subscription discover late
Run associations and terminal commits without an activity-driven history reload.
No canonical store, native Chat controller, or execution object is shared by
identity with the frontend. The owning channel is generation-bound; it does not
resolve a replacement backend or silently substitute local Chat state.

The separate Session execution bridge supplies scheduling and read-only activity,
not Chat canonical content. Host-built activity slots and inspect operations use
only opaque handles issued to that presentation. A semantic Run ID can request
Session-validated historical lookup, not arbitrary activity access or approval
authority. Plugin frontend generations and individual presentation instances are
distinct; view resources follow widget
lifecycle and exact registration liveness.

Accepted review user occurrences show a compact `Review feedback` label and the
original comment count instead of their model-facing payload. The complete
`ChatEntry.content` remains unchanged for ordinary Chat sequencing and future
inference. Only an explicit **Inspect** invokes `inspectSessionContent` with
`dev.adele.chat.review-feedback` and the canonical entry ID. The stock Chat Main
Content descriptor alone opts into this opening authority. Acceptance, hydration,
and Run updates never automatically open a card or imply that execution started.

Chat also contributes the prepared `dev.adele.plugin.chat-strategy.feedback-inspection`
renderer. Its sole backend allowance is `chat.feedbackInspection`, not mutable
Chat, feedback acceptance, storage or execution services. The normal window-owned
Inspection card outlives the producing pane and displays all original ordered
comments and captured source provenance as historical data, without reading or
re-anchoring current source. Missing/ambiguous renderers fail opening safely; a
retired renderer/backend does not retarget an existing card or delete its compact
occurrence. A new explicit opening can capture a fresh eligible generation.

The host projects the Run through public `adele_orchestration`'s read-only
`RunActivitySource`, not by passing a journal to the frontend. For live and terminal
Runs, Chat's interpreted frontend counts each successfully completed model
invocation's proposals and native `output.presentation != null` occurrences,
excluding narration and opaque native
items. One appears directly using plugin compact presentation or factual alias /
safe compact-text fallback. Two or more form one lightweight group keyed by exact
model invocation, independently of frontend activation. Group headings prefer
ordered explicit tool-batch narration when tools exist, then safe compact text,
then `N operations`. Reasoning-only activity precedes canonical final assistant
text, never adding an activity variant to `ChatEntry`.

The interpreted timeline places activity between the initiating user message and
the final assistant response: one direct compact body or a clickable
`ACTIVITY: ...` group summary. These activity entries contain neither rich tool
bodies nor execution controls.

Interrupted Runs always show a historical label with their last observed Run
state, including when no model output was recorded. Unfinished model invocations
remain visibly unfinished; recorded model settlement or failure remains visible
even without output. Recorded text is labeled separately from canonical assistant
answers, including text from a completed model whose Run did not finish. Chat
suppresses a duplicate only when its final settled answer/refusal text matches the
immediately following canonical assistant entry, using the same exact text-item
concatenation as canonical Chat answers. Earlier matching text or an answer after
another user entry is not that occurrence. Tool-batch narration already used as
a group heading is not repeated as a text body. Proposals and safe native activity
retain the same compact/group rendering; earlier completed turns retain their
actual tool outcomes. This classification never changes canonical message order
or restores execution or approval authority. Inspection continues to use the
host's exact-target admission.

Terminal activity and its structured evidence are retained by the host separately
from Chat history and can be reopened through the same compact/Inspection paths.
The durable association supplies placement; open cards and handles remain
view-local. Raw native model output remains ordered and opaque in
the read model, separate from immutable backend-supplied `ModelNativePresentation`.
`adele_ui` contributions supply rich Inspection by exact safe presentation kind,
not raw-output projection. Missing rich presentation leaves safe activity intact.
Chat presentation escapes compact display controls and retains the compact bound after
escaping; the provider frontend escapes full text. Chat never parses
OpenAI envelopes or replays safe presentation. Persisted native envelopes are
historical evidence only, never input to a future Chat Run. The common Inspection host
interleaves compact tool/native rows by exact `output.sequence`. Common clicks
prepend group or individual cards to a retained newest-first stack; each card
independently collapses/expands or dismisses without changing other cards.
See [model-native activity presentation](../../docs/architecture/overview.md#model-native-activity-presentation).
Subscriptions detach on close and reject late updates after disposal.

Common Run status, `PendingToolApproval`, approval cards, and display safety belong
to `app/lib/ui/execution`. Chat's `buildChat` owns its scroll/layout and places the
existing native `RunExecutionStatus` through public `buildSessionExecutionStatus()`.
The plugin chooses placement, not execution policy or approval authority. No
execution or approval objects or approval decisions cross into evaluated code;
native callbacks validate the exact pane lifetime, controller, and pending approval.
Missing or failed presentation does not invalidate the Session or backend execution.

## Deferred Work

The current context projection combines canonical conversation, recorded historical
execution observations, and current-Run items. Rich context selection, context
truncation and summarization, provider-aware
projection/cache planning, token budgets, richer Chat UI, broader tool/provider
activity presentation, reasoning deltas, arbitrary plugin drill-down, active Run
recovery, profiles,
child Sessions, state migration, and concurrent
conversation editing are not implemented. Canonical Chat history, configuration,
the plain-text Draft Request, and user-entry Run associations persist for durable
Sessions; explicitly volatile fixtures remain scoped to their supplied store.
Host-owned terminal and interrupted activity restores independently of Chat state.
Live execution, claims, actionable approvals, replay continuation, and workbench
state are not restored.
Prepared frontend discovery and activation are implemented; installation/update
management and artifact caching remain deferred. Checkout preparation stands in
for future installation/update compilation, separate from activation consuming
prepared artifacts. The current SDK/eval pin does not establish a broad third-party
UI API; eval modernization remains necessary for that wider surface.
