# Filesystem Tools

Filesystem Tools reads and changes UTF-8 files in the Environment authorized for
the current Session. Give each tool an Environment-relative `relativePath`, not
an Environment ID or host path. The host captures read and mutation access for
the same Session and Environment. At execution, `read_file` needs only read
access, `create_file` only mutation access, and `apply_patch` and `delete_file`
need both. `read_file` describes only `fileRead`; the other tools describe only
`fileMutation`. All four target the canonical file path with `workspace` scope.
Scope is not a tool argument or a grant. The
[host decides whether execution is allowed](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition).

## Read a file

For example, pass `{"relativePath":"lib/retry.dart","startLine":20,"lineCount":5}`
to `read_file` for lines 20 through 24, if present. `lineCount` is a maximum
number of lines, not an ending line. Both arguments are independently optional:
start defaults to line 1; omitting the count reads through EOF. Omitting both
reads the whole file.

The returned text is the exact, unnumbered substring, including its original
LF, CRLF or CR terminators. An empty file or a start past EOF yields a successful
empty selection. If more lines remain, the suggested next read starts at
`nextStartLine`. The plugin selects the text **after a whole-file read**: a
range neither bypasses the provider's size limit nor changes what the revision
identifies. Even a one-line selection carries the revision of the entire file.

## Patch an observed revision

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

## Create or delete a file

- `create_file`: `{"relativePath":"notes/draft.txt","content":""}` creates an
  empty file if the `notes` directory exists and the target is absent. Content
  is not trimmed. Success returns the new revision; `file_already_exists` means
  nothing was created or overwritten.
- `delete_file`: pass the path and an observed `expectedRevision`. The tool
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

For create, read and conditional delete across Chat and a real Git worktree,
use the [deterministic agent interaction](../../app/plugin_interactions_test/agent/environment_read_agent_integration_test.dart).
The separate [opt-in live-provider checks](../../docs/development/testing/live-providers.md#full-stack-api-key-tests)
exercise read and patch, not create/delete.
