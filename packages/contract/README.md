# ADELE Contract

`adele_contract` is an experimental public, pure-Dart package imported by
plugin contract source. It provides declaration annotations, the
transport-neutral `AdeleRequestChannel` and `AdeleStreamChannel`, abstract `AdeleRemoteFailure` boundary
with an optional declared failure type identifier, and
`AdeleProtocolException` for malformed generated-protocol values.

Public [`AdeleCapabilityExposure`](lib/adele_contract.dart) defines and validates
optional backend-ready `capabilityExposures`. Plugin identity belongs to the
installation/connection, not this value; an omitted list means zero capabilities.
Its optional `association` is an `AdeleProviderAssociation`, serialized as exactly
`capabilityId`, positive `capabilityMajorVersion`, and `providerId`. Omitting it
preserves unassociated behavior; explicit null, missing/extra nested fields, and
invalid identities fail parsing. It names one same-activation sibling contribution,
not a connection, configuration route, live registration handle, or authority token.
The runtime validates ownership and captures the exact registration; the declaration
alone is not eligibility evidence. See
[provider associations](../../docs/architecture/contracts-and-capabilities/provider-routing.md#provider-associations).
The separate `environmentBound` boolean defaults to false; null and nonboolean
wire values are rejected. True opts into host-supplied Environment context without
naming an Environment provider and is mutually exclusive with `association`.
`toMap()` omits false, preserving existing default advertisements. This declaration
does not grant reads or other services, and is not a claim of universal Environment
compatibility. Runtime retains it against the exact provider registration.
The default-empty `environmentHostServices` list uses only
`AdeleEnvironmentHostService.read` and `.bufferedProcess`, encoded as `read` and
`bufferedProcess` strings. Unknown values, malformed lists, and duplicates are
rejected. Buffered process eligibility requires `environmentBound: true`.
The immutable declaration requests eligibility, never authority; runtime checks
it on the exact live registration. Existing Environment-read admission remains
unchanged without this new declaration. Process admission requires its explicit
entry and a separate host authorization decision.
`AdeleExtensionExposure` defines optional ready `extensionExposures`, with
exactly `extensionPointId`, `extensionId`, `serviceId`, `configurationContext`, and
`metadata`. Unknown keys are rejected; metadata is recursively copied into
immutable JSON-compatible containers. It has no PluginId or priority, and omission
means zero extensions. Point-specific metadata validation belongs to host adapters.
Extension metadata and reverse-request payloads also enforce
`adelePluginBackendJsonMaxNodes` before copying or encoding. The budget counts
every expanded visit to shared containers, preventing compact acyclic graphs from
causing exponential host-side expansion. Other JSON snapshot callers enforce a
node budget only when they supply `maxNodes`.
`toMap()` reifies immutable metadata into plain sendable containers for separate
AOT isolate groups without changing the immutable public value.
This is ready-handshake metadata, not an installed manifest, generated semantic
method payload, active registry, or host-call authorization. Exact exposure fields
and validation belong to `AdeleCapabilityExposure` and `AdeleExtensionExposure` in
[`lib/adele_contract.dart`](lib/adele_contract.dart), covered by
[`test/adele_contract_test.dart`](test/adele_contract_test.dart). Registration and
rollback mechanics belong to [`plugin_runtime`](../plugin_runtime/README.md#ready-registrations).
The cross-system advertisement boundary is defined in
[From readiness to registration](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#from-readiness-to-registration).

`adelePluginBackendProtocolVersion` is 1, as is the internal shared-host protocol
version. Before the first release, unstable wire changes may retain that version;
artifacts require exact protocol-version matching and a coherent runtime/host/backend
rebuild, with no compatibility for prior development artifacts. Increments apply
only when released artifacts establish a compatibility boundary. See the
[transport version policy](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy).
Generated unary and server-streaming clients use operation-scoped host
channels supplied by public `adele_plugin_backend_support`, whose `bind` returns
an `AdeleStreamChannel` supporting both shapes. This contract package does not own
the multiplexer, host authorization, or runtime adapter registry. Prepared host
and backend artifacts must be rebuilt together; installed manifests remain version
1. Client/bidirectional streaming, ambient callbacks, and general symmetric RPC
are not implemented.

Generated clients use `AdeleProtocolException` for local request preflight and
malformed responses. Generated dispatchers classify malformed request values as
`invalid_request`; constructor failures are opaque at both boundaries, including
when a contract constructor itself throws `AdeleProtocolException`.

`AdeleConfigurationContextRouter` accepts optional top-level
`hostInvocationContext` metadata only for unary requests whose dispatcher
explicitly implements `AdeleContextualUnaryDispatcher`. The field must be a
nonempty string; explicit null, streams, stream controls, and ordinary dispatchers
reject it. The router removes configuration, service, and invocation metadata
before `handleContextual(command, hostInvocationContext, send)`, leaving the
generated envelope and semantic payload unchanged. Context-free dispatchers keep
their existing behavior. The concrete operation-local adapter and host-call
channel live in [`plugin_backend_support`](../plugin_backend_support/README.md),
not generated contract code.

`registerContext(services: ...)` adds an immutable service-map snapshot and returns
an `AdeleConfigurationContextRegistration` with an opaque `configurationContext`
and idempotent `retire()`. Generated contexts are monotonically allocated within
the router, skip constructor-provided identities, and never reuse retired
identities; removal does not retain a growing tombstone collection. Dynamic
service IDs use the existing service-ID grammar, and allocated contexts respect
the existing context bounds. Each dynamic dispatcher must be uniquely owned,
including across active or draining routes. Static constructor routes keep their
existing snapshot and dispatcher-sharing behavior.

Retirement synchronously fences new requests and stream opens. Admitted calls keep
their exact dispatcher, and existing streams retain credit/cancel routing even
after a replacement is registered. Dispatchers close only after their handler
futures and transport stream lifetimes settle; a model/domain terminal payload is
not transport termination, and a sent cancellation terminal alone does not imply
handler cleanup is complete. Retired route/dispatcher bookkeeping is removed after
cleanup. A backend must keep receiving transport controls while awaiting retirement;
an unresponsive unary handler or an uncancelled paused stream can keep it pending.
Plugin-owned dependencies may be released after `retire()` settles, not when the
route is first fenced. Replacement always requires a fresh registration, never
mutation of an existing route.

Router `close()` is separate shutdown behavior: it synchronously fences additions
and admission, invokes every owned dispatcher's close (once, including draining
routes), and waits for dispatcher and handler cleanup. Generated dispatchers cancel
streams on close; shutdown does not wait for normal transport EOF first. Both close
and retirement memoize their result, including cleanup failures. Focused lifecycle
coverage is in [`test/configuration_context_router_test.dart`](test/configuration_context_router_test.dart).

Phase II contract source is an intentionally constrained IDL embedded in Dart,
not arbitrary Dart API source. Every schema-participating declaration and member
uses a public ASCII identifier matching `[A-Za-z][A-Za-z0-9_]*`; private,
dollar-prefixed, and non-ASCII schema names are rejected. These restrictions may
remain permanent and should only be relaxed for a concrete contract use case.

## Contract source rules

Every contract library imports
`package:adele_contract/adele_contract.dart` exactly once in canonical form:
unprefixed, unconditional, and without `show` or `hide`. It imports
`package:adele_plugin_api/adele_plugin_api.dart` in that same canonical form
exactly when the extracted transported schema uses `ResourceRef`. A prefixed
plugin API import does not require the canonical import when `ResourceRef` is
absent.

Every additional import from either ADELE package must have a prefix. This
includes a second import of either canonical URI with `show` or `hide`, as well
as imports of another library within those packages. Every unrelated import must
also have a prefix. Any conditional import whose default or configured URI is
within `adele_contract` or `adele_plugin_api` is rejected, whether prefixed or
not.

Generated unqualified ADELE names and SDK names are reserved against all
top-level declarations and import prefixes. This includes the annotation and
transport surface, generated clients and dispatchers, codec helpers, `String`,
`bool`, `int`, `double`, `List`, `Map`, `Uri`, `Object`, `Future`, `Stream`, and
`Exception`. `ResourceRef` and its codec helper names are reserved only when the
extracted schema uses `ResourceRef`. All derived generated identifiers and every
unconditional or conditional top-level declaration share the same collision
namespace.

Transported SDK types are recognized by semantic declaration identity, not by
name: core types must resolve to `dart:core`, and the outer service return
`Future` or `Stream` must resolve to `dart:async`. `ResourceRef` must resolve to the
canonical plugin API declaration. Same-named local, imported, or prefixed
lookalikes are unsupported. Typedefs and other analyzer aliases are rejected at
every transported type position, including aliases nested in nullable values or
lists and an alias for the outer `Future` or `Stream`; aliases unused by the schema remain
allowed.

Each service method is abstract, non-static, non-operator, and returns
`Future<T>` or `Stream<T>`. Parameters must be explicitly typed, required positional
parameters; optional, named, covariant, initializing-formal, super-formal,
function-typed, stream-typed, and implicitly dynamic parameters are rejected.
Streaming is server-only; `Stream<void>`, nested streams, client streaming, and
bidirectional streaming are unsupported. Wildcard or otherwise unnamed parameters are unsupported
because every transported parameter requires a stable schema name.

Generator failures are reported as `ContractDiagnostic` values with the source
path and one-based line and column. Diagnostics are attached to the most precise
relevant declaration or type node: imports, annotations, services, methods,
parameters, fields, constructors, enums, and enum values retain their own source
locations; whole-library constraints point at the compilation unit.

## Dependencies

Allowed dependencies are small, platform-neutral public packages required by
actual contract declarations. Flutter, analyzer internals, compiler packages,
`build_runner`, internal host packages, and plugin implementations are
prohibited.

## Deferred

The Phase II annotations cover unary and server-streaming services and immutable
values. Annotated values use one unnamed generative constructor with non-late
final fields. Each field normally has a same-name required named field-formal
parameter of exactly the field's type. Two collection-snapshot forms also permit
ordinary (non-field-formal) parameters, still required named and matching the
field's name and exact type:

- A `List<T>` field may use a direct SDK `List.unmodifiable` initializer, such as
  `List<T>.unmodifiable(parameter)`.
- A canonical `Map<String, Object?>` field may use the unqualified canonical
  `adeleSnapshotJsonMap(parameter)` from `adele_contract`.

Each field initializer must be that snapshot expression with the corresponding
bare parameter as its sole argument. Arbitrary helpers, casts, reordered
collection inputs, and different or additional arguments do not qualify. Other
fields remain field-formal.

Recursive annotated value schemas are rejected. JSON-compatible maps reject
active-path identity cycles and nesting deeper than 64 containers. Actions,
client/bidirectional streaming, replay, typed handles, compatibility policy,
and general schema evolution remain deferred. Serialization and
generation do not belong here; the separate internal
[`contract_codegen`](../contract_codegen/README.md) package owns them.

Annotated declarations and `part '<basename>.g.dart';` remain authored source.
Native generated siblings are derived, Git-ignored local artifacts, not committed
source. See the [toolchain workflow](../../docs/development/toolchain.md#generated-contract-artifacts)
for materialization before native compilation, bootstrap for IDE/direct tool use,
read-only freshness checking, and narrow cleanup.
