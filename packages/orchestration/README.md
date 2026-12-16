# ADELE Orchestration

Use `adele_orchestration` to implement a Session strategy or contribute to its
Run without implementing the execution host. A strategy chooses **what to ask,
which proposals to process, and when to stop**. The host owns the provider and
tool bindings, authorization, actual Run state and execution evidence. The
strategy owns its Session history; neither a collected turn nor an activity
snapshot commits an entry to it.

Import [`package:adele_orchestration/adele_orchestration.dart`](lib/adele_orchestration.dart)
for the native facade. This experimental pure-Dart package reuses product
identities and model-tool values; it does not expose `agent_kernel`, application
services, Flutter, or provider streams. Use the separate annotated transport
libraries below for an installed backend. The [execution model](../../docs/architecture/execution-model.md)
maps the owners on both sides of the facade.

## Register and materialize a strategy

1. Register an `OrchestrationStrategyContribution` with `ExtensionRegistry.register`
   at `orchestrationStrategyContributions`. Supply an `ExtensionId` for the
   registration and an `OrchestrationStrategyId` for the strategy the product
   Session retains. `displayName` labels a choice without requiring a frontend;
   it is not an identity. See [`ChatStrategyPlugin.activate`](../../plugins/chat_strategy/packages/backend/lib/chat_strategy_backend.dart).
2. In host composition, use `OrchestrationStrategyResolver(registry).resolve(strategyId)`.
   Require exactly one match. Keep the resolved binding: retirement makes it
   stale even if a replacement has identical IDs. A later Run can resolve afresh.
3. Implement `materialize(context)` to return one `OrchestrationExecution`,
   synchronously or asynchronously. `OrchestrationStrategyHostContext` supplies
   the canonical Session and its Run host. Capture Run-local configuration here;
   **do not advance the Run**. If given `expectedFeedback`, claim that exact
   accepted occurrence or fail, never substitute newer input. See the
   [resolver and materialization tests](test/orchestration_test.dart) for stale
   selections and cleanup when a registration retires during allocation.

## Advance, wait, resume, release

`OrchestrationExecution` is what the application **calls**;
`OrchestrationExecutionHost` is what your implementation **calls back**. The
host exposes `id`, `sessionId` and `state`, not a provider, catalog or journal.
Make one host operation at a time and await it before returning or issuing a
lifecycle transition. Overlaps are rejected, not queued for later execution.

1. **Start.** In the execution's `start()` callback, call `host.start()` to
   move the Run from `created` to `running`. Pass `StrategyInferenceMaterial`
   (instructions and ordered semantic input) to `await host.invokeModel(...)`.
   `invokeModel` enforces the [per-Run invocation ceiling](../../docs/architecture/execution-model/inference.md#per-run-invocation-ceiling)
   before preparing context, snapshotting tools or invoking the provider.
2. **Inspect the collected `StrategyModelTurn`.** Read `output` in order: text,
   provider-native items and tool proposals can be interleaved. A settled turn
   has `completed`, `incomplete` (with a reason), or `refused`, plus terminal
   metadata. A failed turn has `failure` and may retain partial output; it is
   not a completed turn. For live continuation preserve item order, provider
   correlation and opaque native envelopes. Optional `ModelNativePresentation`
   is for display, never replay. See the [semantic values](lib/src/model.dart)
   and [model collection boundary](../../docs/architecture/execution-model/inference.md#model-invocation).
3. **Process a proposal.** Only for a **completed** turn, call
   `await host.processProposal(tools: turn.tools, proposal: item.proposal)`.
   Pass the original `ModelToolProposalOutput`'s proposal. It must be unused and belong
   to that exact turn's opaque snapshot; a matching alias, call ID or copied
   object is not enough. The strategy chooses the order. The host resolves the
   alias, validates and normalizes arguments, checks effects and policy, and
   executes only if authorized. A `StrategyToolContinuation.item` is semantic
   input (a proposal failure or correlated tool outcome), not proof of success.
4. **Wait or continue.** On `StrategyToolWaiting`, retain your place, the
   snapshot and remaining proposals, and return to the host. In the next
   `resolveApproval(resolution)` callback, pass **that object** once to
   `await host.resolveApproval(resolution)`. It applies the host's decision
   for the retained invocation and returns `SemanticToolOutcomeInput`; rejection
   does not execute the tool. Continue the batch or request another inference.
5. **Settle and release.** Call `host.complete()` when finished or
   `host.fail(error)` for an intentional active-Run failure. Implement idempotent
   async `close()` to drain admitted work and release execution-owned resources.
   Closing a waiting execution does not decide approval, cancel the Run, create
   a tool outcome or delete Session history. Automatic cleanup must preserve
   the primary advance result; explicit close can report a cleanup failure.
   See [Run lifecycle](../../docs/architecture/execution-model/lifecycle.md).

If a batch needs a follow-up model call, await `host.requireModelInvocationAvailable()`
before processing its first proposal, as the [Chat backend](../../plugins/chat_strategy/packages/backend/lib/chat_strategy_backend.dart)
does. The check fails the Run on exhaustion. Success does not consume or reserve
an invocation or grant execution authority. `invokeModel` enforces the limit independently.

## Expose the strategy from a backend

[`RemoteOrchestrationService`](lib/remote_orchestration.dart) is the annotated
contract. To expose native contributions through it, give the reusable
[`RemoteOrchestrationBackend`](lib/remote_orchestration_backend.dart) a route map
and a `hostChannel` factory. The [Chat backend entrypoint](../../plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart)
shows the dispatcher and advertisement, including strategy identity and optional feedback support.

| Forward operation | What the backend can use |
| --- | --- |
| `materialize` | Construct the execution and return its opaque ID. There is no execution-host grant. |
| `start` / `resolveApproval` | Bind `RemoteOrchestrationHostService` to the fresh grant for **this advance**. `applyCurrentApproval()` carries no decision fields; the host consumes its own captured resolution. |
| `release` | Release retained state on the original generation. No grant, lifecycle transition or approval decision. |

**Lifecycle calls are synchronous on the proxy, not on the wire.** `start`,
`complete` and `fail` update its local state and queue transitions. The adapter
flushes them in order and checks the host's acknowledgements before the next
async host operation (including a history read) and before reporting a settled
advance. Thus `host.state == RunState.completed` on the proxy is not a commit
acknowledgement. Installed Chat stages its answer and commits it only after the
host acknowledges completion through the generic backend. Snapshot/proposal
handles can survive a wait; they identify retained objects, not permission to
make a call.

**Check the operation that settled.** A collected model failure is turn data;
a failed orchestration RPC is not an intentional `fail` transition. The remote
adapter rejects a return with outstanding host work or a reported state other
than the actual waiting or terminal Run. A native callback can return in
`created` or `running` without that check: callback completion is not Run
settlement. Compare the [proxy tests](test/remote_orchestration_backend_test.dart),
[native authority tests](../../app/test/core/orchestration_authority_test.dart)
and [enforcement on each side](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-orchestration-strategies).

## Run model preferences

To choose a model for a new Run, register a [`RunModelPreferenceContribution`](lib/src/run_model_preference.dart)
at `runModelPreferencesExtensionPoint`. Its `captureRun(session, runId)` returns
a `RunModelPreference` (configured `ProviderId`, exact provider-local model ID
and optional reasoning effort), or `null` for no opinion. Unspecified effort
differs from explicit `none`. The [Model Preset backend](../../plugins/model_configuration/packages/backend/lib/src/model_preset_run_preference_backend.dart)
implements the [remote capture service](lib/remote_run_model_preference.dart).
Advertise it without point metadata; the request carries only the two IDs and
opens no host invocation.

The preference is a request, not a provider binding. The host calls the exact
source once; a missing expected source or failed read is not a null opinion.
See [selection and capture](../../docs/architecture/execution-model/inference.md#run-model-preferences)
for how the Run keeps its binding across approval and continuation.

## Contribute instructions

Register an `InferenceContextSourceContribution` at `inferenceContextSources`.
Both lifetimes return instructions, never model input items or executable tools.
Choose the constructor and [remote service](lib/remote_inference_context.dart)
by **when the text must be captured**:

| Lifetime | How to supply material | Maintained example |
| --- | --- | --- |
| Per Run | `.runBound(captureRun: ...)` / `RemoteRunBoundInferenceContextSourceService`. Supply instructions before materialization, without an Environment grant; subsequent inferences use the copy. | [Agent Configuration](../../plugins/agent_configuration/packages/backend/lib/src/agent_inference_context_backend.dart) freezes the selected Agent's instructions. |
| Per inference | `snapshot(context)` / `RemoteInferenceContextSourceService`. Called afresh, including after approval. Request the supplied read facet if needed; never select an Environment by the transported IDs. | [AGENTS.md](../../plugins/agents_md/packages/backend/lib/agents_md_backend.dart) rereads the root file; `not_found` is empty, other read failures are not. |

Return `InferenceInstructionMaterial` with a stable source-local key, exact
nonblank text and optional opaque revision. Set `failureMode` deliberately:
required failure stops preparation; optional failure records an omission, not
successful empty output. See [inference preparation](../../docs/architecture/execution-model/inference.md#inference-preparation)
for ordering and capture, the [composer tests](test/inference_context_test.dart)
for examples, and [remote inference authority](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-inference-sources)
for read settlement checks.

## Tool authorization

To contribute an opinion, register a [`ToolAuthorizationPolicyContribution`](lib/src/tool.dart)
at `toolAuthorizationPolicies`. Evaluate the canonical arguments and described
effects. Use each [target's declared filesystem scope](../model_tool/README.md#effect-targets),
not the URI or summary, to distinguish workspace and external files. Return
`allow`, `deny`, `ask` or `abstain`; a thrown error is not a vote.
The [Conservative policy](../../plugins/conservative_tool_policy/packages/backend/lib/conservative_tool_policy_backend.dart)
implements the [remote evaluator](lib/remote_tool_authorization.dart) with
`routeId` metadata and receives **no host-service token**. A policy supplies an
opinion, not authority to execute. The host owns [expected participation,
decision composition and interruption](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition).

## Run activity

To **observe** rather than drive execution, read [`RunActivitySource.snapshot`](lib/src/activity.dart)
initially and again on `changes`. Notifications are coalesced invalidations, not
a stream of events or text deltas. Detaching does not cancel work. A snapshot
is neither strategy history nor an approval handle. See the
[app projection](../../app/lib/core/run_activity_projection.dart) and [execution evidence](../../docs/architecture/execution-model/evidence.md)
for how observations are checkpointed and terminal evidence is retained.

## Session feedback

To **accept input without executing**, opt in with the strategy's optional
`feedbackTarget(Session)` factory. The [feedback contract](lib/session_feedback.dart)
defines `SessionFeedbackTarget.accept(submission)` and `lookup(submissionId)`.
The bounded `codeReview` submission holds ordered comments with exact text
and captured comparison anchors, not a Session selector or filesystem authority.
The host binds the recipient Session and exact strategy; an installed strategy
advertises `remoteSessionFeedbackServiceId` on its existing route. Neither
acceptance nor lookup opens an execution grant.

An exact repeat returns the same receipt; different content under the same ID
conflicts. While a Session execution occupies the slot, reconcile by lookup
only. After a lost acknowledgement, compare the full frozen submission, not
just the ID; a failed lookup is not absence and a null read does not rule out
an in-flight write. The receipt names the accepted Session and occurrence, not
a Run. Schedule separately with `expectedFeedback`; even a later recorded Run
association does not prove model dispatch. See [acceptance and scheduling](../../docs/architecture/execution-model/feedback.md)
and the [Diff-to-Chat handoff tests](../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart).

## Historical Run evidence

To **read facts for a strategy decision**, await `host.readHistoricalRun(runId)`
during an active start/resume before terminal settlement. Supply one *other*
Run ID; the host supplies the canonical Session. `HistoricalRunEvidence` pairs
`terminal` with a matching product record and activity, or `interrupted` with
no record and restored nonterminal activity. A live checkpoint is not interrupted
history; a recorded `waiting` state is not actionable. No history is implicitly
inserted into the next inference.

Handle `current_run`, `unavailable` and `result_too_large` as declared failures,
not empty results. These failures alone need not fail the advancing Run; do not
turn revocation or transport failure into a history miss. The [bounded projection](lib/src/historical_run.dart)
contains semantic facts, not native envelopes or execution authority. Use
[`historicalExchanges`](lib/src/model.dart) to select whole completed exchanges
or resolved prefixes of failed or cancelled Runs in portable input without
handling their native payloads. See
[historical access](../../docs/architecture/execution-model/historical-access.md)
and the [scope and failure tests](../../app/test/core/historical_run_integration_test.dart).

## Check a contract change

The [package tests](test/) exercise native values, generated round trips and the
backend proxy. The [installed strategy test](../../app/test/core/remote_orchestration_integration_test.dart)
exercises real routing across an approval pause. Use [development guidance](../../docs/development/testing.md)
for generation and the maintained `adele_orchestration` test target.
