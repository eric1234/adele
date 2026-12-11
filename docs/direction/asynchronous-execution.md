# Asynchronous execution

Role: Reviewed technical direction for scheduling tools and continuing a Run, not a description of a live scheduler API.

A [tool definition](agent-tooling.md) should describe one operation. The Run's
strategy and host must separately decide which operations can overlap, when the
model needs their results, and whether anything should wake a waiting Run.
Parallel foreground work and detached work solve different problems: the former
shortens a turn without changing what it waits for; the latter lets the parent
continue without the resource's final result.

## Parallel foreground invocations

Suppose one completed model turn proposes `read_file(A)`, `read_file(B)` and
`search(C)`. The next inference needs all three results, not a new model turn
after each read. A future scheduler could start compatible operations together
and **join the foreground set** before the strategy requests that inference.
There is no need for `read_files_batch`, `apply_patch_batch` or a command that
itself launches the other tools.

The unit of admission remains the individual proposal against the originating
turn's exact tool snapshot. Each resolved ToolInvocation has its own identity,
described effects, policy decision, any required approval, progress, outcome
and presentation. Rejection is not execution. Keep results correlated with
their provider calls even if completion order differs from proposal order.
Scheduling permission cannot authorize effects or transfer one invocation's
approval to another. See [proposal resolution and authorization](../architecture/execution-model/tools-and-authorization.md#proposal-resolution).

**Concurrency is permission to overlap, not an obligation.** Two reads may be
independent. Two patches of the same file, or a build that might generate a
file another operation reads, may need serialization. A command's apparent
name or working directory is poor evidence of independence. Providers and
executors can also impose their own limits. How the scheduler establishes
compatibility and handles a mixed set that needs approvals is open.

Today stock Chat processes a completed turn's proposals **sequentially in
model order**, including across an approval wait. A provider option such as
OpenAI's `parallel_tool_calls` permits multiple proposals in model output; it
does not run host tools concurrently. For the existing rules on continuing
after a denial or failed proposal, draining the batch and reserving a model
slot for its results, see [Chat sequencing](../../plugins/chat_strategy/packages/backend/README.md#sequencing-and-lifecycle),
[invocation budget](../../plugins/chat_strategy/packages/backend/README.md#invocation-budget-and-tool-narration)
and [hosted batch tests](../../plugins/chat_strategy/packages/backend/test/hosted_chat_batch_test.dart).
Parallel scheduling is not a suggestion to issue overlapping calls on today's
[strategy host facade](../../packages/orchestration/README.md#advance-wait-resume-release).

## Starting longer-lived work

A long test suite presents a different choice. If its result is needed now,
keep it foreground; a person can still inspect the [live command](agent-tooling.md#observing-a-foreground-command).
If the agent can review a different component while the tests run, a future
start operation could settle as soon as it has started an independently
observable resource. The model gets a correlated **launch** result and a
reference; the resource may report a test failure minutes later. Those are two
different outcomes. Do not leave a provider tool call secretly unresolved or
pretend that acknowledging launch proves the tests passed.

Keep the resource's identity, origin, progress and eventual termination
inspectable while later tool and model turns proceed. This could apply to
commands and downloads, external jobs, or work delegated to a child Run or
Session. In the [accepted child Session design](../architecture/product-model.md#child-sessions),
the child may use a different Environment in the same Task. Observing its
completion does not grant the parent access to that Environment. The launch
schema, where a command invocation ends and an independent resource begins,
and which owner can cancel it need design. This is not detached code retaining the originating
tool's grant or a strategy callback's host access after it returns. See [Run
lifetime and interruption](../architecture/execution-model/lifecycle.md).

## Delivering unseen observations

Do not make the model spend tokens repeatedly calling `get_status` for state
ADELE already knows. Record relevant unseen changes and make them eligible for
context at the next appropriate inference boundary. For example, while the
agent was reviewing source, its background test run may have exited with code
1 and its child investigation may still be running. The next context could
give the test command, exit code, bounded failure excerpt and reference to
more output; it need not include every progress repaint. Deliberately fetching
a diagnostic from a large retained result is not polling to see if it exists.

Keep the **domain type, provenance, target scope and payload** behind that
summary. A command completion belongs to a particular resource and originating
invocation; a child Run outcome or a supplied answer belongs to a different
operation. An external job completion, child Session completion or optional
inter-Session message can share delivery machinery without becoming an
untyped "context note". Recording and routing observations is the reusable
part, not a universal message bus. If the answer already exists in another
strategy's Session history, a future Session search might be preferable to
waking a model to ask it. Inter-Session messaging is optional, not a
prerequisite for delegation.

**An arriving event must not interrupt an active inference.** If the tests
finish after a model request has started, record the observation; don't cancel
the request, splice in the exit code or start a competing turn. Likewise, if
foreground tools are still settling, queue the change for the next appropriate
inference, not a side door around the join. Enforce that boundary across
producers rather than asking each background tool to get the timing right.
The representation of unseen changes and how a strategy incorporates them
into [ordered inference input](../architecture/execution-model/inference.md#inference-preparation)
remain open.

## Waiting and continuation

Ask two separate questions about a completion: **should the next inference see
it**, and **should there be a next inference because of it**? Relevant changes
to agent-started work ordinarily qualify for context. They do not all warrant
another model call.

| Launch intent | If the parent has other work | If the parent has nothing useful to do |
| --- | --- | --- |
| Passive observation | Record completion for the next natural inference. | Record it without scheduling inference solely to announce it. |
| Continue on a dependency | Record completion; deliver it at the next appropriate boundary, never during inference. | A live Run waiting on **that dependency** can become runnable when it is satisfied. |

For example, after launching tests the parent can review source. If it finishes
the review first and needs the test result to answer, it should enter a real
wait on those tests. No model turn is spent sleeping or polling. On completion,
the scheduler can admit continuation of **that Run** and the strategy can use
the typed result. Completion of an unrelated download does not satisfy the
wait. Keep a Run logically alive if it expects such a continuation; do not
resurrect a completed Run when a stray resource changes later. Retained
[execution evidence](../architecture/execution-model/evidence.md) is not a
resume instruction.

The launching agent or workflow policy might select passive delivery or request
continuation; receiving an observation alone is not that decision. Dependency
representation, waiting on **any** versus **all** of a set, timeout behavior,
cancellation of waits versus cancellation of resources, and scheduling among
runnable work remain unresolved. The [accepted Run lifecycle](../architecture/execution-model/lifecycle.md#interruption-and-resume)
and per-invocation authority still apply; this direction does not introduce a
new public Run state, cancellation API or implemented background scheduler.
