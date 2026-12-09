# Prepared Capability consumption

Role: Accepted architecture for selecting and invoking a callable Capability from a prepared plugin.

Choose the grant by **who is calling and what the provider needs**. A backend
generation or a mounted Main Content pane can call a public provider without a
Session context. A field editor can call only the declared associate of an
observed provider. A pane whose provider needs the Session's Environment must
use a separate contextual grant. None is [owning-backend access](frontend-backend-access.md#own-backend-frontend-requests),
which routes to a service at the consumer's own installation without selecting a
Capability. None implements transport for arbitrary Extension Points.

The [prepared catalog declarations](../../../packages/plugin_runtime/lib/src/prepared_plugin_catalog.dart)
default to no access. Declaring a consumer does not advertise a provider, make
one a startup dependency, activate a missing plugin, or supply a built-in
substitute. Discovery returns metadata, not authority to call. Resolution
captures a registration and its service route, not just a Provider ID. Payload
fields cannot override the backend connection, configuration context or service.
Calling a replacement requires fresh resolution. The consumer uses its own generated
client; the application need not import the semantic contract or decode its DTOs.

## Call a peer from a prepared backend

A native AOT backend declares exact Capability ID/major pairs in
`consumesCapabilities`. Its [`AdeleCapabilityConsumer`](../../../packages/plugin_backend_support/lib/adele_capability_consumer.dart)
uses the consumer generation's [infrastructure grant](infrastructure-access.md), not a
frontend or a direct peer port. Discovery lists compatible peer backends in
registry order. Resolution applies ordinary exact-major selection (default or
explicit Provider ID), then checks the expected generated service and the
**actual peer activation's ownership** of that registration and configured
connection. Matching plugin/provider IDs or a copied endpoint is not proof.
An absent provider is a normal unavailable result. Selecting the consumer itself,
an in-process provider or an incompatible target fails without trying a runner-up.

Each generation can retain a bounded number of opaque, **unary-only** handles.
A handle's request channel admits generated method identities in the captured service's
namespace, never private services or lifecycle controls. Structured values and
declared failures cross the boundary; unexpected failures do not expose native
diagnostics. No enclosing operation's authority travels with the request: the
provider gets no host token, canonical Session/Environment, execution or approval
grant. It retains only access established separately. These are host API checks,
not an OS sandbox for native code.

Each call checks the retained registration. Its retirement prevents another call
but allows an admitted result to settle on the original live transport. Explicitly
release unused handles: release or consumer-generation retirement blocks new
calls **and** late publication, not provider effects already admitted. Termination
can fail pending work. See [`BackendCapabilityHost`](../../../app/lib/core/backend_capability_host.dart)
and its [provenance and retirement tests](../../../app/test/core/backend_capability_host_test.dart).

Call **after ready**. The shared host serializes lifecycle commands; initialization
and shutdown must not wait for new peer work. Release and independent peer calls
must remain admissible while a unary request is pending, and the backend must
keep receiving host responses while awaiting forward dispatch. This is not
general symmetric RPC: recursive or cyclic peer composition is unsupported.
There is no general unary deadline or deadlock guarantee. A cycle or unresponsive
provider can leave a call pending indefinitely while connections and grants live;
releasing a handle is not cancellation.

## Call a provider from a Main Content pane

A mounted pane declares exact ID/major pairs in `capabilities`. This grant
belongs to the **presentation**, not its artifact, initializer, input action or
finite operation. The [public bridge](../../../packages/ui/lib/capability_bridge.dart)
uses ordinary registry discovery and resolution. It checks the selected endpoint
for the expected generated service and supported request channel; neither a
missing explicit provider nor an incompatible default triggers fallback to
another provider or decoder. Its `AdeleStreamChannel` facade serves the pane's
generated client. Handles are bounded per presentation and cannot be shared.
The evaluator receives structured results or safe failure, not native exceptions,
diagnostics or arbitrary Dart objects. No Session, Environment, storage, process,
execution or approval grant is attached, not even an empty invocation token.

| Event | Consequence for this handle |
| --- | --- |
| Exact provider registration retires | No new calls. An admitted unary call may finish on the original transport if the handle and presentation remain live; backend termination can instead fail it. |
| Provider retires during stream observation | Streams open on listen and support pause, resume and cancellation. Retirement cancels even idle or paused observations and prevents queued items from reaching the pane. |
| Handle released | New admission and late delivery stop for that handle; its observations are disposed. Independently owned backend work is not rolled back. |
| Pane departs, presentation is replaced, or frontend retires | All handles for that presentation lose access. A new presentation cannot receive its results, even if all semantic IDs match. |

See the [presentation bridge](../../../app/lib/frontend/capability_access_bridge.dart)
and [unary and stream lifetime tests](../../../app/test/capability_access_bridge_test.dart).

## Capture an associated provider in a field editor

A `settingsFieldEditor` needs an exact `observe` / `invokeAssociated` pair:
each side names a Capability ID, major and generated service. Observation returns
provider IDs and display names without retaining a handle. It grants neither a
call to the observed service, direct lookup of the associated service, nor access
to the editor's own backend. No sibling presentation inherits the pair.

Capture requires **one** callable explicitly associated with the exact observed
registration by its actual backend owner. Ranking does not break ambiguity.
The handle retains both registrations and their generation and permits unary calls
only to the associate. Unlike ordinary unary settlement, the pair must still be
unique and live at admission, at settlement **and when accepting a previously
offered choice**. A same-ID replacement cannot make the old choice valid.
Dismissal releases the browser's captures; unmounting or revoking the editor
ends its access, not work already admitted. See the [associated capture and
stale-choice tests](../../../app/test/associated_capability_access_bridge_test.dart).

## Invoke a Capability for the pane's Environment

Only a mounted prepared Main Content pane may use the [contextual bridge](../../../packages/ui/lib/environment_capability_bridge.dart).
Its two default-empty ID/major allowlists admit **semantic unary requests**, not
direct host services. Read, buffered-process, context-free, owning-backend and
execution grants are independent: having one never implies another. A declaration
is not user consent or an OS sandbox. Initializers, input actions, finite
operations and background code do not inherit the pane's grants.

| Pane declaration | What the selected callable may receive for one request |
| --- | --- |
| `environmentReadCapabilities` | Authorized reads from the captured Environment; no mutation or process service. |
| `environmentBufferedProcessCapabilities` | Only the authorized buffered-process service, and only if the selected Environment-bound callable explicitly permits `bufferedProcess`. No read service, foreground stream or terminal. |

Each explicit resolution captures the mounted pane's canonical Session and its
actual Environment **before** asynchronous provider work. Task primary, later
navigation and caller-supplied IDs cannot select a different Environment. Apply
the [Environment eligibility rules](provider-routing.md#environment-eligibility):
an explicit ID must be eligible; by default, eligible siblings take precedence
in registry order, otherwise exactly one independent provider is required.
Check the expected generated service and, for a process request, the selected
provider's permission **after selection**: a sibling lacking permission cannot
be replaced with an independent provider. A missing provider or unsupported
process service does not authorize local execution.

The request-only handle retains the exact callable, Environment materialization,
both registrations and their backend generations. It retains **eligibility, not
authority**; pending resolutions count toward the presentation's handle bound.
Each request gets a fresh operation grant of its one kind, even for concurrent
calls on the same handle. The interpreted pane gets neither a host token nor a
generic filesystem or process API. The callable may run on a different backend
from the Environment provider; neither needs the other's implementation. See
[contextual unary invocation](operation-authority.md#contextual-unary-capability-invocation) for service mediation and
reverse transport.

Success or failure ends that request's grant. Handle release, presentation loss
(including departure, replacement, frontend retirement or shutdown), or retirement
of either captured registration or backend synchronously revokes affected grants
before asynchronous cleanup. New calls and late successful results are rejected;
no result can move to a new presentation. Revocation neither stops an already
started command nor proves it left the Environment unchanged. Do not automatically
retry effects. See the [contextual handle implementation](../../../app/lib/frontend/environment_capability_access_bridge.dart)
and [concurrent grant and retirement tests](../../../app/test/core/environment_capability_invocation_integration_test.dart).

## Inspect changes and approve a displayed selection

Diff owns [two separate public contracts](../../../plugins/diff_viewer/packages/contract/lib/diff_viewer_contract.dart).
Its pane independently declares each Capability for contextual buffered-process
access. Git implements them as independent Environment-bound providers, not
associates of a particular Worktree provider. Only the selected callable receives
the process grant. The pane cannot supply a repository, branch, baseline or
Environment selector, and the application does not interpret review data.

**Inspect.** `ChangeSetSourceService` returns a bounded, immutable snapshot for
the requested scope in one provider call. The provider preserves change layers;
Task comparison uses the selected Environment's retained baseline. A missing
baseline fails that scope, not the others. Incomplete or unsupported inspection
cannot be presented as a clean result. See [baseline ownership](../../../plugins/git/packages/backend/lib/src/git_persisted_change_set_source.dart)
and [snapshot semantics](../../../plugins/git/README.md#changesetsource).

**Approve or unapprove.** `ReviewApprovalHandlerService` requires its own live
access and an explicit action on a provider-certified selection in the displayed
layer. The opaque revision is a freshness precondition, not authority. A hunk
selection retains the exact path and hunk index; a whole file or whole layer has
its own revision, never inferred from eligible hunks or files. Committed changes
and conflicts are not staged approval targets. Missing approval access does not
disable inspection. Git targets its own index, not working files, the Task baseline
or a host approval database. On confirmed success, read a fresh snapshot; do not
move rows optimistically. On unconfirmed settlement, invalidate the old selections
and require a deliberate refresh, not a retry of the write. Scope changes and
release fence late results, not admitted index changes. See [Diff's presentation
and recovery](../../../plugins/diff_viewer/README.md#presentation), [Git's handler](../../../plugins/git/packages/backend/lib/src/git_portable_review_approval.dart)
and the [independent Environment interaction tests](../../../app/plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart).
