# Run lifetime and application exit

Role: Canonical architecture for Run ownership, interruption and resource release.

## Run lifecycle

The window's [Session execution owners](../../../app/lib/ui/execution/session_execution_owners.dart)
retain one controller per canonical Session that needs one. Lookup is passive.
Different Sessions can advance independently; within one Session, preparation,
advancement and waiting for approval occupy the same Run slot. Switching Sessions
does not release it. Background work does not select a Session, move focus or open
Inspection. Task Browser status observes the owners; it is not Run history.

[`SessionExecutionController.startRun`](../../../app/lib/ui/execution/session_execution_controller.dart)
reserves a fresh ID from the shared Run ID source and occupies the Session
synchronously, before calling contributors. Its result acknowledges scheduling,
not model dispatch or completion.
The materialized execution retains its own occupancy through drained close, even
if its backend retires. A preparation error can leave a failed controller status
without a terminal Run record.

The [public Run state](../../../packages/orchestration/lib/src/run.dart) has six values:
`created`, `running`, `waiting`, `completed`, `failed`, `cancelled`. Model streams,
tool progress and effect outcomes are observations within that lifecycle. Neither
the `cancelled` state nor closing a resource provides a public Run cancellation API.

## Generation-bound execution

A new Run resolves the Session's permanent strategy ID to one live registration,
or validates a supplied selection against that exact registration. Missing,
ambiguous and stale selections fail; no Run adopts a same-ID replacement. The
host validates the strategy through materialization, at start/resume and around
host operations. Materialization constructs an execution but cannot use the host
to advance it. Retirement is detected at the relevant boundary; it does not by
itself settle a waiting Run or undo effects. A later Run may resolve a replacement
without migrating live strategy state ([ADR 0031](../../adr/0031-project-task-session-environment-domain-direction.md#session)).

Other captures have different lifetimes. The normal controller keeps the exact
model adapter and tool catalog for the Run; a continuation neither selects a new
provider nor rediscovers tools. Each inference takes its own tool snapshot. Copied
instructions no longer need their source registration; a completed tool-policy
decision survives its evaluator, but does not keep the executable or its Environment
facets live. See [inference capture](inference.md) and [tool authorization](tools-and-authorization.md)
for those boundaries. Some native Environment reads and mutations check
the exact binding before the call, not again when it settles; a late reply is
from the original provider, not a replacement. See the [operation-specific facet checks](../contracts-and-capabilities/operation-authority.md#remote-model-tools).

## Interruption and resume

Tool approval is the implemented kind of `RunInterruption`. The Run waits with
the exact invocation and described effects. Only a new host-admitted resume can
apply the [decision for that interruption](tools-and-authorization.md#run-interruptions);
the wait does not keep an operation open or authorize the strategy to continue.

**Callback return is not settlement.** An advancement should leave the actual
Run waiting or terminal, without detached work retaining authority. The
[remote adapter enforces that postcondition](../contracts-and-capabilities/operation-authority.md#remote-orchestration-strategies).
The [native wrapper](../../../app/lib/core/orchestration_host.dart) disables new
host operations on return but does not reject a callback solely for returning
in `created` or `running`. The desktop controller reports those states as an
error; that does not make the Run terminal. See the [native detached-work tests](../../../app/test/core/orchestration_authority_test.dart).

## Ordinary close

`SessionExecutionOwners.close` stops owner creation, new starts and approval
decisions. It initiates every owner's close before awaiting any one of them;
one failure cannot skip siblings, and repeated close joins the same result.
Admitted advancement drains cooperatively. The wrapper also waits for detached
host work before releasing the execution; it checks actual Run state for
[terminal retention](evidence.md#terminal-run-retention), not whether a callback
returned or threw. Closing a waiting execution releases it without deciding the
approval, executing the tool or inventing cancellation. Ordinary close has **no
total deadline**. See the [multi-Session and close tests](../../../app/test/session_execution_test.dart).

## Accepted application exit

Exit has two clocks. Neither can preempt synchronous code blocking the application
isolate; neither bounds OS process termination.

1. **Before acceptance: ask, do not shut down.** [Main Content preflight](../plugin-system/main-content.md#main-content-exit-preflight)
   gates new interaction, drains admitted work and consults opted-in collections,
   including hidden ones. The default five-second *soft threshold* counts cumulative
   nonhuman waiting, not time in native human confirmations. An explicit refusal
   cancels exit. For incomplete, failed or unavailable advice, revoke the abandoned
   check's access **before** offering **Keep Working** or **Exit Anyway** with a
   warning about unchecked data and uncertain effects. Bypass is not consent from
   the plugin. Neither a timeout nor one participant's acceptance authorizes disposal.
2. **Check the owners for work at risk.** After successful advice or explicit
   bypass, ask for interruption confirmation only for active Session execution
   (including preparation, background work and approval waits) or active/uncertain
   interactive terminals. [Terminal risk](../../../app/lib/terminal/environment_terminal_owner.dart)
   includes uncertain removals for the window's lifetime. A never-started terminal
   is harmless; a cleanup acknowledgement alone does not establish shell exit.
   Visibility and Session selection are irrelevant. Declining either decision
   reopens interaction on the same owners, including deferred Save/Close dialogs.
   That choice does not discard retained data, cancel streams or terminals, resolve
   an approval, or undo an admitted effect. A retry gets a fresh check; the abandoned
   check stays revoked without retiring its generation.
3. **After final acceptance: one cleanup deadline.** [`AdeleApplication`](../../../app/lib/application.dart)
   fences new work, keeps the display inert with an exit indication, and gives
   *all* cleanup five seconds by default. Repeat exit requests join this result.
   Session, terminal, Console and frontend-operation drains start independently;
   a blocked Run cannot delay the request to close a terminal. Backends and Project
   storage remain available for cooperative Run and strategy-history settlement;
   their teardown shares the same deadline. Preflight and user decisions do not
   count against it.
4. **At the deadline: revoke, do not infer outcomes.** `ApplicationExitExecutionFence`
   stops further preparation, host execution and evidence publication for every
   retained execution owner. It requests best-effort model/tool stream cancellation
   before backend/runtime and frontend retirement. An already-terminal Run gets
   its normal single retention attempt while storage is available. No late callback
   can extend the committed prefix. In-flight strategy persistence is unconfirmed;
   cancellation does not prove that a process stopped or an effect was reversed.
   The callback reports incomplete cleanup and returns exit without waiting longer.
   It fabricates no decision, terminal record or result. [Restored evidence](evidence.md)
   is read-only history, not a live interruption or automatic resume.

For refusal and recovery see the [window exit tests](../../../app/test/application_session_content_inspection_test.dart);
for cutoff during tool execution or strategy persistence see the [durable Run tests](../../../app/test/core/durable_run_lifecycle_test.dart).
