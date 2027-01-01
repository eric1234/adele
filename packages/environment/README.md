# ADELE Environment

`adele_environment` defines one public provider Capability. Implement
`EnvironmentProvider` for lifecycle, text files, directory listings and direct
foreground execution. Optional facets for external file reads, path inspection,
directory names, search, shell, buffered processes, system programs and terminals
belong to **that provider**, not separately selected Capabilities. Consumers use
host-authorized views.
This package does not select the Session's Environment or launch processes.

The [public library](lib/adele_environment.dart) owns the interfaces, annotated
services, DTOs, limits and failure constants. `EnvironmentProviderServiceAdapter`
exposes a backend provider; `GeneratedEnvironmentProvider` presents the native API
on the host. The latter implements **all optional interfaces**: an `is` check
does not prove backend support. Handle declared `EnvironmentFailure` rather than
substituting another provider, interpreter or host-local operation.

## Establish and restore

`establish(LocalEnvironment)` receives provisional identities. Follow
`environment.task.project` locally: the [adapter fixture](test/environment_test.dart)
shows reconstructed values, not remote objects. Return `EnvironmentProviderResult` with
an immutable provider-state snapshot. `restore` receives initialized state and
may refresh it without changing identities. The [Environment lifecycle](../../docs/architecture/product-model/environment-lifecycle.md)
explains who publishes the records and when the recorded provider is materialized.

### Initial plugin state

Return `EnvironmentInitialState` only for plugin rows required *with* the new
Task and Environment. Supply an optional restricted `CREATE TABLE` baseline and
plain parameterized `INSERT INTO ... (columns) VALUES (...)` statements. Keep
the prefix in each parameter key (e.g. `':task'`) and specify `expectedRows`.
The result selects no owner/backing and grants no storage access. Without a plan
the wire field is explicitly null; restore rejects plans rather than replaying them.

See the [constructors and bounds](lib/adele_environment.dart), [plan tests](test/environment_initial_state_test.dart)
and [host fixture with accepted and rejected SQL](../../app/test/core/environment_initial_state_lifecycle_test.dart).
[Prepared establishment](../../docs/architecture/product-model/environment-lifecycle.md#prepared-establishment-state)
separates schema preparation from the atomic inserts; database rollback cannot
undo external provider effects.

## Files and authority

`readDirectory` lists **direct children** (`file`, `directory`, `other`), not a
recursive search. Workspace-only `readFile` returns bounded text and the provider's opaque
revision for the observed file. Providers own path confinement, including process
working directories; valid DTO syntax does not establish confinement.

- `createTextFile` requires an absent target and returns its new revision. If
  any entity occupies the path, `file_already_exists` means no create or overwrite.
- `replaceExistingTextFile` and `deleteExistingTextFile` require the observed
  revision unchanged. Replace returns the next revision; delete returns none.
  A detected mismatch must fail with `revision_conflict` without the mutation.

Do not silently re-read and retry an edit intended for a different revision.
Neither atomicity against uncoordinated writers nor a revision algorithm is
specified. The [mutation fixture](test/authorized_environment_mutation_test.dart)
passes the created revision to replace, then the replacement revision to delete.
[Filesystem Tools](../../plugins/filesystem_tools/lib/filesystem_tools_plugin.dart) uses
separate read and mutation facets when applying a patch.

### Provider file addresses

`EnvironmentFileAddress.parse` distinguishes workspace, filesystem root (`/`)
and home (`~/`) **before** removing repeated slashes and `.` components. The
canonical `path` is relative to that `origin`. Use `render()` to retain the
origin: `./~/notes` names a workspace file, `~/notes` a home file. Only `/`
separates components. Parent traversal, NUL, malformed Unicode and an empty
result are invalid. There is no trimming, globbing, shell or URI expansion.

Use `readFile` with the workspace path, even when its first component is `~`.
Only the other two origins are valid for the optional provider method
`EnvironmentExternalFileReadProvider.readExternalFile`. The selected provider
resolves them on its own filesystem, even if the target is inside the workspace.
Return the requested address, exact UTF-8 text (including a leading BOM), original
byte count (at most 1 MiB) and opaque whole-file revision. Unsupported providers
report `external_file_read_unavailable`; never retry elsewhere. See the
[address and transport tests](test/environment_external_file_test.dart).

Provider support alone grants no access to Agents. `AuthorizedEnvironmentFileReadFacet`
and `AuthorizedEnvironmentReadService` are workspace-only. For external reads,
opted-in native and remote model tools use a separate [one-file execution grant](../../docs/architecture/contracts-and-capabilities/operation-authority.md#native-single-file-reads).

### Direct path inspection

`EnvironmentPathInspectionProvider.inspectPaths` checks 1..128 distinct literal
paths at one explicit origin (`''` names the origin). It returns ordered kinds
and opaque comparison IDs without opening targets, listing children or following
links. Only regular files are `file`; special entries are `other` and aliases
fail the batch. Compare only on the same live binding: metadata can miss changes
and an ID is not a content revision, pin or atomic snapshot. Unsupported operations or
origins fail with `path_inspection_unavailable`; never retry elsewhere. An item
failure identifies only its zero-based `index` and invalidates the entire batch.
See the [contract tests](test/environment_path_inspection_test.dart).

`EnvironmentDirectoryNamesProvider.streamDirectoryNames` lists one
`EnvironmentDirectDirectory` at an explicit origin. Treat literal basenames as
provisional until the empty batch at the cumulative name offset **and clean EOF**. Cancellation
abandons the listing. Unsupported operations or origins fail with
`directory_names_unavailable`; overflow fails with `directory_too_large`, never
truncation. See the [stream tests](test/environment_directory_names_test.dart).

Directory name streaming requires **full provider access**. Workspace inspection
also has a separate remote Tool grant. Neither comes with ordinary read access.
`excludedComponent` rejects a whole component after lowercasing before lookup,
including inside the provider's hidden HOME. It never filters children.
Git path inspection requires Linux x64 with `statx`. Both Git deadlines are
30 seconds, including stream pauses. Pending native I/O can outlast them;
abandoning a unary call proves no cancellation.

### Use the narrow grant

Native Session facets share the exact captured Session/Environment binding, not
each other's permissions. A Session ID or Environment ID never grants I/O. The
remote host services take no authority selectors:

| Consumer | Authorized surface |
| --- | --- |
| File or directory reader | `AuthorizedEnvironmentFileReadFacet` / `AuthorizedEnvironmentReadService`. [`authority()`](test/authorized_environment_read_test.dart) identifies the capture, not a choice. |
| External file reader | `AuthorizedEnvironmentExternalFileReadService.readExternalFile()` takes no arguments and returns `EnvironmentExternalTextFile`. One attempt, no workspace access or identity query. |
| File writer | `AuthorizedEnvironmentFileMutationFacet` / `AuthorizedEnvironmentMutationService`; no read or identity query. |
| Source search | `AuthorizedEnvironmentSearchDescriptionFacet` describes only. `AuthorizedEnvironmentSearchFacet` / `AuthorizedEnvironmentSearchService` grant bounded workspace searches, not discovery of a profile, external searches, arbitrary file reads or command execution. |
| One authorized search | `AuthorizedEnvironmentSingleFileDiscoveryService.discoverAuthorizedFiles()` or `AuthorizedEnvironmentSingleContentSearchService.searchAuthorizedContent()`. No arguments; one attempt at the fixed query, no read grant. Paths remain relative to the authorized origin. |
| Direct command | `AuthorizedEnvironmentProcessFacet` / `AuthorizedEnvironmentProcessService`; no shell, buffered execution or terminal. |
| Observed system program | `AuthorizedEnvironmentSystemProgramService` for an opted-in remote tool: one probe, one matching launch attempt at the workspace root and control of that launch. |
| Direct metadata | `AuthorizedEnvironmentPathInspectionService.inspectPaths(request)` for an opted-in remote tool: one workspace batch attempt, no content or enumeration. |
| Shell command | `AuthorizedEnvironmentShellDescriptionFacet` describes only. `AuthorizedEnvironmentShellFacet` / `AuthorizedEnvironmentShellService` execute; the service cannot discover a profile. |
| Binary operation | `AuthorizedEnvironmentBufferedProcessService`. Its `capturedIdentity()` checks the live capture without calling the provider or granting reads. |

For remote tools, `hostServices` declares dependencies; `executionHostServices`
narrows them per tool. Only execution after policy/approval gets the grant.
[Operation authority](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools)
explains revocation and why native and remote settlement checks differ. Retirement
never retargets a binding; lost acknowledgement does not justify retrying a write.

Frontend Open/Save uses the [UI file bridge](../ui/lib/environment_access_bridge.dart)
and a [finite file-operation grant](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#finite-file-operations).
A [contextual Capability call](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment)
grants the selected **callable**, not the pane, read *or* buffered-process access for one request.

## Search discovery

`EnvironmentSearchProvider.describeSearch` describes the current engine and version
on the selected live Environment. The opaque `profileId` is local to that Environment
and provider generation. It grants no execution and selects no executable. Only
`search_unavailable` means no compatible support; preserve other failures.

Pass the observed ID as `expectedProfileId` on every provider search. For ordinary
remote searches the host checks it against the exact materialization before
calling the native facet. For a [single search](../model_tool/README.md#remote-materialization)
the host supplies it, not the caller. The provider still checks its live selection; `search_profile_changed`
is a failure, not a request to rediscover and retry. The stock
[Search Tools](../../plugins/search_tools/README.md) contribution uses one
authorized operation per call and omits both tools only for absent baseline
support. Its `glob` uses `discoverFiles` at workspace root and scoped discovery
elsewhere. Its `search` uses `searchContent` for all workspace scopes and
external content search elsewhere. Parameterized Session services stay
workspace-only with zero surrounding lines.

`discoverFiles` takes a case-sensitive POSIX glob over the workspace root and
returns regular-file paths. `searchContent` takes a single-line regular expression
and an optional literal `relativePath`. Omitted, empty or `.` means the workspace
root; otherwise name an existing direct file or directory. `~/sdk` in the
provider's `relativePath` is a literal workspace path (`./~/sdk` in the stock
tool's `path`). `/` separates
components, redundant separators and `.` are removed, and `..` is invalid.
Missing or unsupported scopes fail. Project ignores still apply to explicit
scopes unless `includeIgnored` is true. An empty result means no eligible match,
not that the scope was missing or necessarily ignored.

Content providers must honor and echo `context` or fail. Matching lines retain
origin-relative paths in path and line-number order. Nonmatching lines reference
a nearby hit by zero-based index in that order. See
[`EnvironmentContentSearchResult`](lib/adele_environment.dart) for bounds and
[Search Tools](../../plugins/search_tools/README.md#search-semantics) for usage.
Snippets are not exact source or file revisions. Read the file before editing.

Require exactly one bounded result and clean EOF. Check `coverage`: `matchLimit`
means an additional path or matching line was observed. Other failures invalidate
the call. Cancel the subscription to abandon the operation. See the
[generated transport tests](test/environment_search_test.dart) and [Git installation policy](../../plugins/git/processes.md#search-discovery).

### Scoped searches

Two independent extensions of `EnvironmentSearchProvider` use the same live
binding and profile. The Git provider implements both. The [Session binding](../../docs/architecture/contracts-and-capabilities/operation-authority.md#native-single-searches)
selects the provider operation from the retained query. Missing extensions
fail only the affected calls, never broaden their scope.

| Extension | Literal target and pattern | Unsupported extension |
| --- | --- | --- |
| `EnvironmentScopedFileDiscoveryProvider.discoverScopedFiles` | Existing directory at any origin. Match the separate case-sensitive POSIX glob against paths **relative to that directory**. `*.dart` in `~/pkg/lib` matches `a.dart`, not `src/b.dart`. The glob never selects the traversal root. | `scoped_file_discovery_unavailable` |
| `EnvironmentExternalContentSearchProvider.searchExternalContent` | One existing regular file or directory at home or filesystem root. Use the same single-line regex as `searchContent`. Workspace scopes are invalid. | `external_content_search_unavailable` |

Use `EnvironmentSearchScope.parse` at the caller boundary. Omitted, empty and
`.` mean workspace root; `~/` and `/` select the provider's home and filesystem
root. As for file addresses, `~` alone is a workspace name. Always send explicit
`origin` and canonical `path` (empty at a root), pattern, profile ID,
`includeIgnored` and resolved limit. The 4,096 UTF-8 byte bound applies to
components including separators, not the prefix added by `render()`.

The selected provider checks the live binding and profile, resolves the origin
and verifies the target. Reject missing, unsafe, symlinked or unsupported scopes.
Never follow symlinks during traversal. Only eligible regular files count;
`includeIgnored` relaxes ignore processing, not other exclusions. Do not widen
the search or retry through a read, command, desktop path or another provider.

For [Git search](../../plugins/git/processes.md#search-discovery), workspace
scopes retain workspace-root ignores. A home or absolute directory starts its
own ignore walk, even inside the workspace. For example, `~/pkg/lib` starts at
that directory, not at home; the discovery glob `*.dart` sees `a.dart`, not
`pkg/lib/a.dart`. Searching `~/pkg/lib/a.dart` starts in the same directory
but considers only that file. An ignored file can yield a complete empty result.

Echo the scope even for no matches. Wrap the usual bounded `files` or `content`
result, with the directory prefix already present **once** in each path. Discovery
returns strict descendants; content matches name either the exact file or only
descendants. Sort by unrendered path, then line. Only observing an extra match
permits `matchLimit`; exactly filling the limit can still be `complete`.
The generated provider checks the scope and limit and waits for clean EOF.
Use `result.scope.fileAddress(path).render()` rather than parsing a provider
filename: `~/sdk/a.dart` under workspace `./~/sdk` renders as `./~/sdk/a.dart`,
and `pkg/lib/a.dart` under `~/pkg/lib` renders as `~/pkg/lib/a.dart`.
Reading that address is a separate operation. A matching line does not imply
the whole file fits the external text reader's size or encoding limits.

## Direct foreground execution

`runForegroundProcess` takes a program, ordered literal argv, Environment-relative
cwd (`''` for root) and explicit timeout. A pipe in one argument stays there; no
shell is implied. Execution starts on the single listen. Read tagged stdout/stderr in provider-observed
order, not as whole lines or a guaranteed native order across pipes. Require an
explicit `completed`: `exited` carries the real code, `timedOut` no code. Check
truncation separately for each pipe: the [process fixture](test/authorized_environment_process_test.dart)
exits with code 7 (data, not failure) and only stdout truncated. EOF without
completion is not success. On a failed drain, preserve known outcome facts in
`EnvironmentFailure.details` without claiming complete capture.

**For streamed text:** decode UTF-8 across native reads with an explicit
malformed-byte policy. Preserve partial lines, ANSI escapes, NUL and carriage
returns in bounded, well-formed text chunks. Transport credit and per-message
limits do not bound upstream queues. Propagate pause to production, account for
already-admitted reads and split messages, or fail on overflow rather than
silently dropping output. This applies to shell and terminal streams too.
Cancellation abandons the operation and calls for bounded cleanup; neither
stream cancellation nor a cleanup acknowledgement proves an external process or
its effects stopped.

## Shell commands

With `EnvironmentShellProvider`, `describeShell` reports the provider-selected
interpreter and open dialect token. Retain its opaque `profileId` for this Environment
and generation; description grants no execution. Pass `runShellCommand` verbatim
command text (including whitespace and operators), `expectedProfileId`, cwd and timeout. The host checks
the captured profile for a remote tool; the provider must still compare its current
selection before launch. As in the [shell fixture](test/environment_shell_test.dart),
report `shell_profile_changed` on mismatch or `shell_unavailable` for no usable
selection. No alternate interpreter, terminal or shell state between calls.
Output and cancellation follow the foreground contract. [Command Tools](../../plugins/command_tools/README.md#execution-forms)
supports direct and shell forms under distinct grants.

## Buffered binary processes

Implement `EnvironmentBufferedProcessProvider` for complete **bytes** in one
response. Its unary `runBufferedProcess` takes literal program/argv, relative
cwd, bounded timeout and finite stdin; no implicit shell or host overrides. Use
`encodeEnvironmentProcessBytes` / `decodeEnvironmentProcessBytes` with the
matching stdin, stdout or stderr limit. Canonical standard padded base64
preserves NUL and invalid UTF-8; `''` encodes empty input.

Enforce byte limits while collecting. Close stdin after delivery, fully drain
both pipes and return separate outputs with the real exit code (including
nonzero). Timeout, overflow, incomplete drain or I/O failure fails the whole
call; never return truncated success. See the [all-byte roundtrip and bounds](test/environment_buffered_process_test.dart)
and [authorized service fixture](test/authorized_environment_buffered_process_test.dart).

Providers can import [process_output.dart](lib/process_output.dart) separately
to collect bounded bytes or listen directly to an already launched child's
pipes. No additional provider method is required. The provider still owns
selection, launch, stdin, exit, deadlines, flow control and cleanup, including
cancelling the subscriptions.

## System program observation

`EnvironmentSystemProgramProvider.observeSystemProgram` **executes a program**.
The provider selects a trusted installation on its own system for a basename
and literal arguments. Neither installation checks nor output bounds make this
read-only. Besides full provider access, the separate [remote tool grant](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools)
allows observation **after authorized dispatch**. This is not catalog discovery
or part of ordinary Session or Model Tool command access. Pre-policy use would
require separate host admission of a trusted static probe with no model inputs.

Compare `observationId` with a fresh probe on the same live binding. It reflects
the installation, request, exit and both pipes, not an executable pin or launch
handle. `system_program_observation_unavailable` means unsupported provider or
platform; `system_program_unavailable` means no eligible installation. Preserve
other failures and never substitute ordinary execution. See the [transport and
byte limits](test/environment_buffered_process_test.dart) and [Git probe](../../plugins/git/packages/backend/lib/src/system_program.dart).

## Streamed system program bytes

`EnvironmentSystemProgramExecutionProvider` requires observation support, not
vice versa. The full provider and the separate system program service support
streaming and stopping; ordinary command grants include neither. Pass `streamSystemProgram`
the original probe, expected observation ID, literal payload arguments and
`workingDirectory`. The single listen triggers a fresh comparison before launch.
Stdin is closed; there is no shell.

Use `null` for the canonical workspace root (the only choice on the remote grant).
Full provider callers can also request an `EnvironmentDirectDirectory`
as for [directory names](#direct-path-inspection). Empty `path` selects the
stated origin itself. Only the payload changes directory, never the probe.
Distinguish `system_program_execution_unavailable` from an unsupported explicit
selection (`system_program_working_directory_unavailable`). Never retry at root.

`opened` reports launch ownership, not success. Use its opaque handle with
`stopSystemProgram` on the same live binding, even while paused. `accepted`
requests stop once; `duplicate` means already requested and still live;
`inactive` can include a child that already exited. Resume the original stream
to drain late output. Cancel instead to abandon delivery and request cleanup
without more credit. Neither acknowledgement proves termination.

Decode tagged stdout and stderr with `decodeEnvironmentProcessBytes` and
`environmentSystemProgramChunkLimit`. Preserve order within each pipe, not
text or record boundaries. Treat everything as provisional until one `completed`
**and clean EOF**. Completion carries the actual signed exit code and, only for
a requested stop, OS acceptance of the initial attempt and any escalation.
Neither result establishes why the program exited.

## Interactive terminals

Implement `EnvironmentTerminalProvider` for a live interactive resource, not a
foreground command with a longer timeout. `openTerminal` is lazy and
single-subscription; the listener owns one opening. Supply initial character
dimensions. `explicitProgram` takes a nonempty program, literal argv and relative
cwd. `defaultShell` asks the provider for its interactive shell at the root:
`program: null`, empty argv, `relativeWorkingDirectory: ''`. Neither form accepts
a command string to parse, arbitrary environment overrides or a lifetime timeout.

Emit `opened` with the handle and actual dimensions **after** establishment,
then ordered combined PTY text and one explicit completion. Normal exit requires
a real exit code; explicit close is distinct. Report infrastructure failures as
stream errors. EOF is not a normal exit. Preserve control sequences in both
directions; if output overflows, fail and release rather than losing arbitrary
chunks. Emulator scrollback is not a bound on provider queues.

Validate the opaque handle's Environment **and provider generation** on each
unary write, resize and close. Close is idempotent for an owned handle; reject
input/resize after release or completion. The host resource owner, not a view
or Run, retains the materialization and continuous subscription. Hiding a view
does not cancel it: output and emulator replies may continue while hidden.
Cancellation abandons the resource. After close or retirement a retained screen
confers no input authority. Neither reattachment nor restart recovery is supported.
See the [launch, event and cancellation fixture](test/environment_terminal_test.dart),
[resource lifetime](../../docs/architecture/product-model/environment-lifecycle.md#interactive-terminal-resources)
and [hidden-owner and cleanup tests](../../app/test/environment_terminal_owner_test.dart).
