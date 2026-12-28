# Contract Codegen

`contract_codegen` is internal build tooling. From one authored declaration
library it generates a native Dart part, or, for a supported subset, a standalone
interpreted client. Neither output is a second source of truth. To change a
service or DTO, start with the [authoring guide](../contract/README.md#author-a-contract)
and [configured sources](../../contract_codegen.yaml). To change generation,
start with the stage below and its tests.

## Semantic extraction

Both outputs call `ContractGenerator._resolve` in
[`contract_generator.dart`](lib/src/contract_generator.dart). It resolves the
authored library with the pinned analyzer and overlays **only its exact generated
sibling** with an empty `part of` unit. A missing or stale sibling cannot supply
schema or hide authored errors. `_Extractor` builds a `ContractModel` of local
services, values, reachable enums and declared failures. It uses resolved
annotation and type identities, not a text match on names. Several services can
share one local schema; importing another library does not compose its schema.

If a contract is rejected, follow the `ContractDiagnostic` to its source path
and one-based line and column. The extractor checks imports, roles, signatures,
constructors, wire IDs, value cycles and generated-name collisions before
emission; remaining authored analyzer errors also fail generation. The
[declaration](test/contract_generator_declarations_test.dart),
[import](test/contract_generator_imports_test.dart), [symbol](test/contract_generator_symbols_test.dart)
and [value validation](test/contract_generator_value_validation_test.dart) tests
give accepted and rejected examples. [Output tests](test/contract_generator_output_test.dart)
cover diagnostics, the sibling overlay and exact part URI.

## Native generation

`ContractGenerator.generate` passes the model to [`DartContractEmitter`](lib/src/contract_generator.dart) and
returns the destination and formatted Dart source. The part contains stable
IDs, shared codecs, and a typed client and dispatcher for each service. Native
decoders validate fields before invoking the authored constructor; backend
invocation and result encoding are separate from argument validation so their
errors cannot become caller mistakes. For observable outcomes see
[calls and failures](../contract/README.md#calls-and-failures) and the
[transport classification fixtures](test/contract_generator_transport_test.dart).

Stream clients open on listen and are single-subscription. Dispatchers serialize
unary calls and stream opens by default; `concurrent: true` opts into independent
admission, not additional authority or domain scheduling. Open streams advance
on credit and accept cancellation in either mode. `close()` fences admission,
cancels producers and drains admitted work; it is not unary cancellation.
The [admission tests](test/contract_generator_admission_test.dart) exercise both
modes, and the [multi-service tests](test/contract_generator_multi_service_test.dart)
exercise shared codecs and services with no declared failures.

## Interpreted client

`ContractGenerator.generateEvalClient` uses the same resolver, then the
[eval emitter](lib/src/eval_client_emitter.dart) emits **client source**, not a
native part, dispatcher or compiled artifact. For a maintained example, the
[Diff Viewer frontend compiler](../../app/tool/diff_viewer_frontend_compiler.dart)
supplies that source and `evalContractSupportSource` to the EVC compiler. The
native backend still uses its ordinary generated dispatcher. The host supplies
the authorized channel; the projection neither selects a provider nor grants
access to one.

- **Wire types:** Unary results and server-stream items use strict decoders
  for scalars, nullable values, lists, JSON maps, local value DTOs and simple
  enums. Enum constants travel by declared name, not ordinal. `Uri`,
  `ResourceRef` and enhanced enums fail projection with `UnsupportedError`;
  there is no plugin-specific native codec fallback.
- **What does not project:** Authored constructor logic and arbitrary methods
  or constants are not copied. Unary channel failures remain failed futures;
  the interpreted client does not reconstruct native declared exceptions.
  Nonnullable DTO list fields have private unmodifiable storage and return
  detached typed copies. Do not assume the getter result, a nullable collection
  or a JSON map is deeply immutable.
- **Using the pinned evaluator:** Call methods on a statically typed client.
  Compare enum constants directly and use assignments rather than enum-valued
  conditional expressions. For stream subscription controls use the
  [interpreted bridge guidance](../ui/README.md#interpreted-bridges). The
  [eval client tests](test/contract_generator_eval_client_test.dart) exercise
  actual bytecode, including strict decoding and list storage. The prepared
  [stream bridge test](../../app/test/owning_backend_stream_bridge_test.dart)
  covers data, error, completion and controls; the [Capability integration test](../../app/test/prepared_capability_integration_test.dart)
  connects an EVC client to an AOT provider using the same authored contract.

## Generate or check native parts

Use the [toolchain procedure](../../docs/development/toolchain.md#generated-contract-artifacts)
for workspace resolution, bootstrap and root commands. After resolution,
`dart tools/adele.dart generate` computes the configured native parts and
atomically replaces only changed files. `generate --check` resolves and emits
afresh, reports missing or stale local parts, and writes nothing. It does not
compare against Git or trust a freshness receipt. For a single source the
[package CLI](bin/contract_codegen.dart) accepts `--source <path>` (repeatable),
optionally with `--check`.

## Incremental Linux preparation

Local Linux `analyze` and `test` use the same prepared AOT generator and
standalone `--incremental` mode as Linux `run` and `build`. The [tool cache](../../tools/desktop_tool_artifacts.dart)
checks the generator's resolved source tree, Dart compiler inputs and executable
contents. Validation needs neither the desktop discovery worker nor Flutter
engine artifacts. The launcher supplies the verified build identity in addition
to the generator's own snapshot and runtime hashes.

Every invocation validates all configured sources. The checkout-local
`.dart_tool/adele/contracts/freshness.json` permits reuse only when that identity,
workspace resolution, recorded analyzer inputs and probes, and actual output
digest match. This is a build optimization, not an authenticated artifact or a
timestamp check. [CI validation](../../docs/development/toolchain.md#generated-contract-artifacts),
explicit generation and `generate --check` do not use it.

For a missed or incorrect reuse, start with [`ContractInputs`](lib/src/contract_inputs.dart)
for analyzer reads and URI discovery (including conditional alternatives), and
[`generateIncrementally`](lib/src/incremental_generation.dart) for receipt
validation and publication. Missing or damaged evidence triggers regeneration;
unsupported discovery prevents a reusable receipt. Other libraries' generated
parts remain inputs. If one changes, its dependents must regenerate until the
outputs settle. Races, unsettled dependencies or generation errors stop
preparation rather than allowing stale output. The [incremental tests](test/incremental_generation_test.dart)
cover invalidation and failed publication; the [inventory integration test](test/incremental_contract_integration_test.dart)
checks selective reuse on configured contracts.

## Cleanup

`dart tools/adele.dart clean-contracts` invokes the CLI's `--clean`. The deletion
policy lives in [`_clean`](bin/contract_codegen.dart), with [CLI fixtures](test/contract_codegen_cli_test.dart).
It scans `packages/` and `plugins/`, skipping symlinks, hidden directories,
`build/` and `coverage/`. A configured native sibling can be removed even if its
source was deleted or its contents are malformed. An unconfigured orphan needs
both the native generator header and the `part of` directive matching its own
filename. Cleanup leaves configured sources, unmarked orphans, eval artifacts
and caches alone. A retained receipt cannot make a missing output current.
