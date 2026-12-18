# Tools and authorization

Role: Canonical architecture for turning a model proposal into an authorized tool execution.

A tool can be visible to the model without being executable now, permitted by
policy, or approved by a person. The host owns those checks. The strategy
sequences proposals and consumes results; neither the provider nor the strategy
can authorize execution by supplying the right IDs.

## Identity and materialization

`ToolId` names a semantic tool. Its model-visible alias names an entry in **one
model invocation's** tool set, not a Capability provider, executable generation
or individual tool invocation. A model tool can expose deeper services without
itself becoming an ADELE Capability.

The desktop composes a `ToolCatalog` once per new Run from the available
contributions. Composition rejects duplicate Tool IDs; aliases must be unique
in a materialized set. Each [model invocation](inference.md#model-invocation)
snapshots that catalog into an immutable `MaterializedToolSet`. The model sees
definitions and argument schemas; the host also retains the exact executables
and their dependencies. A catalog change can affect a later snapshot, not an
issued one. A continuation does not rediscover contributions. A fresh Run can
discover a replacement, but a snapshot cannot keep a retired binding live.

Where a tool needs Environment services, the tool host context lazily captures
coherent facets of one Session-authorized materialization. A transported Session
or Environment ID cannot select those facets, and an old context does not refresh
them. For remote tools, materialization captures dependencies, **not grants**.
Neither argument validation nor effect description grants effectful host access.
See [operation-scoped tool authority](../contracts-and-capabilities/operation-authority.md#remote-model-tools)
for service subsets and the distinct native and remote retirement checks.

## Proposal resolution

1. **Check the occurrence.** `ProviderToolProposal` contains a provider call ID,
   alias and proposed arguments. The call ID correlates the result; it is not
   proof the tool exists. The host accepts only an unused proposal from this
   Run's **completed** model turn with that turn's opaque `StrategyToolSnapshot`.
   A copied proposal, a matching ID, a different snapshot or partial output
   before model failure does not qualify.
2. **Resolve once.** Look up the alias in that exact set. Validate the executable
   binding, await its authoritative argument validation and normalization, and
   revalidate the binding. An advertised schema is not authoritative validation.
   Unknown alias, invalid arguments, stale binding and unavailable binding are
   distinct proposal rejections, not failed executions. A malformed backend
   reply is not a semantic rejection of the model's arguments.
3. **Prepare the invocation.** Only success produces a local `ToolInvocation`
   with its own identity, original proposal, retained tool, canonical arguments
   and Run/Session execution context. The host records the originating model
   invocation and output occurrence separately. No execution has started.

The [kernel resolver](../../../packages/agent_kernel/lib/src/tool.dart) binds
the executable; the [application host](../../../app/lib/core/orchestration_host.dart)
owns the occurrence and one-use check. Multiple proposals are legal. Stock Chat
processes them sequentially in model order, retaining the same snapshot across
an approval wait; that is strategy sequencing, not a power to choose another
tool binding.

## Authorization composition

The executable first describes what **this invocation** would do, from its
canonical arguments and host context, without doing it. The `EffectDescription`
identifies effects and targets; its uncertainty concerns the *prediction*, not
whether anything happened. Description failure stops preflight before policy.

The Environment supplies the Task's filesystem and execution context. Its
provider determines isolation. The workspace is the default working directory
within that Environment. An `external` [file target](../../../packages/model_tool/README.md#effect-targets)
is addressed independently of the workspace **in the same Environment**. It
neither selects another Environment nor implies access to the ADELE application's
host. Scope describes the proposed operation for policy, approval and history;
it does not resolve paths or widen execution grants.

Explicit file-read opt-ins give the host a `path` convention.
[Home and filesystem-root addresses](../../../packages/environment/README.md#provider-file-addresses)
are external even if the file is physically inside the workspace. Before policy
the host checks one certain `fileRead` and one scoped target:

- For a [single file](../../../packages/model_tool/README.md#native-single-file-reads),
  an external target must match the URI built from the captured Environment ID,
  origin and canonical file path.
- For a [single search](../../../packages/model_tool/README.md#native-single-searches),
  the target URI must match the captured Environment, fixed operation, origin
  and literal scope, including at a root or within the workspace. The frozen
  arguments retain the rendered scope, verbatim pattern, ignore choice and any
  explicit limit. A glob never selects an origin. A tool cannot silently rewrite
  the proposal or accept extra selectors. For a [remote single search](../contracts-and-capabilities/operation-authority.md#remote-model-tools),
  the descriptor's sole service fixes the operation. The host applies the same
  checks to the backend's normalization and description before policy.

A target mismatch fails description, even with no policy contributors.
The host never derives a path from a summary or URI, expands home or compares
physical files. Other tools retain the general effect and target rules.

The kernel's `ToolPolicyGate` asks for one decision. In normal application
composition only the registered `dev.adele.extension.tool-authorization-policies`
contributions supply opinions; the host has no fallback classifier. Each gets
immutable Tool ID, canonical arguments, existing effect description and canonical
invocation/Run/Session IDs. The host validates its Session and derives the Project
ID through its Task. These are data, not a selectable Environment, executable
tool, kernel object or approval token.

**Establish participation before interpreting silence.** Before backends start,
the host resolves [prepared installation expectations](../plugin-layout.md#expected-authorization-participation)
against the shared global startup settings. Failure of an enabled backend cannot
erase its obligation. For each authorization request, capture the current policy
registrations. Each applicable expectation needs a live registration owned by
that exact prepared installation's backend; a matching ID from another catalog,
installation or in-process registration cannot substitute. Independently
registered policies participate without a declaration. An established empty set
is valid. An unavailable startup catalog, malformed declaration, unresolved
condition or missing expected registration is **failure**, not an empty set.

**Evaluate, then compose.** Evaluate sequentially in lexical Extension ID order,
not plugin priority order. Validate each binding before and after its callback;
revalidate the whole set and captured expected origins before publishing a
decision. Deny takes precedence over Ask, then Allow; Abstain contributes no
opinion. Do not short-circuit on Deny: a later failure must not be hidden as an
ordinary denial. Discovery or evaluation failure, including retirement during
evaluation, yields a policy-failure outcome with effects known not to have
occurred. No replacement repairs that capture. New registrations or a later
successful backend activation affect only a fresh request. See the [composer](../../../app/lib/core/tool_authorization_policy_composer.dart)
and its [precedence and retirement tests](../../../app/test/core/tool_authorization_policy_composer_test.dart).

The [remote adapter](../../../app/lib/core/remote_tool_authorization_host.dart)
supplies the same semantic request without an execution grant. Malformed data,
unknown decisions and connection failure are errors, not policy opinions.
Retirement fences publication; it need not cancel an admitted evaluation.

Only after these checks does zero participation or all Abstain yield **Allow
without asking**. Omitting the optional stock [Conservative policy](../../../plugins/conservative_tool_policy/README.md)
does not override another contributor. [Startup configuration](../profiles-and-configuration.md#shared-context-distinct-composition)
determines expected participation, not an invocation's permission.

## Run interruptions

Allow makes the prepared invocation eligible for dispatch. Deny returns a
`policyDenied` outcome without starting execution. Ask creates an in-memory
`ToolApprovalInterruption` and puts the Run in `waiting`. The completed policy
decision survives that wait, even if a policy retires or is replaced. Resume
does not ask the policies again.

Approval binds the pending interruption **and** invocation, including canonical
arguments, described effects, ordered targets with their scopes and exact
executable. The card flags external access independently of the summary before
expansion and labels each file target in Details. Only the actual host-supplied
decision for this resume can be applied, once. A strategy cannot forge approval
from matching IDs, swap rejection for approval or resolve another Run's request.
Rejection returns `userRejected` without execution. Approval still requires the
exact live strategy, executable and its dependencies, and does not waive domain
preconditions such as a file revision check. Closing a waiting Run invents no
decision; a [historical approval](historical-access.md) is a fact, not a live
interruption. See [Run lifecycle](lifecycle.md) for ownership during the wait.

## Execution, outcomes, and uncertainty

At dispatch the Run verifies invocation ownership, prevents a second start and
validates the retained executable. Stale or unavailable bindings at this check
yield an outcome without execution or replacement lookup. The host must commit
the required [execution-start checkpoint](evidence.md#checkpoint-and-dispatch)
**before** calling the executable, even if `execute()` could act synchronously.
Checkpoint failure fences the Run without creating a tool outcome. `ToolExecutionStart`
retains the original invocation and effects for both Allow and approved Ask. Its
single `events()` call can dispatch an [external reader](../contracts-and-capabilities/operation-authority.md#native-single-file-reads)
or [one search](../contracts-and-capabilities/operation-authority.md#native-single-searches)
on listen, without repeating description or policy. For remote execution
only the authorized descriptor's needed services are granted, for the enclosing
operation. A single-search service forwards that callback once, not permission
to submit a new query or open a matching file. Receiving a terminal tool item
alone does not end that grant. Neither Allow nor approval is a general
Environment permission or OS sandbox.

One started execution emits zero or more typed progress observations (status,
stdout or stderr), then exactly one terminal `ToolOutcome` on the same stream.
Progress is not an outcome. The [tool contract and collector](../../../packages/model_tool/lib/adele_model_tool.dart)
separate disposition and optional failure kind from `EffectCertainty`, the
model-facing result string, structured host data and local diagnostics. A
process exit code can be a domain result, not an infrastructure failure. The
model receives correlated continuation content, not the full host record.

Pre-dispatch failures, denial and rejection are known not to have performed the
proposed effect. After dispatch, certainty may be `knownOccurred`,
`knownNotOccurred` or `uncertain`, independently of success, failure or
cancellation. The host normally maps an unexpected failure without a valid
terminal outcome after dispatch to infrastructure failure with uncertain
effects; an indeterminate disposition is also representable. Binding retirement,
stream cancellation, timeout or a lost response does not undo an admitted effect
or prove that a process stopped. The local one-start guard is not distributed
exactly-once execution. Never blindly replay side effects to fill missing
evidence. A deliberate retry should normally be a new invocation with its own
identity and explicit provenance, not reuse of the old approval; this constraint
does not define a retry scheduler.
