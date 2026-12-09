# ADELE Environment

`adele_environment` defines one coherent Environment provider capability for
establishment, restoration, bounded text-file reads, create-new text files,
conditional replacement and deletion of existing text files, direct-child
directory listings, bounded foreground process execution, optional provider-selected
shell commands, optional buffered binary process execution, and optional interactive
terminal resources. It uses ADELE's generated contract transport and existing
capability registry.

The wire carries a narrow closed snapshot of the relevant Environment, Task,
and Project values. The backend adapter reconstructs fresh canonical product
values and a component-local `LocalEnvironment`, so provider code can navigate
`environment.task.project` without host callbacks or transparent remote
objects. `GeneratedEnvironmentProvider` performs the inverse host adaptation.

## Initial plugin state

Native providers return `EnvironmentProviderResult` with an immutable
`providerState` and optional `initialState`. Generated services use the closed
`EnvironmentProviderTransportResult`; the adapters convert between these values.
The wire requires an explicit nullable `initialState`, not a legacy omitted field.

`EnvironmentInitialState(schema: ..., inserts: ...)` is establishment-only data.
The nullable schema is one current v1 baseline script, using Project storage's
restricted `CREATE TABLE` syntax, further limited to definitions with an unquoted
ASCII table name and a parenthesized column list. `CREATE TABLE AS SELECT` cannot
populate rows during schema preparation. Each `EnvironmentInitialInsert` carries
`sql`, named `parameters`, and required `expectedRows`, and converts to the existing
`RelationalStatement`. Environment depends on the public Project storage contract
for those semantics, not on SQLite or application database code.

Plans contain 1..32 inserts, each expecting 1..1000 affected rows and at most 64
parameters. Values are strings, integers, or null. Names include `:`, `@`, or `$`
followed by an ASCII identifier. SQL is nonempty and at most 16384 UTF-16 code units;
an optional schema is nonempty and at most 65536. The complete JSON-encoded plan is
at most 262144 UTF-8 bytes. Collections are immutable snapshots.

The host permits only plain `INSERT INTO table (columns) VALUES (parameters)` with
unquoted ASCII identifiers and named parameters, optionally multiple value tuples
and a trailing semicolon. Literals/expressions, comments, qualified/quoted table
names, `SELECT`, conflict clauses, `RETURNING`, other mutations, DDL, and transaction
control are rejected. Core product/execution, schema-version, and SQLite internal
destinations are reserved. This is a narrow insertion grammar, not a malicious-SQL
sandbox or new table/row ownership isolation system.

The result chooses neither owner nor Project backing and grants no authority.
The host captures the actual provider backend's ownership and exact registration,
prepares any schema separately, then commits required inserts with Task/Environment
identities before publishing. Restore rejects plans rather than replaying them.
The canonical [establishment boundary](../../docs/architecture/product-model/environment-lifecycle.md#prepared-establishment-state)
owns admission, durable/temporary behavior, and external-effect limitations.
Stock Git uses this result to enroll its Git-owned comparison anchor atomically;
the contract and core product values contain no Git-specific metadata.

## Files and authority

Each text-file read carries a provider-produced opaque revision. Creation
requires an absent target and returns the resulting revision. Replacement
requires the observed revision and returns the post-write revision. Deletion
requires the observed revision and returns no post-delete revision. Providers
must reject detected stale replacement/deletion without performing the requested
mutation, and the shared `file_already_exists` creation failure guarantees that
no file was created or replaced. The contract does not define the revision
representation or promise atomicity against writers outside a provider's
coordination mechanism.

Explicit frontend text-file operations use the separate public
[UI Environment bridge](../ui/lib/environment_access_bridge.dart), not the backend
host services below. Its [finite file-operation grant](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#finite-file-operations)
defines capture lifetime and fresh explicit-operation recovery.

The package also defines one Session/Environment authority identity with
coherent filesystem, read, mutation, process, and shell views. Facets are operation
views over the same authorized provider materialization, not separately selected
Environment identities. The mutation facet exposes create-new, conditional
existing-file replacement, and revision-conditional deletion. Filesystem Tools
remains responsible for the model-facing `create_file`, `apply_patch`, and
`delete_file` contracts, while Search Tools consumes only the read facet and
Command Tools consumes only the process facet for `run_command`.

Generated unary `AuthorizedEnvironmentReadService` is declared alongside the
provider service in `lib/adele_environment.dart`. It exposes `authority() ->
Future<AuthorizedEnvironmentIdentity>`, `readFile(String relativePath) ->
Future<EnvironmentTextFile>`, and `readDirectory(String relativePath) ->
Future<EnvironmentDirectoryListing>`. It reuses the existing file/directory DTOs
and declared `EnvironmentFailure` rather than flattening `not_found` or other
domain failures into generic transport errors. `authority()` takes no arguments
and returns the already-bound `sessionId` and `environmentId`. No method accepts
authority-selection IDs or exposes mutation/process operations; this service is
not a separately selected provider capability.

Separate generated unary `AuthorizedEnvironmentMutationService` exposes only
`createTextFile(relativePath, text)`, `replaceExistingTextFile(relativePath,
replacementText, expectedRevision)`, and `deleteExistingTextFile(relativePath,
expectedRevision)`. It reuses the provider's mutation results and declared
`EnvironmentFailure`, preserving create-new and revision-conditional semantics.
It has no authority query, authority-selection IDs, reads, or process methods.
The read service is unchanged; neither service implicitly grants the other.

Separate generated `AuthorizedEnvironmentProcessService` exposes exactly
`runForegroundProcess(EnvironmentForegroundProcessRequest request) ->
Stream<EnvironmentProcessEvent>`. It reuses existing process request/event DTOs and
declared `EnvironmentFailure`, with no authority query, authority-selection IDs,
reads, or mutations. It is an operation-scoped view of the captured
`AuthorizedEnvironmentProcessFacet`, not a separate provider capability or a
plugin-selected Environment. Neither filesystem host service grants process access.

For remote inference sources, the app captures canonical
`InferenceContextSourceContext`, obtains its `AuthorizedEnvironmentFileReadFacet`,
and validates exact authority around each read. A secure opaque per-operation host
context allowlists this service on the exact connection generation; transported
Session/Run IDs never select authority. Calls use the existing ports/framed host
and are revoked at operation settlement, retirement, and termination. Remote model
tools capture the read/mutation/process facets requested by exposure `hostServices` during
materialization, validating the same Session and Environment across facets. Every
captured exact binding is checked synchronously without re-resolution. Each tool's
required `executionHostServices` selects an exact allowed subset of those
dependencies. Materialize and argument validation receive no token; description
receives only pure identity data, including nullable Environment identity.
Only execution after policy/approval receives an operation token. Stream authority
starts on listen and ends on done, error, cancellation, or retirement.

Stock Search's AOT backend composes directory and file reads using its existing
pure-Dart semantics. Filesystem's AOT backend reuses its root tools: `read_file`
gets read only, `apply_patch`/`delete_file` get read and mutation, and `create_file`
gets mutation only. Command's AOT backend reuses its root `run_command` semantics
with process-only execution authority. Transported identities cannot choose an Environment. See
[operation-scoped host calls](../../docs/architecture/contracts-and-capabilities/operation-authority.md#operation-scoped-host-calls).
Read/mutation host calls remain unary; process host calls use reverse server
streaming with one-item credit, pause/resume, and producer cancellation. Both
transport protocols are version 1 under the
[pre-release transport policy](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy);
the installed manifest remains version 1.
Outer-operation settlement, cancellation, or retirement revokes authority
immediately and cancels owned reverse streams with bounded cleanup. This is not
general symmetric RPC, client/bidirectional streaming, ambient callbacks, or an OS
sandbox. Revocation does not roll back or cancel an already-started mutation.

`runForegroundProcess` accepts a non-empty program, an immutable ordered
argument vector, an Environment-relative working directory, and a required
timeout from 1 through `environmentForegroundProcessTimeoutLimitSeconds` (1800)
seconds, explicitly selected by the caller. It has no implicit shell semantics. Its
generated server stream carries non-empty UTF-8 text observations tagged as
stdout or stderr, followed by one completed event for normal exit or timeout.
Nonzero exit codes are ordinary process results; `timedOut` means the program did
not complete normally, independently of output capture completeness. Each output
message contains at most `environmentProcessTextLimit` (16384) well-formed UTF-16
code units. Native UTF-8 decoding spans read boundaries with explicit malformed-byte
handling; partial lines, ANSI, carriage returns, NUL, and line endings are not
normalized.
Providers preserve per-stream order and their observed combined delivery order,
not an unknowable total ordering of independent native pipes.

Message bounds and transport credit do not bound upstream producer queues.
Providers must propagate pause to actual production and account for an already
admitted read and message splitting, or explicitly fail on overflow. Continuous
delivery is not a promise of unlimited retained output. Completed events retain
independent truncation flags; EOF alone or a failed final drain must not masquerade
as successful, complete output. Provider failures may carry known process outcome
facts in declared `EnvironmentFailure.details`; consumers must preserve those
facts while treating output as incomplete. The stock
[Git provider](../../plugins/git/README.md#filesystem-and-processes)
documents its concrete bounds, drain deadline, and failure evidence.

## Shell commands

`EnvironmentShellProvider` is an optional facet of the selected Environment provider.
`describeShell(EnvironmentId)` returns `EnvironmentShellProfile`; `runShellCommand`
accepts an `EnvironmentId` and `EnvironmentShellCommandRequest` and returns the same
`Stream<EnvironmentProcessEvent>` used by foreground execution. Both methods are
declared on `EnvironmentProviderService` and forwarded by the native/backend and
generated/host adapters. An adapter wrapping a provider without this facet returns
declared `EnvironmentFailure` with `environmentShellUnavailableCode`
(`shell_unavailable`) for both operations. The generated host wrapper implements
the optional interface even when the underlying provider does not; a Dart interface
check alone is not evidence that shell execution is available.

The profile contains an opaque `profileId` (1..256 ASCII characters matching
`[A-Za-z0-9._:-]+`), provider-selected `interpreter` information (1..4096 UTF-16 code
units, with no C0/C1 controls or malformed Unicode), and an open `dialect` token
(1..64 characters matching `[a-z][a-z0-9_.-]*`). Dialect is neither a closed enum nor
a universal registry. The [shell selection boundary](../../docs/architecture/contracts-and-capabilities/provider-routing.md#environment-eligibility)
defines profile scope, provider-owned selection comparison, and its separation from
credentials and execution authority.

The request requires `command`, `expectedProfileId`, `relativeWorkingDirectory`, and
`timeoutSeconds`. Raw command text is preserved verbatim, including surrounding
whitespace, newlines, quoting, and shell operators: it is never trimmed, split into
argv, or normalized. Commands contain 1..65536 UTF-16 code units, must not be
whitespace-only, and reject NUL and malformed Unicode. `expectedProfileId` uses the
same validation as the profile ID. Cwd follows foreground text validation (no NUL
or malformed Unicode), with empty meaning Environment root; provider-owned
confinement is not replaced by DTO syntax checks. Timeout uses the unchanged
foreground range of 1..1800 seconds.

Providers compare the expected selection at execution and report
`environmentShellProfileChangedCode` (`shell_profile_changed`) for a mismatch, or
`environmentShellUnavailableCode` when no usable selection remains. Neither failure
permits another interpreter or host-local fallback. Execution is lazy and
single-subscription, retaining foreground output bounds, observed ordering,
backpressure, explicit exit/timeout completion, declared failures, and cancellation
cleanup. Cancellation abandons the execution; EOF without completion is not success.
Calls do not establish durable shell sessions or carry shell state between commands.

`AuthorizedEnvironmentShellDescriptionFacet` exposes only `describeShell()` over
the Session's captured Environment authority. Its host wrapper is distinct from
`AuthorizedEnvironmentShellFacet`, which exposes `runShellCommand(request)` and
exact-registration `onRetire` observation. Neither facet selects a provider or
Environment. Discovery validates the binding before and after settlement, including
failure; native unsupported providers report `shell_unavailable`. The execution
facet retains foreground stream semantics and cancels idle/paused producers when
its exact provider registration retires.

The separate generated `AuthorizedEnvironmentShellService` exposes only
`runShellCommand(EnvironmentShellCommandRequest)`. It has no discovery, identity
selector, direct-process, filesystem, buffered-process, or terminal operations.
The application supplies this service only inside an authorized tool execution.
Its host binding retains the profile captured during materialization, verifies the
wire request's `expectedProfileId` against that capture, and supplies the captured
identity to the provider. The provider still rejects changes to its current
selection. A transported profile never grants execution or repairs a stale binding.
See [remote materialization](../model_tool/README.md#remote-materialization) for the
data-only projection and the [application's remote model-tool host](../../app/lib/core/remote_model_tool_host.dart)
for operation admission and revocation.

`EnvironmentForegroundProcessRequest`, `runForegroundProcess`, and existing
authorized services retain their APIs and semantics. Command Tools still uses only
direct execution. `test/environment_shell_test.dart` covers provider DTOs,
roundtrips and failures; `test/authorized_environment_process_test.dart` also checks
the separate shell service, strict selector rejection and timeout/failure transport.

## Buffered binary processes

`EnvironmentBufferedProcessProvider` is an optional facet of the same selected
Environment provider, exposed by unary `EnvironmentProviderService.runBufferedProcess`
and `GeneratedEnvironmentProvider`. Its absence produces declared
`EnvironmentFailure` with `buffered_process_unavailable`, never a host-local process
fallback or a separately selected provider.

`EnvironmentBufferedProcessRequest` carries `program`, immutable verbatim
`arguments`, Environment-relative `relativeWorkingDirectory` (empty for root),
`timeoutSeconds` (1..600), and `stdinBase64`. There is no implicit shell,
environment override, or host working-directory override. Program must be nonempty;
program/arguments/cwd must contain well-formed Unicode without NUL. Buffered
requests accept at most 256 arguments and 65536 combined UTF-16 code units of
program/arguments/cwd text. These metadata bounds do not change foreground or
terminal requests.

`EnvironmentBufferedProcessResult` carries a real `exitCode`, `stdoutBase64`, and
`stderrBase64`. Nonzero exit is ordinary data. Unlike foreground text observations,
buffered stdin/stdout/stderr preserve every byte, including NUL and invalid UTF-8,
without text conversion, line normalization, or stream merging. Providers close
stdin and fully drain both output pipes before returning. Timeout, overflow,
incomplete drain, or I/O failure must fail the whole operation, not publish a
successful truncated result.

The decoded byte limits are `environmentBufferedProcessStdinLimit` (1 MiB),
`environmentBufferedProcessStdoutLimit` (2 MiB), and
`environmentBufferedProcessStderrLimit` (256 KiB). `encodeEnvironmentProcessBytes`
and `decodeEnvironmentProcessBytes` require an explicit `maximumBytes` and accept
only byte values and canonical standard padded base64 respectively. Empty input
is valid. DTO constructors and the decoder check encoded length, decoded size,
alphabet, padding, and zero padding bits before any decoded-byte allocation;
URL-safe variants, whitespace, percent escapes, and omitted padding are rejected.
These value bounds do not replace provider-side streaming byte accounting and
bounded process cleanup.

The optional provider facet alone grants no invocation authority. The separate
generated `AuthorizedEnvironmentBufferedProcessService` exposes
`runBufferedProcess(EnvironmentBufferedProcessRequest) ->
Future<EnvironmentBufferedProcessResult>`, reusing these DTOs, limits, strict
Base64 validation, and declared `EnvironmentFailure`. Its no-argument
`capturedIdentity() -> Future<AuthorizedEnvironmentIdentity>` returns only the
exact captured `sessionId` and `environmentId`. The query validates the original
selection, provider registrations, backend generations, and invocation liveness;
retirement or revocation fails rather than returning stale identity or resolving
a replacement. It neither calls the provider nor grants read access. Neither
method accepts an Environment/provider selector or host-local cwd, or exposes file
access or streaming operations.
The host supplies it only for an explicitly authorized operation. Process
execution forwards to the exact captured Environment materialization, possibly
on another backend.

This narrowly extends G2b's original single-method service with identity data under
the same explicit buffered-process permission, not a separate identity-selection
interface. IDs confer no access to another Environment, filesystem root, Git
metadata, provider-private state, or storage service.

`AuthorizedEnvironmentReadService`, `AuthorizedEnvironmentMutationService`,
`AuthorizedEnvironmentProcessService`, and their facets remain unchanged. Read
authority never implies buffered-process access, and a buffered-process grant does
not imply reads, mutation methods, foreground streams, or terminals. The
[Capability authorization boundary](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment)
owns the separate provider and mounted-frontend declarations. Revocation fences
new requests and late successful publication, but cannot undo an already-started
command. No automatic retry or host-local execution fallback is supplied.

## Interactive terminals

`EnvironmentTerminalProvider` is an optional facet of the **same selected
Environment provider**, not another capability or provider selection. The generated
`EnvironmentProviderService` carries its operations alongside the existing
filesystem and foreground operations. The backend adapter reports declared
`EnvironmentFailure` with `terminal_unavailable` for a provider without that facet.
No host-local process fallback is permitted. Existing Session-bound authorized
process services and `runForegroundProcess` retain their original semantics.

`openTerminal(environmentId, request)` is lazy and single-subscription: listening
creates one resource. `EnvironmentTerminalRequest` requires an explicit
`EnvironmentTerminalLaunchKind`: `explicitProgram` retains a non-empty `program`,
immutable verbatim `arguments`, and Environment-relative `relativeWorkingDirectory`;
`defaultShell` asks the provider to open its default interactive shell at the
Environment root. That kind requires `program: null`, empty `arguments`, and
`relativeWorkingDirectory: ''`. Mixed shapes and empty program sentinels are
rejected by constructor and transport validation. All fields remain required on
the wire, including the nullable program; missing/unknown launch kinds are rejected.
Shell selection belongs to the provider, not the caller or host. Neither kind
parses command strings or accepts arbitrary environment overrides or a
process-lifetime timeout. Both supply initial character dimensions, bounded to
1..1000 columns and 1..2000 rows. A provider publishes `opened(handle, dimensions)`
only after establishment, then ordered combined PTY text, then an explicit
completion. Normal exit requires
the real exit status; nonzero exit is process data. Explicit closure is distinct
from normal exit, and infrastructure failures are stream errors. EOF without
completion is not successful execution.

Handles are opaque, non-durable, local to one provider generation, and associated
with exactly one Environment. Every input, resize, and close must check that
association. `writeTerminal`, `resizeTerminal`, and `closeTerminal` are unary
operations, not bidirectional streaming or a remote-object protocol. Closing an
already-owned resource is idempotent; input/resize after completion or release must
fail. A replacement provider does not acquire an old terminal's authority.

Input and output messages carry at most 8192 UTF-16 code units of well-formed text.
Control sequences, NUL, carriage returns, and line endings are preserved. Native
byte decoding belongs to the provider; malformed UTF-8 handling must be explicit,
and decoding must span OS read boundaries. Transport credit and message size do
not bound a producer's own queues: implementations must propagate pause to actual
production or fail and release on overflow, never discard arbitrary terminal
chunks. Emulator scrollback is a separate presentation bound.

The host resource owner retains one continuous subscription even while no view is
mounted. Stream cancellation means **resource abandonment**, not hide/show. The
resource owner captures and validates the exact Environment materialization,
independently of Session/Run authority and presentation lifetime. Native emulator
replies remain authorized while hidden, but not after closure or provider
retirement. A completed screen may remain available for inspection without any
process-directed authority. There is no backend reattachment or restart recovery.

General create-or-overwrite semantics, directory/move/copy/binary mutation,
recursive search, model-facing command policy/classification, background task
scheduling, arbitrary environment overrides, complete Session lifecycle, and
terminal persistence remain outside this package.
