# Filesystem Tools

Filesystem Tools is an independently activatable stock plugin that contributes
four model tools over one Session-authorized Environment filesystem authority:

- `read_file` (`dev.adele.plugin.filesystem-tools.read-file`)
- `apply_patch` (`dev.adele.plugin.filesystem-tools.apply-patch`)
- `create_file` (`dev.adele.plugin.filesystem-tools.create-file`)
- `delete_file` (`dev.adele.plugin.filesystem-tools.delete-file`)

No tool accepts an Environment ID. Paths are well-formed Unicode,
Environment-relative logical file paths canonicalized before policy and
execution. Reads return bounded UTF-8 text and a provider-produced opaque
revision.

## Installation And Authority

Normal startup discovers one combined `filesystem-tools` installation with
`backend.aot` and `frontend.evc`. The backend advertises the existing
`dev.adele.plugin.filesystem-tools.model-tools` contribution at
`dev.adele.extension.model-tools`, not a capability exposure. Generic remote
activation registers it in the existing extension registry. `AdeleRuntime` has no
static Filesystem activation or in-process fallback. Backend and frontend readiness
and retirement are independent; missing presentation does not disable tools, and
missing execution support does not prevent frontend activation.

Exposure `hostServices` declares `authorizedEnvironmentRead` and
`authorizedEnvironmentMutation` as maximum dependencies to capture, not permission
grants. Every descriptor requires its exact `executionHostServices` subset:

| Tool | Execution Services |
| --- | --- |
| `read_file` | `authorizedEnvironmentRead` |
| `apply_patch` | `authorizedEnvironmentRead`, `authorizedEnvironmentMutation` |
| `create_file` | `authorizedEnvironmentMutation` |
| `delete_file` | `authorizedEnvironmentRead`, `authorizedEnvironmentMutation` |

The host captures coherent read/mutation facets for the same Session/Environment
and synchronously validates every exact captured binding without re-resolution.
Only execution after policy/approval receives a fresh invocation token allowlisting
exactly that tool's services. Stream authority starts on listen and ends on
settlement, cancellation, or retirement. The [backend](packages/backend/) uses public generated
contracts and `adele_plugin_backend_support`, not app or internal host imports.

Separate generated `AuthorizedEnvironmentMutationService` exposes only
`createTextFile`, `replaceExistingTextFile`, and `deleteExistingTextFile`, with no
authority query or selectors. The read service remains unchanged. Filesystem's
reverse calls remain unary on protocol version 1 under the
[pre-release transport policy](../../docs/architecture/contracts-and-capabilities.md#transport-version-policy);
the shared transport's separate process streaming grants these tools no process
authority. Host-service
authorization is not an OS sandbox or rollback of already-started effects. No Filesystem-specific
configuration or deployment define is required.

## Tool Semantics

`read_file(relativePath, startLine?, lineCount?)` reads the whole file when both
range arguments are omitted. Each range argument is independently optional:
`startLine` defaults to 1 and is 1-based; omitted `lineCount` means through EOF.
Both must be positive integers, and `lineCount` is a maximum number of logical
lines, not an ending line. Unknown arguments and alternate range grammars are
rejected.

Ranged results contain compact metadata and one exact, unnumbered source
substring. LF, CRLF, and lone CR delimit logical lines without normalization,
trimming, Unicode changes, or per-line shortening. A final terminator creates no
phantom line. Empty files and starts beyond EOF return explicit successful empty
selections. Finite counts extending beyond EOF return available lines. If later
source remains, `nextStartLine` and a model-visible next call retain the requested
finite count. Host evidence includes the selected text only, effective
`startLine`, `requestedLineCount`, `returnedLineCount`, `totalLines`, and nullable
`nextStartLine`, alongside ordinary file identity, whole-file size and revision.

The revision always identifies the complete observed file and can be passed
directly to `apply_patch`; outside-view changes still conflict and matching is
still unique across the whole file. The effect remains `sourceRead` targeting
the file itself. Filesystem Tools selects the view after the existing authorized
whole-file Environment read, subject to its unchanged size, UTF-8, accessibility,
and confinement rules. There is no provider-level ranged I/O or oversized-file
partial access yet, and no default window or new model-output cap.

`apply_patch(relativePath, expectedRevision, edits)` takes exactly those three
arguments. `edits` is a non-empty ordered array of objects with exactly `search`
and `replace` string fields. Each non-empty search must occur exactly once in
the current working string, using exact, case-sensitive, literal matching that
counts overlapping candidate starts. Replacement text may be empty, and neither
field is trimmed or normalized. Later edits see earlier replacements.

The tool reads once to preflight the original opaque `expectedRevision` before
matching any edit. Zero or multiple matches fail without any writes and report
the zero-based `failedEditIndex` and total `editCount`. An edit whose search and
replacement are identical fails with `no_change` and the same index/count
diagnostics. If the final working text equals the original, including when edits
cancel one another, `no_change` is reported without writing. Otherwise, after
every edit passes, the tool requests one conditional whole-file replacement with
the unchanged original revision as the final stale-write guard. Filesystem Tools
owns this model-facing patch grammar; Environment owns the conditional
replacement primitive.

Success returns model text with exactly three lines: `Patched: <JSON path>`,
`Edits applied: <editCount>`, and `Revision: <JSON new revision>`. Host data
contains `environmentId`, `relativePath`, `editCount`, and `newRevision`.

`create_file(relativePath, content)` creates a new bounded UTF-8 regular file
only when the target is absent. Empty content is valid, content is preserved
without trimming or normalization, and the parent directory must already exist.
It never falls back to overwrite and returns the resulting opaque revision.

`delete_file(relativePath, expectedRevision)` first reads the current file,
rejects a stale model revision, and then passes the original opaque token
unchanged to the Environment provider's final conditional deletion. It does not
delete directories or accept force/recursive behavior.

All mutation tools describe an exact `sourceMutation` target with no effect
uncertainty. Successful mutations are known to have occurred. A create
`file_already_exists` failure and a delete/patch `revision_conflict` are known
not to have occurred; unexpected failures after provider dispatch remain
uncertain.

The Environment provider enforces byte bounds, direct-path confinement,
symbolic-link policy, and concrete publication/deletion behavior. General
create-or-overwrite, directory mutation, move/copy, binary files, permissions,
and host-filesystem fallback remain unsupported. Deterministic real-Git
integration proves create -> read -> delete continuation; no paid create/delete
model smoke is claimed.

## Validation

The root semantic suite remains the algorithm/validation authority. Backend tests
focus on adaptation, generated calls, identity-only description, failures, and
entrypoint routing rather than duplicating those semantic cases. The independent
frontend package does not depend on this backend.
The [native host suite](packages/backend/test/native_filesystem_tool_host_test.dart)
in `filesystem_tools_backend` registers Filesystem in process. It checks the
read and mutation effects at approval, a Session-authorized `read_file` against
a controlled provider, and retirement of all four bindings. See [focused native
commands and prerequisites](../../docs/development/testing.md#focused-native-model-tool-checks).
The [remote tool interaction suite](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart)
checks the stock AOT routes and conditional mutations, then retires Filesystem:
its captured tools become stale while the stock Search backend remains usable.
See [focused commands](../../docs/development/testing.md#focused-remote-model-tool-checks).
The [normal product workbench interaction](../../docs/development/testing.md#focused-normal-product-workbench-checks)
checks the surviving stock tool registrations when the installed Filesystem backend
rejects its startup arguments.

## Create File Inspection

The same compiled Filesystem frontend provides rich and compact `create_file`
presentations. The read-only rich card shows the requested Environment-relative
path, lifecycle, and recorded disposition. Its escaped, quoted requested-content
preview is bounded to 2,000 displayed characters, with `...` indicating truncation
and an explicit empty-content label. This preview is available before completion:
it represents the captured request, not a fresh file read or proof of written
content.

Successful terminal creation is identified explicitly, with the new revision when
recorded. No file size or byte count is inferred. Failures show available failure
kind, bounded scalar error code, and bounded escaped outcome text, not arbitrary
diagnostic structures. `file_already_exists` is a failure, not creation or
replacement; other failures do not imply that no filesystem effects occurred.
The compact summary contains only Create File and a safely bounded requested path,
remaining stable across execution without content, revision, or diagnostics.

Both presentations observe recorded activity, refresh through independent live
subscriptions, and unsubscribe on disposal. Exact-generation retirement of either
role leaves its sibling and Read File/Apply Patch contributions available; common
hosting retains unavailable/fallback behavior for retired bindings. Neither view
performs filesystem operations, accesses backend services, opens files, edits,
executes tools, or supplies approval controls. Approval and Inspection interactions
remain host-owned. Creation itself requires an absent target and an existing
parent directory; this card adds no overwrite or directory-creation capability.

## Read File Inspection

The Filesystem frontend also provides rich and compact `read_file` presentations
from the same compiled artifact. The read-only Inspection card distinguishes the
canonical requested scope (whole file, start/count, or through EOF) from recorded
returned and total line counts. It shows lifecycle and outcome, and on success
available size, revision, continuation line, and a safely escaped text preview
bounded to 2,000 displayed characters. An ellipsis indicates preview truncation;
empty selections remain successful. Failure diagnostics are safely escaped.
Metadata is not inferred when absent. The compact summary contains only the
requested path and optional range, with bounded escaped display text.

Both views consume captured activity snapshots, subscribe to live changes, and
unsubscribe on disposal using the same lifecycle as the patch presentation.
They do not read files, execute tools, navigate, edit, or supply approval controls.
The preview is not a source editor or a further read, and cannot retrieve content
beyond the recorded selection. Missing or retired presentations retain the
existing generic host unavailable/fallback behavior.

## Apply Patch Inspection

The separate Flutter package `packages/frontend` (`filesystem_tools_frontend`)
owns the interpreted `apply_patch` card. It reads immutable structured arguments
and terminal outcome data to display relative path, edit count, common lifecycle,
tool-result disposition, new revision, and failure details when present. Outcome
text is a bounded preview; this is not a Diff viewer or source editor.

Prepared build-side descriptors identify `applyPatchToolId` for generic frontend
activation to register `adele_ui`'s `ToolActivityInspectionContribution`. The frontend
has production dependencies only on Flutter and `adele_ui`, not the headless
implementation, app, or kernel. Generic
app hosting transports data without interpreting patch fields, composes proposals
in model output order, and uses exact Tool ID/liveness resolution.

The same EVC also exposes a distinct compact entrypoint through
`ToolActivityCompactPresentationContribution`: relative path plus the canonical
requested edit count. It does not pretend replacement operations are Git diff
line statistics. Common hosting supplies inspect interaction, reusing this
read-only body in single-activity Chat, group rows, and individual card headers.
Missing compact UI retains a factual alias fallback, not native patch parsing.

Stock activation loads prepared EVC independently of tool execution through the
existing `PreparedFrontend` lifecycle. Coalesced read-only snapshot updates retain
the view/runtime; missing/corrupt or retired presentation stays unavailable with
no backend failure or native card fallback. The card has no execution or approval
controls or navigation callbacks: only common host approval UI supplies Allow/Deny.
Source/Diff navigation and arbitrary plugin drill-down remain deferred. Build-time preparation is documented in
[`app/README.md`](../../app/README.md#prepared-chat-frontend).

Rich/compact presentation integration belongs to
[`filesystem_tools_frontend_eval_test.dart`](packages/frontend/test/filesystem_tools_frontend_eval_test.dart):
canonical requested counts, safe path/outcome display, live identity and independent
subscriptions/retirement, and stock dual-role registration rollback. It reuses the
app compiler and prepared-installation support through development-only dependencies.
The [generic Session first-mount test](../../app/test/tool_inspection_frontend_eval_test.dart)
uses the real patch presenter in `adele_desktop`. Tests of its behavior alongside
Command belong to the [Inspection interaction suite](../../app/plugin_interactions_test/inspection/tool_inspection_interaction_test.dart)
in `adele_plugin_interactions`. See [focused commands](../../docs/development/testing.md#application-level-test-ownership).

From the repository root, run:

```sh
dart tools/adele.dart test --target filesystem_tools_frontend
```
