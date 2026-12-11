# ADELE Contract

`adele_contract` is the experimental public, pure-Dart library for declaring
typed plugin calls. Import [`package:adele_contract/adele_contract.dart`](lib/adele_contract.dart)
in the package that owns the service's meaning. It supplies annotations,
channel and dispatcher interfaces, and backend readiness and routing types.
It does not generate codecs, open connections, register providers, or authorize
calls. Analyzer and compiler dependencies belong in the [generator](../contract_codegen/README.md),
not in a plugin's runtime dependencies. See [transport contracts](../../docs/architecture/contracts-and-capabilities.md#transport-contracts).

## Author a contract

Start with [`WorkspaceDemoService.listDirectory`](../../plugins/workspace_demo/packages/contract/lib/workspace_demo_contract.dart).
It shows a typed parameter, a result containing a list of local values, a local
enum, and a declared failure. Its [client test](../../plugins/workspace_demo/packages/contract/test/generated_client_test.dart)
checks the stable method ID, reconstructed values, malformed responses and
failure identity; the [dispatcher test](../../plugins/workspace_demo/packages/backend/test/wire_dispatcher_test.dart)
checks the other end of the same call. For server streaming, compare
[`ModelProviderService.invoke`](../model_provider/lib/adele_model_provider.dart)
with its [stream and event tests](../model_provider/test/model_provider_test.dart).

1. **Declare the service in one library.** Use one or more non-generic
   `@AdeleService('id')` abstract interface classes, each with at least one
   `@AdeleMethod('name')` abstract instance method. Use explicitly typed,
   required positional parameters with names. No accessors, operators, generic
   methods or covariant parameters. Return `Future<T>` (including `Future<void>`) or
   `Stream<T>` with a non-void item type. Streams are results, not arguments or
   nested values; there is no client or bidirectional streaming.
2. **Choose transported values.** Use `String`, `bool`, `int`, finite `double`,
   `Uri` with a scheme, canonical plugin-API `ResourceRef`, local enums or
   `@AdeleValue` classes, lists of supported types, nullable forms, and
   `Map<String, Object?>` with recursively JSON-compatible content. Aliases,
   same-named lookalikes, imported DTOs/enums and recursive value schemas are
   not supported. An interpreted client supports a [smaller set](../contract_codegen/README.md#interpreted-client).
3. **Make values reconstructible.** Use `@AdeleValue('id')` on a non-generic
   final class that extends only `Object` and has no mixins or interfaces.
   Give it non-late final instance fields and one unnamed generative constructor
   with same-name, exact-type, required named field-formals. For a list or JSON
   map, a same-name ordinary parameter may instead feed the field directly via
   `List<T>.unmodifiable(parameter)` or `adeleSnapshotJsonMap(parameter)`.
   A final field alone does not snapshot caller-owned data. Every wire key is
   required even when its value may be null; unknown keys are rejected.
4. **Name the boundary.** Service, value and failure IDs are unique within the
   library; method names on the wire are scoped to their service. `@AdeleField`
   can override the wire name of a value field or method parameter; otherwise
   its Dart name is used. Wire IDs use alphanumeric segments separated by a
   single `.`, `-` or `_`. Schema identifiers are public ASCII Dart names
   matching `[A-Za-z][A-Za-z0-9_]*`. Keep top-level names and import prefixes
   clear of generated clients, dispatchers, codec helpers and reserved SDK names.
5. **Configure the source, not the output.** Import the contract library once
   in canonical form: unprefixed, unconditional, without `show` or `hide`.
   Transporting `ResourceRef` also requires a canonical unprefixed import of
   `package:adele_plugin_api/adele_plugin_api.dart`. Without `ResourceRef` this
   import is optional. Prefix all additional imports; conditional imports
   involving either ADELE package are rejected. Keep the
   single `part '<source-basename>.g.dart';` directive, list the source in
   [`contract_codegen.yaml`](../../contract_codegen.yaml), and add an exact
   [ignore entry](../../.gitignore) for its sibling. Follow the [generation workflow](../../docs/development/toolchain.md#generated-contract-artifacts)
   to materialize or check it; never edit or commit the generated part.

## Calls and failures

A native generated client sends method IDs and structured arguments through
`AdeleRequestChannel`; streaming also needs `AdeleStreamChannel`. The generated
`AdeleBackendDispatcher` implementation validates the request, invokes the
service, then encodes the result. The service owns domain outcomes; it need
not declare an exception just because the channel can fail.

| Boundary | What to expect |
| --- | --- |
| Declared domain failure | `@AdeleFailure('id')` marks a final `Exception` class with one unnamed generative constructor: required named `String` field-formals for `code` and `message`, and a named `Map<String, Object?>` field-formal for `details`. A native client reconstructs the matching type; an `AdeleRemoteFailure` with no matching `declaredFailureType` propagates unchanged. |
| Invalid wire value | Client preflight and response/item decoding report `AdeleProtocolException`. Malformed request envelopes or arguments are rejected as `invalid_request` before service invocation. Value and declared-failure constructor errors are contained, not returned as raw exceptions. |
| Backend implementation failure | An unexpected service exception becomes an opaque `internal_error`, not an invalid request. Invalid encoded results, stream items or declared-failure details become `backend_contract_violation`. See the [service validation tests](../contract_codegen/test/contract_generator_service_validation_test.dart). |

## Readiness and configured dispatch

`AdeleCapabilityExposure` and `AdeleExtensionExposure` describe a backend
generation's **ready advertisement**, not an installed manifest or an active
registration. An omitted list advertises none of that kind. Identity of the
plugin comes from its connection. A capability can name a same-activation
sibling via `AdeleProviderAssociation` **or** opt into `environmentBound`;
neither grants access. `environmentHostServices` declares service opt-ins;
`bufferedProcess` requires Environment binding and separate host authorization.
Extension metadata is snapshotted as bounded immutable JSON and sent as plain
containers. See the [public parsers and validators](lib/adele_contract.dart),
[exposure and JSON snapshot tests](test/adele_contract_test.dart), and
[how the host registers an advertisement](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#from-readiness-to-registration).
`adelePluginBackendProtocolVersion` identifies the host/backend wire protocol,
not a Capability major or manifest version; see the [exact-match rebuild policy](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy).

`AdeleConfigurationContextRouter` selects the exact context and service before
passing a command to its dispatcher. Only an `AdeleContextualUnaryDispatcher`
accepts a unary request carrying `hostInvocationContext`; the router passes it
separately, not in the semantic payload. For operation-scoped host calls use
the [backend support facade](../plugin_backend_support/README.md).

`registerContext` snapshots uniquely owned dispatchers under a fresh context.
`AdeleConfigurationContextRegistration.retire()` immediately rejects new calls
on that route. Keep receiving stream controls and retain service dependencies
until retirement settles: admitted handlers and streams still belong to the old
dispatcher. Router `close()` instead closes even draining dispatchers and waits
for cleanup; neither operation interrupts blocked unary work. See the
[router lifecycle tests](test/configuration_context_router_test.dart) and
[configured route ownership](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#configured-routes).
