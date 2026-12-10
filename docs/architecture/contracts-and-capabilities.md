# Contracts and Capabilities

Role: Canonical architecture for typed transport, callable provider selection and host access. Implementation is partial; the focused guides distinguish accepted constraints from current enforcement.

A **contract** says what a call means and which values can cross the boundary.
A **Capability** lets a caller select a provider for compatible callable work.
A **grant** determines what the selected parties may do. Implementing a generated
service does not advertise it, advertising it does not select it, and selecting
it does not authorize access to the Session, Environment or credentials.

## Choose the mechanism

| Task | What the host binds | Read |
| --- | --- | --- |
| Change a typed call or stream | A client and dispatcher for an authored service; no provider selection is implied | [Transport contracts](#transport-contracts) |
| Discover or choose a callable provider | One live registration for the requested Capability and major; association can constrain the eligible set | [Provider selection](contracts-and-capabilities/provider-routing.md), [Environment eligibility](contracts-and-capabilities/provider-routing.md#environment-eligibility) or [Model Catalog](contracts-and-capabilities/provider-routing.md#model-catalog) |
| Advertise or replace a provider, or retire a configured route | An activation owns exact registrations; the backend separately owns the dispatchers and dependencies behind each route | [Publication and replacement](contracts-and-capabilities/publication-and-routing.md) or [configured routes](contracts-and-capabilities/publication-and-routing.md#configured-routes) |
| Call a peer from a prepared backend | A declared context-free, unary consumer grant for that generation and a bounded handle to its selected provider | [Backend consumer](contracts-and-capabilities/capability-consumption.md#call-a-peer-from-a-prepared-backend) |
| Call from a pane or field editor | A presentation-local handle to the selected provider, or a separate declaration and capture of an exact associated pair | [Frontend consumer](contracts-and-capabilities/capability-consumption.md#call-a-provider-from-a-main-content-pane) or [associated field editor](contracts-and-capabilities/capability-consumption.md#capture-an-associated-provider-in-a-field-editor) |
| Invoke an Environment-bound Capability from a pane | The canonical Session's Environment and eligible provider, with a separate read or buffered-process grant for each request | [Contextual consumption](contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment) |
| Give a frontend surface or finite operation access to **its own** backend | An allowlisted service of the exact prepared installation and generation, not a ranked Capability provider | [Owning-backend grants](contracts-and-capabilities/frontend-backend-access.md), including [Session Commands](contracts-and-capabilities/frontend-backend-access.md#prepared-session-commands) |
| Let an admitted remote operation call back into the host | An opaque invocation context, the exact backend and registration, captured local objects and permitted host services | [Operation authority](contracts-and-capabilities/operation-authority.md) |
| Use host infrastructure outside a Run | A host-installed service on one actual connection and generation; each service checks its own admissions | [Infrastructure grants](contracts-and-capabilities/infrastructure-access.md) or [Project storage](contracts-and-capabilities/infrastructure-access.md#project-relational-storage) |
| Read a credential or perform a managed mutation | A grant for the captured installation, record and slot; observation alone cannot authorize rotation | [Manual reads](contracts-and-capabilities/credential-access.md#reading-a-manual-slot) or [managed reservations](contracts-and-capabilities/credential-access.md#managed-observations-and-reservations) |

## Transport contracts

Author the annotated service, values and declared failures in the package that
owns their meaning. The declarations are authoritative; generated artifacts
implement them. A received value is **reconstructed**, not a shared Dart object
or a proxy for the sender's state. Prefer immutable snapshots; reconstruction
does not itself make an authored type deeply immutable.

The generated client encodes arguments, calls its channel and decodes the
response or stream. The dispatcher validates and routes an admitted request to
the service implementation and returns its result or failure. Codecs validate
and reconstruct transported values on each side. The runtime owns connections,
framing and correlation. A caller handles the service's typed outcomes, not
ports, subscription IDs or a raw backend exception. A declared domain failure,
a malformed transported value and disappearance of the owning generation are
different outcomes.

Lightweight declarations do not depend on the generator or host. Native
generated parts are local derived artifacts, not source to edit or commit. The
interpreted frontend client can be generated from the *same* declaration for
the supported subset of value and method shapes; it is not a second contract.
For an actual change, go straight to:

- [Configured declaration libraries](../../contract_codegen.yaml) and the [annotations and channel interfaces](../../packages/contract/lib/adele_contract.dart) for the authored boundary.
- [`ContractGenerator`](../../packages/contract_codegen/lib/src/contract_generator.dart), the [eval client emitter](../../packages/contract_codegen/lib/src/eval_client_emitter.dart) and [generator tests](../../packages/contract_codegen/test/) for exact grammar, validation and generated behavior.
- [Artifact generation](../development/toolchain.md#generated-contract-artifacts) for the build procedure; [ADR 0013](../adr/0013-contract-declarations-and-generation-are-separate.md) for the declaration/tooling split.

### Admission and settlement

- **Unary:** one request yields one response or failure. There is no general unary cancellation API or implied deadline. Refusing publication of a late result is not cancellation of work already admitted.
- **Server streaming:** obtaining the stream does not open a call. On listen the runtime checks the captured connection; a second listen is rejected. Items arrive in order. Pause limits producer advancement without retracting work already granted. Cancellation acts on the exact subscription and waits for its transport cleanup, not arbitrary native work. Connection loss is not a successful domain outcome. A replacement never inherits the stream.
- **Scheduling:** native generated dispatchers serialize ordinary unary calls and stream opening by default. A service owner can explicitly opt into concurrent admission and must supply the necessary domain guards, for example against overlapping work in one Session. This is not new wire behavior, a general scheduler or an expansion of authority. Credit and cancellation for an open stream bypass ordinary admission in either mode.
- **Shutdown:** dispatcher close fences new work and drains admitted operations and stream cleanup. It does not interrupt arbitrary unary work. Conversely a domain terminal item can arrive while its subscription still needs credit, cancellation or transport termination. Neither stream EOF nor transport teardown proves a successful domain outcome; a contract that requires a semantic terminal result must account for its absence. Owners remain responsible for settling their resources.

See the [dispatcher admission tests](../../packages/contract_codegen/test/contract_generator_admission_test.dart), [streaming integration test](../../plugins/scripted_model/packages/backend/test/backend_host_streaming_integration_test.dart) and [streaming decision](../adr/0023-generated-server-streaming-and-cancellation.md). Explicit reverse host-service channels do not make transport symmetric RPC. There are no arbitrary callbacks or remote objects, client streaming, or bidirectional streams.

### Transport version policy

The [runtime/shared-host protocol](../../packages/plugin_runtime/lib/src/backend_host_protocol.dart)
and [host/plugin-backend protocol](../../packages/contract/lib/adele_contract.dart)
require exact version matches. Before first release, wire changes may keep
version 1: rebuild runtime, host and prepared backends coherently. Equal version
numbers do not promise compatibility between old development artifacts. Bump
transport versions when released artifacts establish a compatibility boundary.
Capability majors describe semantic compatibility; installed-manifest schema
versions describe prepared metadata. Neither is a transport version.

## Selection, identity and authority

A typed **Extension Point** defines how contributions compose. Callable
Capabilities specialize that model for one-shot Actions or sustained Services;
these roles are not synonyms for unary or streaming transport. An Event reports
a fact, not work to delegate to a provider (there is no general Event bus).
Commands, strategies and presentation contributions follow their own
[composition rules](plugin-system.md#recursive-typed-extension-points).

A **semantic provider ID** names an alternative that can be discovered or
selected again. Zero, one or several providers may match the exact Capability
major. Default choice belongs to the host; an explicit selection must fail if
unavailable. **Resolution** captures a particular registration occurrence, not
a standing query. Retirement fences new use of that binding; neither a same-ID
replacement nor a still-open low-level channel restores it. Validate the capture
at the admission and settlement points required by the operation. Whether an
already-admitted result can still be accepted depends on that operation, not
just on the provider ID.

A **configuration record** persists independently of activation. A **configured
instance** is the logical account, endpoint or provider represented by
configuration; several can share one backend. A **configuration context** is
instead a live backend-local route to particular service state on one connection.
The host routes to the captured context and service, not to an account named by
the payload. Refreshing an account can preserve its record and provider IDs
while giving fresh selections new registrations and a new route. Existing Runs
do not migrate. Neither provider ID nor configuration
context is a credential or a grant to read one. [Configuration architecture](profiles-and-configuration/configured-instances.md#configured-instances-and-provider-selection)
owns the persistent instance and its application.

When a call needs **host authority**, the host binds permission to the actor
and local context it has actually captured. An invocation context lasts only
for its operation; a separately installed infrastructure service can outlive
individual calls but not its backend generation. Neither a caller-supplied ID,
a configured route, a service declaration nor mere possession of a generated
client creates either grant. Use the [mechanism table](#choose-the-mechanism)
to find the admission, revocation and late-result rules for the call in question.
