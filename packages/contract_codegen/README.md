# Contract Codegen

`contract_codegen` is the internal deterministic generator for experimental
ADELE unary and server-streaming contracts. It uses the pinned analyzer and
`AnalysisContextCollection` to resolve semantic elements, then extracts a
package-agnostic model, validates it, and emits the contract-owned generated
part. It does not parse source text as a schema and has no fixture templates.

Contract sources import `package:adele_contract/adele_contract.dart` exactly
once, unprefixed and without combinators or configurations. They do the same for
`package:adele_plugin_api/adele_plugin_api.dart` exactly when the extracted
schema semantically uses the canonical `ResourceRef`; prefixed plugin API
imports alone do not require it. Every additional import from either package,
including a repeated canonical URI with `show` or `hide`, and every unrelated
import must be prefixed. Conditional imports whose default or configured URI is
in either package are rejected.

Run generation from the repository root:

```sh
dart tools/adele.dart generate
dart tools/adele.dart generate --check
dart tools/adele.dart clean-contracts
```

Sources are listed in `contract_codegen.yaml` or passed with repeated `--source`
options to the package CLI. Native `.g.dart` siblings are ignored local artifacts,
not committed source. Keep each authored `part '<source-basename>.g.dart';`
declaration and add an exact ignore entry when configuring a new output.
`dart tools/adele.dart bootstrap` resolves dependencies and materializes these
parts for IDEs and direct Dart/Flutter commands. Maintained analysis and test
commands regenerate them before compiling consumers. Linux development `run`
and `build` validate every configured contract and regenerate stale ones as
described below; other build/run paths retain full generation.

Output is formatted, deterministic, and atomically replaced only when its contents
change. `generate --check` compares the current local files with freshly generated
content without writing; it rejects missing or stale files. After bootstrap it
checks local idempotence, not a comparison against Git or committed artifacts.
Resolution overlays only the exact generated sibling with an empty `part of`
unit, so missing, malformed, or stale generated declarations cannot affect the
authored schema. The exact sibling invariant, authored schema validation, and
authored analyzer errors still apply; other source files are not overlaid.

The package CLI can also be invoked directly from the repository root:

```sh
dart run contract_codegen --check
dart run contract_codegen --source path/to/contract.dart
dart run contract_codegen --clean
```

## Incremental Linux preparation

Maintained Linux `run` and `build` invoke the prepared AOT generator with
`--incremental`. This internal opt-in requires Linux's matched `dartaotruntime`
and the repository inventory; it cannot be combined with `--source`, `--check`,
or `--clean`. Ordinary generation, bootstrap, analysis, tests, editor smoke, and
`generate --check` do not consult freshness records. In particular, checking
always performs fresh semantic resolution and emission, even after an incremental hit.

Successful native generation can publish a checkout-local receipt in
`.dart_tool/adele/contracts/freshness.json`. Each source has an independently
sealed input record and output SHA-256 digest. Reuse requires matching generator
snapshot/runtime contents and runtime identity, workspace resolution metadata,
all recorded analyzer inputs and resolution probes, and the actual nonempty
output bytes. Inventory additions/removals do not discard unrelated source
receipts. Timestamps are only invocation-local race evidence, never freshness keys.

The input recorder wraps the authoritative analyzer's resource provider, including
file reads, negative/type probes, canonical paths, and directory inventories. This
captures the selected package configuration, language settings, recursive analyzer
options includes, SDK metadata and Flutter's embedded SDK mappings. A syntactic
walk through that same context's URI resolver follows imports, exports, parts,
documentation imports, and every conditional alternative transitively, including
implicit core/async libraries. It is not a second semantic validator. Only the
target's exact generated sibling is overlaid/excluded; other libraries' generated
parts remain real inputs. If publication changes such an input, affected contracts
are regenerated until the generated dependencies settle, with a bounded failure
rather than an indefinite loop.

Missing or damaged receipts/outputs regenerate through `ContractGenerator`.
Unsupported or ambiguous dependency discovery uses full generation without
publishing a reusable receipt. Observed input changes fail preparation; old output
is never substituted for a failed regeneration. Inputs, output bytes, and tool
identity are rechecked before atomic receipt publication. The launcher retains its
preparation lease, and a local generation lock serializes direct incremental AOT
invocations. Output replacement remains atomic per file, and unchanged bytes are
not rewritten. These are local build records, not authenticated remote artifacts.
Plugin input discovery and final build revalidation still run after generation.

The concise `contract-generation` diagnostic reports current/regenerated contract
counts and elapsed validation/generation time. Counts are per configured source;
a generated dependency change can require more than one resolution of an affected
source. Deleting the receipt is safe and makes the next incremental invocation
perform full generation. Cleanup retains the receipt, but missing output digests
prevent reuse afterward.

## Cleanup

`clean-contracts` forwards to `--clean`. Cleanup finds `contract_codegen.yaml`
from the current directory or its ancestors and scans only the repository's
`packages/` and `plugins/` trees. It never follows file or directory symlinks and
skips hidden directories, `build/`, and `coverage/`. Configured outputs are derived
from validated in-root `.dart` source paths and may be removed even when their
contents are legacy/malformed or the source no longer exists. Source files are
never deleted. Unconfigured orphans require both the leading native header
`// Generated by ADELE contract_codegen (native transport).` and a canonical
`part of '<source-basename>.dart';` relationship to their own `.g.dart` filename.
Unmarked legacy orphans are deliberately retained. Cleanup does not remove
arbitrary `.g.dart` files, authored files, Dart/Flutter caches, or eval projections.
It works with an empty configured source list, is safe to repeat, and cannot be
combined with `--check` or `--source`. Regeneration recreates configured outputs.

## Generation semantics

Frontend build tooling can call `ContractGenerator.generateEvalClient` to derive
a client-only wire view from the same annotated contract. This bounded projection
supports unary and server-streaming methods, scalar/nullable values, simple enums,
JSON maps, lists, value DTOs, and strict field validation using syntax supported
by the pinned evaluator. Unsupported contract shapes fail generation; there is no
native plugin-specific codec fallback.
The projection is generated during EVC compilation rather than maintained as a
second contract source or hand-written application adapter.

Simple enums project to real Dart enum declarations, including typed DTO fields,
nullable enums and enum lists. Generated codecs map constants to their declared
string names, matching native transport, and reject unknown names and non-string
wire values. The pin does not implement `Enum.name` or `EnumType.values`, so the
projection relies on typed constants and equality rather than those APIs or
ordinal encoding. Choose between constants with ordinary assignments/`if`, since
`dart_eval` 0.8.5 misboxes enum-valued conditional expressions. Enhanced enums
(members, constructor arguments, type parameters, mixins or interfaces), `Uri`, and `ResourceRef` remain
explicitly unsupported in the eval projection; native transport is unchanged.

Generated eval DTO constructors copy nonnullable list fields into private
unmodifiable storage after the pin's typed-argument boxing. Their typed getters
return fresh list-literal copies: the pin's `List.unmodifiable` produces a native
`List<dynamic>` backing list that cannot be passed directly to boxed consumers
such as `List<$Value>.addAll`, even when its elements are valid evaluator values.
The getter projection restores the expected boxed element representation without
exposing mutable DTO storage. Mutating a returned list changes only that detached
copy; it is not guaranteed to throw. Nested value DTOs retain their own immutable
list storage. Generator tests cover native structured payloads, empty/nonempty
DTO and scalar lists, `addAll`, and the actual stored lists after boxing; the Diff
contract tests retain nested snapshot coverage. Nullable list fields keep their
existing field-formal behavior. General nullable-collection and JSON-map
immutability are not claimed under the evaluator.

`evalContractSupportSource` supplies the minimal interpreted request/stream-channel
and protocol-error types. A frontend combines its generated client with `adele_ui`'s
owning-backend channel or exact-bound Capability channel. Generic native hosting
enforces the prepared role's explicit access declarations, bounded structured data,
exact backend generation, and presentation liveness. Native backend dispatchers
use the normal generated part file. Channel failures remain failed Futures across the bounded
eval client path; native generated clients retain declared-failure reconstruction.
Invoke generated methods through statically typed client variables under the pin;
dynamic client dispatch can misbox scalar arguments. Stream subscriptions instead
use the documented `dynamic` workaround in the
[UI bridge API](../ui/README.md#interpreted-bridges).
Generated stream methods use the same strict DTO decoder for each item. Shared
backend invocation plumbing supplies the pin-local generic stream callback adapter;
neither generator nor app imports a plugin-specific native client. The prepared
EVC fixture in `app/test/owning_backend_stream_bridge_test.dart` exercises actual
generation, compilation, loading, data/error/done, and subscription control.
`app/test/prepared_capability_integration_test.dart` adds independent prepared
frontend-only EVC consumption of ready-advertised AOT providers from the same
authored contract's native and eval projections, without a native semantic adapter.

The generated part owns stable identifiers, codecs, typed clients, and backend
dispatcher interfaces/implementations. Supported values are strings, booleans,
integers, finite doubles, nullable forms, lists, enums, annotated values, and the
experimental `ResourceRef` scalar. Unsupported declarations fail with source
path and one-based line and column `ContractDiagnostic` locations attached to
the most precise relevant import, declaration, member, parameter, or type node.

The generator accepts a deliberately constrained IDL embedded in Dart. It supports unary
`Future<T>` and server-streaming `Stream<T>` methods and remains local to one
declaration library. One or more local `@AdeleService` declarations are required,
each with at least one method. Multiple services share local DTO/failure codecs;
Environment's provider and authorized-read services reuse the same value/failure
schema. Each service has its own generated client/dispatcher, with shared codecs
emitted once in the generated part. This is not cross-library schema composition
or general symmetric RPC. Services may contain only abstract instance methods.
Annotated schema cannot be imported or recursively cycle through nullable values or lists.
Values require final fields and matching exact-type required named constructor
parameters. Nullable fields are semantically optional values, not optional
constructor arguments or wire keys: generated maps include the key with `null`,
and decoding requires it. This coherent-schema convention also applies to
`ModelProviderOutput.nativePresentation`; adding its nullable DTO does not introduce
mixed-schema fallback or omitted-key compatibility. List fields may use same-name
ordinary parameters only through
`List<T>.unmodifiable(parameter)` initializers; canonical `Map<String, Object?>`
fields may do so only through the exported
`adeleSnapshotJsonMap(parameter)` initializer. All other fields remain
field-formal. Declared `@AdeleFailure` types are optional: zero declared failures
is valid. The remote inference-source contract declares instruction DTOs and a
service without inventing a domain-specific failure. Clients preserve unrecognized
`AdeleRemoteFailure` values; undeclared service exceptions retain opaque
`internal_error` transport semantics. When declared, failure constructors require
the corresponding fixed reconstructible shape. URI values must be absolute and
parseable, and wire IDs use ASCII alphanumeric segments separated by single dots, hyphens, or
underscores. Generic annotated declarations are rejected. The generated part URI
must be exactly `<source-basename>.g.dart`; output remains beside its source.
Every top-level declaration and every unconditional or conditional emitted
symbol share one collision namespace. Import prefixes and unqualified ADELE and
SDK names used by generated code are reserved there; `ResourceRef` is reserved
only when emitted. Derived generated identifiers are
validated before emission. Schema Dart names must match
`[A-Za-z][A-Za-z0-9_]*`: annotated services, values, failures and their validated
members use public ASCII names, as do enums and enum values reachable through
the transported schema. Unrelated unreachable private helpers and enums are not
part of the IDL and remain allowed. These restrictions are contract boundaries,
not temporary parser omissions, and may remain permanent.

Transported types are a closed semantic set. `String`, `bool`, `int`, `double`,
`List`, `Map`, `Uri`, and `Object` must be exact `dart:core` declarations; the
outer method `Future` or `Stream` must be the exact `dart:async` declaration; and
`ResourceRef` must resolve to its canonical plugin API declaration. Same-named
lookalikes are rejected. Analyzer aliases are rejected recursively at every
transported type position, including the outer wrapper, while unrelated aliases
outside the schema remain allowed. Service parameters must be explicitly typed
required positionals; optional, named, covariant, initializing-formal,
super-formal, function-typed, and implicitly dynamic parameters are rejected.
Identifier and type diagnostics retain the referencing declaration node.

The extractor collects all `adele_contract` annotations before assigning a
class role. Repeated service, value, failure, method, or field annotations and
mixed class roles are rejected independent of annotation order. Generated
implementation members are accessed as `this._adeleChannel` and
`this._adeleService`; all generated temporaries use indexed `_adele` names.
Ordinary schema methods, including `dispatch`, coexist with the generated client
and dispatcher APIs without a schema-wide scope allocator.
One single-quoted Dart literal escaper handles every emitted source- or
schema-derived string, including quotes, backslashes, dollar signs, and control
characters.

Generated wire diagnostics identify unknown fields or enum types without
reflecting the supplied field names or enum spellings. Generated dispatch
separates envelope/method decoding, argument decoding,
service invocation, and result encoding so backend exceptions cannot be mistaken
for malformed requests. Field decoding occurs before an opaque constructor
boundary that catches every constructor exception; declared-failure
reconstruction is contained the same way. Recursive JSON maps use identity-based
active-path cycle detection, allowing shared acyclic references, and a
conservative maximum container depth of 64.

Generated native dispatchers serialize ordinary requests and stream opening by
default. A service owner may opt in with `ServiceDispatcher(service, concurrent:
true)` to admit each independently on a microtask, without waiting for earlier
ordinary calls to settle. The owner must enforce its own state/execution guards;
this boolean changes admission only, not argument decoding, invocation authority,
wire contracts, cancellation, or domain scheduling. Stream producers already
advance independently after opening; their credit and cancellation controls bypass
ordinary admission in either mode.

Close synchronously fences new ordinary admission and memoizes its Future. It
drains every admitted operation, including work not yet started, and cancels all
stream producers. One failed operation does not skip another operation's drain;
request/response failures retain their existing per-call reporting. Close is not
unary cancellation and can wait for blocked service work, so service owners must
settle or revoke their operation dependencies through their existing lifecycle.

Generated stream clients are lazy and single-subscription. Generated
dispatchers retain active iterators, encode one item per credit, classify one
terminal state, propagate cancellation to iterator cancellation, and cancel all
producers on idempotent close. Transport stream identifiers and credit messages
remain outside generated service APIs.
