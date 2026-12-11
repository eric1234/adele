# Chat Strategy

Chat is the stock strategy for a conversation that can use tools. Its backend
owns the conversation and decides what to send to the model next. Its optional
frontend shows that conversation alongside Run activity. The desktop owns the
Session, schedules Runs and authorizes tool execution; it has no native Chat
view to fall back to.

## Use a Chat Session

1. Open a Project and Task in [Task Browser](../task_browser/README.md). Choose
   **New Chat Session**, or **Chat** if several strategies are offered. This
   selects the executable strategy, not a
   renderer. You can reopen an existing Session even if Chat is unavailable;
   opening alone neither materializes an Environment nor starts a Run.
2. To run a request, [choose a Model Preset in this Session](../../app/README.md#model-selection-for-a-session).
   Optionally [choose an Agent](../agent_configuration/README.md#choosing-an-agent)
   for instructions. These are separate controls: Chat does not select a
   provider or read Agent definitions.
3. Compose the request in Markdown. The **Draft Request** is saved separately
   from history and is not model input. **Send** first accepts the draft as
   one user entry and clears it, then asks the host to schedule a Run. If either
   step fails, use [the recovery for that step](packages/frontend/README.md#send-and-recovery).
4. Follow activity beneath the request. If a tool needs approval, decide in
   the host's Run controls, not in the activity row. A final assistant answer
   or refusal appears in conversation only after host completion and Chat's
   successful write. A failed write does not undo a completed Run.

Review comments take a different route: [Diff owns the outgoing handoff](../diff_viewer/README.md#durable-review-handoff).
Chat accepts the durable submission as a user occurrence without consuming the
composer or starting a Run. To see the original comments, use **Inspect** on
the [accepted feedback row](packages/frontend/README.md#accepted-feedback).
To resolve an uncertain delivery or start, reconcile the original handoff in
Diff; do not paste or submit the review again.

## Ownership and reading paths

| If you are investigating... | Start here |
| --- | --- |
| Missing or repeated conversation entries | [Canonical state](packages/backend/README.md#canonical-state) and [durable-state tests](packages/backend/test/chat_durable_state_test.dart). Chat retains ordered user/final-assistant occurrences, instructions, draft, and user-entry Run associations in the selected Project. An association is not proof that a model ran or that terminal evidence exists. |
| The next model call within a Run | [Sequencing and lifecycle](packages/backend/README.md#sequencing-and-lifecycle) and [hosted batch tests](packages/backend/test/hosted_chat_batch_test.dart). Current-Run replay, tool proposals and approval outcomes are not conversation entries. For policy, see the [Chat/Conservative Policy interaction](../../app/plugin_interactions_test/execution/conservative_tool_policy_chat_interaction_test.dart). |
| Previous work repeated or missing in a *new* Run | [Historical execution projection](packages/backend/README.md#historical-execution-projection) and its [inference-material tests](packages/backend/test/chat_historical_projection_test.dart). Chat places semantic observations after their initiating entries; it does not replay historical native envelopes. |
| Why Chat left a proposed tool batch unprocessed | Chat needs another model call for the results. See the [host's per-Run ceiling](../../docs/architecture/execution-model/inference.md#per-run-invocation-ceiling) and [where to change the limit](../../docs/architecture/profiles-and-configuration/settings.md#run-invocation-limit). |
| Where tool narration comes from | [Chat's narration guidance](packages/backend/README.md#tool-narration) is distinct from [Run-captured Agent instructions](../agent_configuration/README.md#instructions-during-a-run) and the [Environment root `AGENTS.md`](../agents_md/README.md) read for each inference. |
| Feedback acceptance, receipt or Run association | [Backend feedback](packages/backend/README.md#structured-feedback) and the [durable Diff/Chat interaction](../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart). The receipt identifies an accepted occurrence, not model dispatch. |
| Which service or identity to use | [Pure-Dart contract](packages/contract/README.md). The [backend entrypoint](packages/backend/bin/chat_strategy_backend.dart) advertises one orchestration strategy with a feedback route. The Session and feedback Inspection services are installation-local routes, not discovered Capabilities. Both backend and frontend depend on the contract, not on each other. |

## Main Content Presentation

The [frontend guide](packages/frontend/README.md) covers the rich composer,
leaving a Session with unsaved edits, [activity placement](packages/frontend/README.md#activity-timeline)
and Inspection. The Chat pane participates in ordinary [grouped Main Content](../../docs/architecture/plugin-system/main-content.md);
missing Chat UI does not remove another plugin's panes or disable the headless
strategy. Closing a view is not stopping a Run.

For checks across installed components, the [workbench interaction suite](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
exercises missing/corrupt components and reopening a Session. Its [execution cases](../../app/plugin_interactions_test/workbench/chat_execution_workbench_cases.dart)
inspect actual OpenAI requests across approval and interruption, and its
[configuration cases](../../app/plugin_interactions_test/workbench/chat_configuration_workbench_cases.dart)
check the selected Agent and exact edited or pasted Markdown. These use a local
Responses endpoint, not a paid provider call.
