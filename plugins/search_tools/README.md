# Search Tools

Use `search` when you know something about a file's **contents** and `glob`
when you know something about its **path**. Both describe a `sourceRead` in
the current Session's [authorized Environment](../../packages/environment/README.md#files-and-authority).
Neither accepts an Environment selector, walks the host filesystem, or launches
a process. `glob` only reads directory listings; `search` can also read files.

## Search semantics

To find class declarations under `plugins/search_tools/lib`, pass `search`:

```json
{"pattern":"^(final )?class ","path":"plugins/search_tools/lib"}
```

`pattern` is a case-sensitive Dart `RegExp` with default flags, matched one
line at a time. Escape regex metacharacters when looking for literal text.
Choose the narrowest useful `path`: a file searches just that file; a directory
searches its subtree; an omitted or empty path selects the Environment root.
A missing or unreadable requested scope fails; it never broadens to root.

Search visits each directory's entries in relative-path order, depth first.
Within a file it reports matching lines in source order, once per line even if
the pattern occurs several times. Each hit gives an Environment-relative path,
one-based line number and bounded snippet around the first match. Use that path
and line with [`read_file`](../filesystem_tools/README.md#read-a-file) for exact
source and a revision before editing; a snippet need not show the whole line.

## Glob semantics

Pass `glob` a `pattern`, not a separate `path`. For example,
`{"pattern":"plugins/*/pubspec.yaml"}` finds manifests one directory below
`plugins`. Matching uses case-sensitive POSIX paths on every host: `/` is the
separator, backslash an escape. `*` matches immediate root entries; `**`
recurses. In the pinned matcher `**/` **requires a slash**:
`xyz/**/*_test.rb` misses `xyz/a_test.rb`. Use `xyz/{*,**/*}_test.rb` to
include both that file and `xyz/nested/b_test.rb`.

A literal directory prefix narrows the walk. Glob checks the prefix against
ancestor listings rather than traversing unrelated subtrees. If a prefix is
absent or not a directory, it has no descendants; if a required directory
(including the root) cannot be read, the invocation fails. Results are sorted
lexically by relative path and include the entry kind. Directories can match
as well as be traversed; `other` entries can match but are never traversed.

## What did the results cover?

Both walks skip directories named `.git`, `.dart_tool`, `build`, or
`node_modules`, case-insensitively; neither interprets `.gitignore`. An
explicit `search` scope containing one of those names as a segment fails
before lookup. A `glob` such as `build/**` instead succeeds with no matches
and performs no read.

Check both coverage flags, including on **No matches**:

- `truncated` means a budget stopped traversal. Both tools bound matches and
  visited entries; content search also bounds searched bytes and failed file
  reads. Narrow the scope or pattern rather than treating the retained hits as
  the complete set.
- `incomplete` means a nested read failed and paths were skipped. It can be
  true with or without truncation. Exclusions are intentional, not read
  failures. Losing the Environment binding fails the invocation rather than
  returning a successful partial search.

## Validation

Change content matching in [`SearchExecutable`](lib/search_tools_plugin.dart)
or pathname discovery in [`GlobExecutable`](lib/src/glob.dart). Their
[semantic tests](test/search_tools_plugin_test.dart) are the first stop for
pattern examples, scope and prefix failures, exact limits, and result order.
From the repository root: `dart tools/adele.dart test --target search_tools_plugin`.

For remote behavior, the [backend adapter](packages/backend/lib/search_tools_backend.dart)
reuses both executables. Target `search_tools_backend` covers generated reads
and [Search through the stock backend](packages/backend/test/remote_search_integration_test.dart).
For a stale binding rather than a matching problem, use the [desktop authority tests](../../app/test/core/remote_model_tool_integration_test.dart);
for worktree confinement with the Git provider, use the [stock interaction test](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart).
