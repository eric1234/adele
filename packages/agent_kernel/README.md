# Agent Kernel

`agent_kernel` is ADELE's internal, pure-Dart, provider-neutral execution
substrate. It implements generic mechanics underneath the public orchestration
boundary; it is not the owner of the whole execution architecture. See the
[canonical execution model](../../docs/architecture/execution-model.md) for
cross-system semantics and binding lifetimes.

## Ownership

The package implements Run lifecycle and interruptions, model-stream collection,
tool contribution composition and immutable snapshots, proposal resolution,
effect/policy gates, authorized execution starts, outcome handling, and typed
execution evidence. `AgentRun` owns lifecycle, interruptions, terminal failure,
and its journal, not the model/tool loop.

It deliberately does not own product lifecycle, strategy-specific Session state
or sequencing, model/provider selection, inference-source discovery, Environment
selection/authority, concrete tools/providers, transport, persistence, or UI.
Application [`KernelOrchestrationHost`](../../app/lib/core/orchestration_host.dart)
adapts public strategy operations to these mechanics. Strategies receive semantic
turns and opaque handles through public orchestration, not kernel objects.

## Dependencies

Plugins and public APIs must not depend on this package. The kernel may depend
on public contracts and small acyclic pure-Dart implementation dependencies needed
for concrete mechanics; it must not depend on Flutter, application code, concrete
plugins, or provider-specific SDKs/protocols. See
[dependency rules](../../docs/architecture/dependency-rules.md).

Product owns `SessionId`/`RunId`. Public
[`adele_orchestration`](../orchestration/README.md) owns shared Run state,
invocation/interruption identities, model/proposal values, approval resolutions,
and context snapshots. Public [`adele_model_tool`](../model_tool/) owns tool
contracts, effects, progress, outcomes, and `collectToolExecution`. The kernel
reuses/reexports these values rather than defining competing models.

## Internal entrypoints

| Anchor | Responsibility |
| --- | --- |
| [`lib/agent_kernel.dart`](lib/agent_kernel.dart) | Internal package barrel, including reused public model-tool values. |
| [`lib/src/identifiers.dart`](lib/src/identifiers.dart) | Reexports shared product and orchestration identities. |
| [`lib/src/model.dart`](lib/src/model.dart) | `ModelPort` supplies the stream; `collectModelInvocation` checks invocation identity, collects output in order and requires an explicit terminal event. See the [collector tests](test/model_test.dart). |
| [`lib/src/tool.dart`](lib/src/tool.dart) | `ModelToolComposer`, `MaterializedToolSet` and `ToolInvocationResolver` retain exact executables and validate proposed arguments. See the [materialization, proposal and gate tests](test/tool_test.dart). |
| [`lib/src/run.dart`](lib/src/run.dart) | `AgentRun`, interruptions, `ToolPolicyGate`, single-start execution guards, and `RunJournal`. See the [Run and journal tests](test/run_test.dart). |

Tool execution context carries identities for correlation, not Environment
authority. Application adapters capture authorized facets outside the kernel.

`ToolPolicy.evaluate` may return a decision synchronously or asynchronously.
`ToolPolicyGate` awaits the decision before returning execution eligibility,
denial, or an approval request. Synchronous and asynchronous policy failures
preserve their cause and described effects as `ToolPolicyEvaluationFailed`,
distinct from `ToolEffectDescriptionFailed`.

## Journal

`RunJournal` records deterministic Run-local sequence numbers and supports
in-memory snapshots/suffix reads with asynchronous coalesced change notifications.
It is mechanics/test/projection infrastructure, not durable Run storage, canonical
strategy history, event sourcing, replay, or recovery.

The application's
[`RunActivityProjection`](../../app/lib/core/run_activity_projection.dart) supplies
the separate immutable public observation facade. Public consumers do not receive
internal events, executable objects, journal objects, or raw exception causes.
For what the application may retain or reopen, see [execution evidence](../../docs/architecture/execution-model/evidence.md).
It does not serialize the journal or reconstruct a live `AgentRun` from history.

## Validation

From the repository root, run the maintained focused target:

```sh
dart tools/adele.dart test --target agent_kernel
```

Cross-system composition and authority tests live under
[`app/test/core/`](../../app/test/core/); the public API packages test their own
contracts. See [development guidance](../../docs/development/README.md) for broader
validation.
