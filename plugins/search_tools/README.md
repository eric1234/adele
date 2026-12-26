# Search Tools

Use `glob` to **find regular files** and `search` to **find matching lines** in
the Session's [selected Environment](../../packages/environment/README.md#search-discovery).
Both require a string `pattern` and accept a literal string `path`, boolean
`includeIgnored` and integer `limit`. Only `search` accepts integer `context`.

| `path` | Starting point | [Conservative](../conservative_tool_policy/README.md) |
| --- | --- | --- |
| Omitted, `""` or `"."` | Workspace root | Allow |
| `lib`, `~`, `./~/sdk` | Literal workspace path | Allow |
| `~/`, `~/sdk/lib` | Environment home or descendant | Ask |
| `/`, `/opt/flutter/lib` | Environment filesystem root or descendant | Ask |

Choose a narrow path. Only `/` separates components; spaces and glob characters
in `path` are literal. The prefix selects the origin **before** removing `.` and
redundant separators. `..` is invalid. A home or absolute address stays external
even inside the workspace. Missing or unsafe paths fail rather than widening the
search. Only the provider resolves paths.

Each invocation describes one certain `fileRead`. Native and remote tools use
[one authorized search](../../packages/model_tool/README.md#native-single-searches),
even at workspace root. A catalog shares one profile observation. Only baseline
`search_unavailable` omits both tools. Missing [scoped provider support](../../packages/environment/README.md#scoped-searches)
or a changed installation can fail a call; neither tool retries, probes again,
runs a command or falls back to reading files.

## Search semantics

To find class declarations under `plugins/search_tools/lib`, pass `search`:

```json
{"pattern":"^(final )?class ","path":"plugins/search_tools/lib"}
```

`pattern` is a single-line regular expression in the provider's syntax
(stock: standard ripgrep regex), case-sensitive and line-oriented by default.
`path` can name one regular file or a directory. Prefer distinctive terms:
adding a common alternative with `|` can crowd out relevant matches.

`context` (0–5, default 0) requests up to that many lines on **each side**
of each hit in the same file. `N:` marks a match and `N-` a neighbor; `--`
separates gaps with context enabled. Overlapping windows share rows. For
examples, try `"limit": 3, "context": 1`: the limit counts hits, so three
matches can return up to nine rows.

Snippets can be clipped or lossy. Use
[`read_file`](../filesystem_tools/README.md#read-a-file) for exact source and a
revision before editing.

## Glob semantics

`glob` matches a case-sensitive POSIX pathname `pattern` **relative to the
directory** named by `path`. Use `path: "plugins"` with `pattern: "*/pubspec.yaml"`
to find manifests one directory below `plugins`. A pattern cannot select an
origin: `~/build/**` with no `path` looks under a workspace directory named `~`.
`*` matches direct files; `**` recurses. In the pinned matcher
`**/` requires a directory level, so use `{*.dart,**/*.dart}` to include both
root and nested Dart files. Results identify regular files only, not contents,
directories or symbolic links.

## Read a discovered file

Pass the decoded file path from either tool unchanged as
[`read_file.path`](../filesystem_tools/README.md#read-a-file). For `search`,
use the `File` heading or, for an explicit file with no heading, `Scope`.
For `glob`, use a file record under `Files`. Both tools return the same
string in each structured match's `path`. For example, `notes` in a literal
workspace directory named `~` appears as `./~/notes`, not the home address
`~/notes`. The top-level `path` records the canonical query (`""` at workspace
root), not the match. Never prepend the directory or expand home.

For example, if `glob` returns `"~/sdk/lib/selectable_region.dart"`, use that
filename for `search`, then use the exact-file `Scope` for `read_file`:

```jsonl
{"path":"~/sdk/lib","pattern":"*region.dart","limit":5}
{"path":"~/sdk/lib/selectable_region.dart","pattern":"class SelectableRegion","limit":5}
{"path":"~/sdk/lib/selectable_region.dart"}
```

These are three independent calls and, with Conservative enabled, three
approvals. A match does not guarantee readable UTF-8 or a file within the
provider's read limit.

## What did the results cover?

Both tools respect `.gitignore`, `.ignore` and `.rgignore` by default. Set
`includeIgnored: true` to disable ignore filtering. [Stock Git](../git/processes.md#search-discovery)
starts at workspace root for workspace scopes. For external paths it starts
at the requested directory or the direct parent of an exact file. Hidden paths
are eligible unless ignored; Git metadata stays excluded. There is no fixed
list of excluded dependency or build directories.

Optional `limit` (1–100, default 100) counts matching lines for `search` or
regular-file paths for `glob` across the whole call. Only explicitly supplied
`limit` and `context` appear in canonical arguments. `complete` covers all
eligible matches, possibly none. `matchLimit` means an extra match was observed:
raise a small limit or narrow the query. Errors invalidate the whole call.
Host data includes canonical arguments, ordered matches, coverage, `truncated`,
`retainedCount`, Environment identity and observed engine/version.

With positive `context`, `contextLines` are separate from matches. Check
`contextIncomplete` independently: the snippet budget can omit neighbors even
with complete hit coverage, and the first extra hit ends collection. Reduce
`context` for a shorter reply or narrow the scope or pattern to see more around
each match.

## Validation

The [shared executables](lib/search_tools_plugin.dart) check argument shape and
use [ToolSearchQuery](../../packages/model_tool/lib/tool_search.dart) for
normalization and bounds (1–512 UTF-16 code units per pattern, 4,096 UTF-8 bytes
for canonical path components including separators, excluding origin or escape
prefixes). The provider validates pattern syntax at execution.
Invalid syntax is a declared failure, not an empty result. For matching, ignore
and traversal cases see the [Git tests](../git/packages/backend/test/search_files_real_test.dart).

From the repository root, run `dart tools/adele.dart test --target NAME` with:

- `search_tools_plugin` for [native semantics and cancellation](test/search_tools_plugin_test.dart).
- `search_tools_backend` for [generated search calls](packages/backend/test/remote_search_integration_test.dart)
  and the [profile route](packages/backend/lib/search_tools_backend.dart).
- `adele_desktop` for [invocation and retirement tests](../../app/test/core/remote_model_tool_integration_test.dart).
- `adele_plugin_interactions` for [independent approvals](../../app/plugin_interactions_test/execution/external_file_read_interaction_test.dart)
  and [disposable Git scopes](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart).
  Set `ADELE_REQUIRE_RIPGREP=1` to require compatible stock ripgrep.
