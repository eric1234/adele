# Filesystem Tools

Filesystem Tools reads UTF-8 files in the Session's Environment and changes
files only in its workspace. Neither Environment ID nor scope is a tool argument.

## Read a file

Give `read_file` one known `path`, not `relativePath`. The
[address syntax](../../packages/environment/README.md#provider-file-addresses)
determines the scope of its single `fileRead` target:

- `workspace`: `lib/retry.dart`, `./lib/retry.dart` or `./~/notes` for a file
  under a literal `~` directory.
- `external`: `~/notes` starts at the Environment's home and `/opt/sdk/api.dart`
  at its filesystem root. Both require provider support; there is no host
  fallback. [Stock Git](../git/README.md#filesystem-operations) requires a
  regular file with no symlinks in the path.

Pass file paths from [`search` or `glob`](../search_tools/README.md#read-a-discovered-file)
unchanged as `path`. Discovery does not guarantee the file is readable UTF-8
or within the provider's read limit.

The optional [Conservative policy](../conservative_tool_policy/README.md#decisions)
votes Allow for workspace reads and Ask for external reads. Whether to prompt
depends on [host policy composition](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition).
The [external execution grant](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools)
permits one attempt on that exact file, not general filesystem access.

Pass `{"path":"lib/retry.dart","startLine":20,"lineCount":5}` for lines 20
through 24, if present. Both range arguments are optional positive integers.
`startLine` defaults to 1. `lineCount` is a maximum, not an ending line;
omit it to read through EOF.

The returned text is the exact, unnumbered substring, including its original
LF, CRLF or CR terminators. An empty file or a start past EOF yields a successful
empty selection. If more lines remain, submit `Next read` verbatim to keep the
canonical `path` and resume at `nextStartLine`. Each call gets its own policy
decision. Selection happens **after a whole-file
read**: even one line carries the whole-file revision and cannot bypass the
size limit (1 MiB for external reads).

## Workspace edits

`apply_patch`, `create_file` and `delete_file` take a workspace `relativePath`
(`~/` is literal) and describe only `fileMutation`. Create needs only mutation
access; patch and delete also read the workspace file. Use that file's observed
revision for `expectedRevision`, never a revision from an external read.

### Patch an observed revision

Suppose the read returned the line `const retryLimit = 2;`. Call `apply_patch`
with these arguments, replacing the placeholder with the exact opaque revision
from the read:

```json
{
  "relativePath": "lib/retry.dart",
  "expectedRevision": "<revision from read_file>",
  "edits": [{"search": "const retryLimit = 2;", "replace": "const retryLimit = 3;"}]
}
```

`apply_patch` checks the revision before matching. Each nonempty `search` is
literal and case-sensitive. It must occur exactly once in the **whole working
text**, not just the returned lines. Overlaps count (`aa` is ambiguous in
`aaa`); include surrounding source to disambiguate. Edits run in array order,
so later searches see earlier replacements. An empty `replace` removes text.

Missing or ambiguous matches, an identical replacement, or edits that cancel
out leave the file untouched. Only after every check passes does the tool ask
for one whole-file replacement, conditional on the **original** revision. A
change outside the viewed range can therefore cause `revision_conflict`. Reread
and reassess rather than replaying the edits with a newer token. Success returns
the new revision.

### Create or delete a file

- `create_file`: `{"relativePath":"notes/draft.txt","content":""}` creates an
  empty file if the `notes` directory exists and the target is absent. Content
  is not trimmed. Success returns the new revision; `file_already_exists` means
  nothing was created or overwritten.
- `delete_file`: pass `relativePath` and an observed `expectedRevision`. The tool
  reads the file, checks the revision, then asks for conditional deletion with
  that same token. There is no force, recursive or directory deletion.

`revision_conflict` on patch or delete means this tool made no change. An
unexpected failure after dispatch, including a lost reply, leaves the effect
uncertain; inspect the current file state before acting again. The
[Environment provider](../../packages/environment/README.md#files-and-authority)
owns confinement, encoding and size checks, revisions, and how changes reach
the filesystem. The tools do not promise atomicity against unrelated writers.

## Inspect recorded activity

The [frontend](packages/frontend/lib/filesystem_tools_frontend.dart) supplies
independent compact and rich presentations for read, patch and create, not
delete. Compact shows the requested path and, where applicable, range or edit
count. Rich Inspection shows lifecycle and recorded results: a bounded preview
of **returned** text for a read, **requested** content for a create (not proof
it was written), and the new revision or failed edit details for a patch when
available. Neither view can read or mutate the file, edit a Source buffer,
calculate a Git diff, or approve execution.

## Validation

From the repository root, use `dart tools/adele.dart test --target NAME` for the
owner of the change:

- `filesystem_tools_plugin`: the [tool declarations and executables](lib/filesystem_tools_plugin.dart)
  define the exact schema and result text; the [semantic tests](test/filesystem_tools_plugin_test.dart)
  pair ranged reads with whole-file patch guards and check mutation failures.
- `filesystem_tools_backend`: the [adapter](packages/backend/lib/filesystem_tools_backend.dart)
  narrows services per tool. Its [backend tests](packages/backend/test/) cover
  generated calls, entrypoint routing, and effects at approval in a native host.
- `filesystem_tools_frontend`: the [compiled presentation tests](packages/frontend/test/filesystem_tools_frontend_eval_test.dart)
  exercise previews, requested counts and independent live views.

The [stock read interaction](../../app/plugin_interactions_test/execution/external_file_read_interaction_test.dart)
checks Conservative decisions, rejection and an approved continuation with a
controlled provider. For create, read and conditional delete across Chat and a real Git worktree,
use the [deterministic agent interaction](../../app/plugin_interactions_test/agent/environment_read_agent_integration_test.dart).
The separate [opt-in live-provider checks](../../docs/development/testing/live-providers.md#full-stack-api-key-tests)
exercise read and patch, not create/delete.
