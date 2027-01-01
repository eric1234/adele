# Operation-scoped host calls

Role: Canonical architecture for access to host services during one operation.

For backend operations the admitting host captures canonical local authority and opens a fresh
`PluginHostInvocation` on the exact backend connection. Its opaque token grants
only the listed services for this operation; never persist it or reuse it on a
replacement. Neither a route, a plugin ID, nor transported Session, Task,
Run or Environment IDs grant authority. A lazily acquired facet must come from
the capture; validate its exact binding rather than looking up a substitute.

| Context | What it selects |
| --- | --- |
| `configurationContext` | Backend-local configured service state in one generation; no host authority. |
| `hostInvocationContext` | The host's explicit service allowlist for this operation on this connection. |
| `hostInfrastructureContext` | A separate [generation-scoped infrastructure grant](infrastructure-access.md), not execution authority. |

Settlement, cancellation, registration retirement or connection termination revokes
the grant. Revocation fences new calls and late replies; it does **not** undo a
write, prove a process stopped, or erase evidence. A missing acknowledgement is
not grounds for replay. The allowlist restricts host calls; it does not sandbox native code.
[ADR 0032](../../adr/0032-remote-backend-extensions-use-operation-scoped-host-services.md)
records why this is not general backend-to-host RPC.

## Contextual unary Capability invocation

A selected provider's ordinary channel carries no invocation authority. A trusted
host consumer can authorize **one unary call** with its `EnvironmentCapabilitySelection`,
expected service ID and generated client over `AdeleRequestChannel`; the app need
not import that client's contract. This native decision is separate from
[prepared frontend admission](capability-consumption.md#invoke-a-capability-for-the-panes-environment).

1. **Validate the selection.** Check the canonical Session's Environment association
   (no Task-primary fallback), both exact registrations, their live backend owners
   and connections, and the callable's service ID. Require its retained same-activation
   [sibling association or explicit Environment-bound declaration](provider-routing.md#environment-eligibility). Even an otherwise
   eligible [unowned native endpoint](../../../app/test/core/environment_capability_selection_test.dart)
   cannot authorize the call.
2. **Grant one service.** `invokeEnvironmentCapabilityWithRead` grants only
   `AuthorizedEnvironmentReadService`. `invokeEnvironmentCapabilityWithBufferedProcess`
   grants only buffered process, not read, shell or streaming; it additionally
   requires the selected Environment-bound callable's `bufferedProcess` opt-in.
   Missing permission fails without reselection. The forward request goes to the
   **callable's backend**. Its reverse request returns on that connection; the host
   uses the **Environment materialization that established eligibility**, possibly
   on a different backend. The Environment provider resolves paths and performs I/O;
   the callable gets no private root, native provider object, peer channel or wider
   grant. See [host admission](../../../app/lib/core/environment_capability_invocation.dart)
   and [buffered-process cases](../../../app/test/prepared_environment_buffered_process_integration_test.dart).
3. **Dispatch once.** The request-only channel binds the exact configured route
   and fresh invocation on the same connection. The [shared host](../../../packages/plugin_backend_host/lib/src/backend_host.dart)
   forwards `hostInvocationContext` only as unary envelope metadata. The
   [configuration router](../../../packages/contract/lib/adele_contract.dart) requires
   an opted-in `AdeleContextualUnaryDispatcher` and strips the metadata before
   generated dispatch. Ordinary routes reject it; contextual-only routes reject its
   absence. `AdeleContextualServiceDispatcher` [creates an implementation and dispatcher](../../../packages/plugin_backend_support/lib/adele_plugin_backend_support.dart)
   per request with an explicit `AdeleBackendOperationContext`, not a semantic method
   parameter, Zone or shared current token. Contexts can overlap; the backend owns
   concurrency in its shared state. The channel is not an `AdeleStreamChannel`:
   contextual stream opens fail without changing ordinary or reverse streaming.
4. **Check before publication.** Retirement of either registration or activation,
   or an observed enclosing lifetime, synchronously revokes the grant. Revalidate
   at reverse-service entry, on return, and before publishing success. Receipt of
   a successful or failed unary response closes the invocation before later frames;
   callback completion or failure also closes it, even if unused. Backend contexts
   expire on response or wrapper close, before asynchronous cleanup. Revocation
   need not interrupt an admitted unary call. The [AOT tests](../../../app/test/core/environment_capability_invocation_integration_test.dart)
   interleave Sessions and retire held reads; the [connection tests](../../../packages/plugin_runtime/test/backend_host_connection_test.dart)
   deliver a reverse request in the same batch as the terminal response.

## Reverse unary and streaming calls

Reverse requests and stream opens reuse the existing connection. The
[host](../../../packages/plugin_runtime/lib/src/backend_connection.dart) checks
context kind, token, generation and service; an infrastructure grant cannot stand
in for an invocation or vice versa. For bounded unary reads, mutations and orchestration calls, revocation
settles pending replies without waiting for host code. Queued dispatch still needs
a check at service entry.

A [streaming invocation](../../../packages/plugin_runtime/lib/src/extension_runtime.dart)
starts **on listen**. A reverse server stream (e.g. foreground process events) opens
lazily with one-item credit. Pause withholds credit, not revocation. Cancelling a
reverse subscription stops that stream only. Enclosing completion, first error,
cancellation or retirement revokes the invocation and cancels its streams, even
idle ones. A domain terminal item is not completion. Bounded transport cleanup
does not guarantee arbitrary producer interruption. See the [credit and cancellation tests](../../../packages/plugin_backend_support/test/host_request_multiplexer_test.dart).

## Remote orchestration strategies

Materialization creates backend state without an invocation. Start and approval
resume each get a **fresh** grant for the orchestration service on the captured Run
host. The execution route and snapshot/proposal handles identify retained state,
not authority. Handles survive a wait; the invocation cannot. A proposal is consumed
once. Only the host authorizes the real resolution for this resume: the reverse
call applies it once, without backend-selected approval fields.

The [remote adapter](../../../app/lib/core/remote_orchestration_host.dart) closes
the grant before accepting the reply. If reverse work is outstanding, it drains
that work and rejects the reply. Otherwise the reported state must match the
actual Run, **waiting or terminal**.
Failure, terminal settlement, explicit close or retirement releases backend state.
Release gets no grant; it neither resolves a waiting approval nor changes Run
evidence. If release is not acknowledged, cleanup closes that generation. The
[host tests](../../../app/test/core/remote_orchestration_host_test.dart) exercise
detached work, one-use approval and release failure; the [AOT strategy tests](../../../app/test/core/remote_orchestration_integration_test.dart)
follow a multi-proposal snapshot across a real approval wait.

**Native strategy postcondition gap.** `SessionOrchestrationRun._advance` in the
[native wrapper](../../../app/lib/core/orchestration_host.dart) disables host
execution on return and revalidates a nonterminal binding, but does not reject a
successful callback simply because the Run is still `created` or `running`.
The [native authority tests](../../../app/test/core/orchestration_authority_test.dart)
include a returned callback with detached model/tool work: close drains it and
the Run remains `running`. Callback completion alone does not establish settlement.

## Native single-file reads

The [Session catalog](../../../app/lib/core/model_tool_host.dart) binds a
`SingleFileReadTool` to its exact contribution and the same provider generation
as the other Session facets. Only [authorized dispatch](../execution-model/tools-and-authorization.md#execution-outcomes-and-uncertainty)
can issue a reader. The preflight context, recorded invocation, public executable
and Session service lookup cannot mint one. `./~/x` uses the workspace facet;
`~/x` and `/x` are distinct external requests in the selected Environment.

On listen, the [host adapter](../../../app/lib/core/model_tool_external_read.dart)
binds the reader to one request. It consumes the attempt before provider I/O,
validates the returned address and checks both bindings at use and settlement,
including errors. Only the selected provider resolves the address and enforces
isolation. Unsupported reads fail with `external_file_read_unavailable`.
No retry, fallback or replacement is authorized.

The grant lasts at most until stream completion, first failure, cancellation,
application interruption or retirement of either registration. A terminal tool
item alone is not closure. Revocation releases a waiting reader and fences late
replies without waiting for the provider or undoing admitted I/O. See the
[native Session tests](../../../app/test/core/model_tool_external_read_test.dart).
Ordinary Session file reads, inference context, frontend and contextual read
bridges remain workspace-only.

## Native single searches

The [Session catalog](../../../app/lib/core/model_tool_host.dart) lazily observes
one search profile for participating [native tools](../../../packages/model_tool/README.md#native-single-searches),
remote single-search exposures and their host bindings. Each binding retains
its operation, that observation, the exact tool registration and the same Session Environment materialization
as the other facets. A later description or catalog cannot change an approval.
The profile is not a grant. Parameterized search facets and reverse services remain
workspace-only.

Only [authorized dispatch](../execution-model/tools-and-authorization.md#execution-outcomes-and-uncertainty)
issues a no-argument callback. The [adapter](../../../app/lib/core/model_tool_search.dart)
reconstructs the request from the retained arguments, effects and binding, not
from a plugin request or target URI. Discovery uses `discoverFiles` only at the
workspace root, otherwise `discoverScopedFiles`. Content uses `searchContent`
with literal workspace components (including `~/sdk` for `./~/sdk`), otherwise
`searchExternalContent`. Only the provider resolves [the literal scope](../../../packages/environment/README.md#scoped-searches).
No missing extension, changed profile or failed attempt permits fallback.

Calling reserves the attempt before I/O. Listening checks both bindings and
starts one provider stream. A result stays provisional until scope, limit and context
checks, exactly one item, clean EOF and live bindings; failures also require
live bindings. The [enclosing lifetime](#native-single-file-reads) cancels even
an idle, paused or abandoned subscription and fences late replies without
waiting for provider cleanup. A terminal tool item does not end that lifetime.
See the [Session and cancellation tests](../../../app/test/core/model_tool_single_search_test.dart).

## Remote model tools

Materialization captures the exact contribution and coherent Session/Environment facets:
**declared dependencies, not grants**. Neither materialization, argument validation
nor effect description receives execution authority. Only execution after host
policy or approval gets that tool descriptor's validated subset: file read, search,
mutation, direct process and shell remain independent. An empty subset gets no token.
Continuations validate the retained bindings, never select by transported IDs.

**Single-file reads.** An exposure declares both `authorizedEnvironmentRead` and
`authorizedEnvironmentExternalFileRead` in `hostServices`. Only a descriptor
listing exactly those two dependencies once each in `executionHostServices` opts
in, as [stock `read_file`](../../../plugins/filesystem_tools/README.md#read-a-file) does.
Other descriptors can request their own subsets. The [adapter](../../../app/lib/core/remote_model_tool_host.dart)
implements `SingleFileReadTool` for the opted-in route, so the [same Session binding](#native-single-file-reads)
checks its frozen `path` and predicted target before policy. Allow and approved
Ask retain that decision through the execution-start checkpoint.

The two dependencies are **never granted together**. Workspace addresses, including
`./~/notes`, get only the workspace read service. Home and filesystem-root addresses
get only `AuthorizedEnvironmentExternalFileReadService.readExternalFile()`. Its
empty request cannot select a path or Environment. The execution-local dispatcher
forwards the host-issued reader, not a new attempt. An inconsistent or missing
grant fails before opening the invocation. The reader and the exact connection's
invocation must both be live; cancellation or retirement fences held replies even
when the stream is paused. See the [AOT Session cases](../../../app/test/core/remote_model_tool_external_read_cases.dart).

For shell, a read-only facet describes the selected Environment, not the host OS.
The backend receives immutable profile data, no token. Only `shell_unavailable`
means no profile, so direct tools can remain available; other failures propagate.
Each tool binding keeps its profile, neither durable nor shared across Sessions or
catalogs. Shell requires an uncertain process-execution effect. The host checks
the request against that profile; the [provider](../../../plugins/git/packages/backend/lib/src/foreground_process.dart)
checks its current selection before launch. A fresh catalog may capture a new
profile; an old catalog never refreshes it.

Direct process and shell [streams](../../../app/lib/core/model_tool_host.dart)
observe retirement of the exact provider registration. For either dependency,
retirement revokes the enclosing remote execution even before a reverse call,
while idle or paused, or between a terminal item and outer EOF.
See the [tool adapter](../../../app/lib/core/remote_model_tool_host.dart)
and [policy, profile drift, and retirement tests](../../../app/test/core/remote_model_tool_host_test.dart).

**Observed system programs and direct inspection.** An exposure may declare
`authorizedEnvironmentSystemProgram`, `authorizedEnvironmentPathInspection` or
both in `hostServices`. A descriptor can request either declared service or both
in `executionHostServices`, but no other services alongside them. Only [Run dispatch](../execution-model/tools-and-authorization.md#execution-outcomes-and-uncertainty)
on listen after Allow or approved Ask grants the requested subset, never catalog
discovery or the public `execute` method.

[Inspection](../../../packages/environment/README.md#direct-path-inspection) permits
one workspace metadata attempt per invocation, even on failure. It grants no
program, file content or directory enumeration. The tool chooses the literal
paths, exclusion and timing. Revocation fences replies, not native I/O.

Observation itself executes a program. This generic process permission does not
grant inspection. The trusted tool validates inputs, chooses safe literal
requests, describes their logical effect
and checks compatibility. Neither the workspace cwd nor the host's comparison
confines what the program can access.

On the captured Session binding, the program grant allows one bounded observation
and at most one launch attempt with the identical basename, ordered probe argv,
returned observation ID and `workingDirectory: null`. Failure spends the attempt.
The provider compares afresh before launch: on Git that means **two probe
executions** including the tool's observation, not a host re-probe or a stock
search discovery strategy. No refresh, retry or fallback.

Only the invocation that received a valid opening can stop that live handle,
even with byte credit withheld. Stop leaves the [original stream](../../../packages/environment/README.md#streamed-system-program-bytes)
open for pending bytes, diagnostics and actual exit through clean EOF. Completion,
failure or cancellation ends control. The same retirement and outer invocation
limits apply even when idle or paused; revocation fences late replies without
proving the child stopped. See the [compiled cases](../../../app/test/core/remote_model_tool_process_cases.dart).

**Single searches.** The exposure may declare either or both single-search
services alongside dependencies for other tools. Exactly one such service,
alone in `executionHostServices`, fixes the operation of a `SingleSearchTool`.
Even a workspace-root query gets only that service. The [remote adapter](../../../app/lib/core/remote_model_tool_host.dart)
uses the Session search facet for identity and retirement, not to grant its methods.
The exposure receives the catalog's shared `searchProfile`, including when it
also declares ordinary search. No search descriptor can bind without that profile.

The [same Session binding](#native-single-searches) validates the proposal and
effects and supplies the callback only at authorized dispatch. A fresh invocation
forwards it through `AuthorizedEnvironmentSingleFileDiscoveryService.discoverAuthorizedFiles()`
or `AuthorizedEnvironmentSingleContentSearchService.searchAuthorizedContent()`.
The empty request cannot change the query, switch operations or read a match.
Concurrent admission lets a competing open reach the same one-use guard while
the first is pending. Cancelling the reverse stream spends the attempt; outer
revocation cancels even abandoned work. See the [compiled Session cases](../../../app/test/core/remote_model_tool_single_search_cases.dart).

**Parameterized workspace search.** An exposure declaring `AuthorizedEnvironmentSearchService`
without single searches captures separate Session description and execution
facets. Materialization describes search once;
only `search_unavailable` means absence. The contribution decides which tools to
omit. The host rejects a search descriptor without a profile or with services
beyond search and separately declared file reads. Before policy it requires
exactly one certain `fileRead` effect, not command execution.

The service offers only file discovery and scoped content search without
surrounding lines. The host checks
the expected ID against the exact materialization's immutable observation; the
provider checks its live installation. Neither mismatch refreshes the catalog or
retries the call. Discovery and execution revalidate captured bindings at
settlement, including failures. The [native facet](../../../app/test/core/model_tool_search_host_test.dart)
publishes one bounded result only after clean provider EOF. Provider retirement
revokes the [enclosing remote invocation](../../../app/test/core/remote_model_tool_search_cases.dart)
even before a reverse call, while paused, or between a terminal tool item and
outer EOF. Cancellation requests cleanup without proving process termination.

**Native Environment settlement gap.** In the [native Environment facets](../../../app/lib/core/model_tool_host.dart),
`_SessionEnvironmentAuthority._perform` validates before workspace file reads and mutations
but does not recheck the binding after `await`. The original provider can return a
late result; no retargeting is involved. Shell discovery does recheck
in `finally` ([facet tests](../../../app/test/core/model_tool_host_test.dart)).
Remote tool and contextual unary adapters add settlement checks: the [remote `read_file` test](../../../app/test/core/remote_model_tool_integration_test.dart)
rejects a held read after Environment retirement.

## Remote inference sources

Inference sources are extensions, not selected Capability providers. The
[snapshot adapter](../../../app/lib/core/remote_inference_context_host.dart) used
by `AGENTS.md` grants only Session-bound Environment read. It acquires the facet
lazily from the host context, checks its Session, and validates its exact binding
on read settlement and before publishing instructions. Even `not_found` from a
retired provider is not authoritative absence. The Run-scoped path instead returns
instructions in one exact-generation preparation request, with no invocation token,
Environment, process, model-provider or tool grant. Infrastructure grants remain
separate. Reusing accepted data makes no backend call and renews no authority. See
[held-read and capture tests](../../../app/test/core/remote_inference_context_integration_test.dart)
and [inference preparation](../execution-model/inference.md#inference-preparation).

## Context-free Commands

A [remote Command](frontend-backend-access.md#remote-commands) gets a configured
route but **no invocation**, not even an empty one. Its already-admitted unary
completion therefore follows the Command's settlement rule, not contextual
Capability revocation.
