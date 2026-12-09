# ADELE Execution Model

Role: Canonical architecture for provider-neutral execution.

A strategy decides what to do next in its Session. The host decides whether a
requested operation can run and records what actually happened. The two meet at
the public orchestration contract; neither a model provider, a Chat transcript,
nor the internal kernel defines the meaning of a Session.

| If you need to change or investigate... | Start here |
| --- | --- |
| Starting a Run, advancing it, waiting for approval, releasing it, or exiting with active work | [Run lifecycle and interruption](execution-model/lifecycle.md) |
| Capturing instructions or a model preference, collecting ordered model output, or reusing provider state | [Inference and model invocation](execution-model/inference.md) |
| Resolving a proposal, composing policies, resuming an approval, or interpreting uncertain effects | [Tools and authorization](execution-model/tools-and-authorization.md) |
| Accepting Session input without scheduling a Run, or reconciling a lost acknowledgement | [Session feedback](execution-model/feedback.md) |
| Determining what was committed before a failure, sealing a terminal Run, or reopening interrupted activity | [Execution evidence](execution-model/evidence.md) |
| Reading an earlier Run for strategy input rather than displaying its activity | [Historical evidence access](execution-model/historical-access.md) |

## Session, strategy, and Run

The [product Session](product-model.md#session) has a permanent semantic strategy
ID. It does not store an executable. A new Run needs exactly one live matching
strategy contribution, or a caller's still-valid exact selection for that Session.
Missing, ambiguous, or stale is a failure, not an invitation to choose another.
Materializing the selected strategy constructs one execution; it does not itself
start the Run. Opening an existing Session requires none of these operations.

A Run is a bounded episode of work. It may take several model invocations, tool
turns, and an interruption to answer one input. One Session can have many Runs
over time, but at most one active Run, including time spent waiting for approval.
Different Sessions may execute independently. The application, not the selected
pane, owns that lifetime. Selecting another Session is not an execution decision;
[presentation settlement](plugin-system/presentation.md#session-presentation-settlement)
does not settle a Run. Shared Task membership grants no filesystem or process
authority; the host uses the Session's [canonical Environment association](product-model.md#session-and-environment-authority).

## Strategy sequencing and host mechanics

1. **Prepare the Run.** Application composition captures the strategy, provider,
   model and reasoning preference, and composes tools for the canonical Session.
   The strategy gets a narrow host facade, not a registry of executables. A later
   continuation or approval resume cannot silently select a replacement generation.
2. **Prepare an inference.** The strategy supplies ordered semantic input from
   its Session state and this Run's continuation. The host composes instruction
   sources and snapshots the tools the model will see. A model provider translates
   this request to its protocol; the strategy receives ordered semantic output and
   explicit settlement, not an obligation to implement provider streaming.
3. **Handle proposals.** Model output can propose calls but cannot authorize
   them. The strategy may request processing; the host resolves each proposal
   against its own snapshot, validates arguments, obtains effects, composes policy
   and seeks any required approval. Only an authorized, still-valid invocation
   may execute. A denial, a rejection and an execution with uncertain effects
   are different results, including when no further model call is possible.
4. **Continue or settle.** The strategy interprets the semantic result and may
   request another inference or end the Run. It decides which results become
   canonical Session state. Host Run state, an observed invocation or outcome,
   and a successfully committed strategy history entry are separate facts. A
   returned callback or closed transport alone establishes none of them.

**Stock Chat's limit is a strategy decision.** Its bounded sequential loop
captures the backend's startup invocation budget in each materialized execution,
including across approval waits. If continuing would exceed the budget, Chat
fails the Run rather than executing a final proposal batch it cannot follow up or
reporting partial success. This is not a kernel-wide limit or a Session field.
See [configuration and restart scope](profiles-and-configuration/settings.md#chat-invocation-budget),
the [Chat execution](../../plugins/chat_strategy/packages/backend/lib/chat_strategy_backend.dart)
and its [budget and sequencing tests](../../plugins/chat_strategy/packages/backend/test/chat_strategy_plugin_test.dart).

## Where to change behavior

| Owner | Responsibility |
| --- | --- |
| [Product values](../../packages/product/lib/) | Canonical Session and Run identities and minimal terminal record. No executable objects. |
| [Public orchestration](../../packages/orchestration/lib/adele_orchestration.dart) | `OrchestrationStrategyResolver`, `OrchestrationExecution` and `OrchestrationExecutionHost` define the strategy boundary. The strategy can use semantic turns, opaque proposal-snapshot handles and outcomes without seeing the kernel journal or policy gates. |
| [Model provider](../../packages/model_provider/lib/) and [model tool](../../packages/model_tool/lib/) | Public invocation/output and tool/argument/effect/outcome contracts. Plugins implement concrete providers and tools. Neither contract chooses a model or authorizes its own use. |
| [Internal kernel](../../packages/agent_kernel/lib/src/) | `AgentRun` tracks state, interruptions and Run-local events; the collectors and gates implement generic mechanics, not a conversation loop. Start with the [Run tests](../../packages/agent_kernel/test/run_test.dart). |
| [Application composition](../../app/lib/ui/execution/session_execution_controller.dart) and [orchestration host](../../app/lib/core/orchestration_host.dart) | Select and retain bindings, adapt public operations to the kernel, control dispatch and retain evidence. [Authority tests](../../app/test/core/orchestration_authority_test.dart) distinguish host admission, callback return and actual settlement. |

Production plugins use the public contracts. Neither plugins nor public APIs may
depend on `agent_kernel` or private application execution implementations. See
[dependency rules](dependency-rules.md#plugin-dependencies) for permitted edges,
[operation authority](contracts-and-capabilities/operation-authority.md) for remote
grants and native enforcement differences, and [plugin persistence](plugin-system/persistence.md)
for independently owned state. [ADR 0022](../adr/0022-agent-execution-semantic-foundation.md)
records the execution separations; [ADR 0031](../adr/0031-project-task-session-environment-domain-direction.md)
supersedes its universal Chat-shaped Session, not those separations.
