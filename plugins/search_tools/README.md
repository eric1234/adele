# Search Tools

Use `search` for **content** and `glob` for **file paths**. Both are certain
`fileRead` operations on the Session's [authorized Environment](../../packages/environment/README.md#search-discovery).
Both report `workspace` scope, including root searches and file discovery.
`path` narrows a search within the workspace; it cannot select another scope.

The contribution describes search when the tool catalog is built. If the
provider reports `search_unavailable`, neither tool appears. Other discovery
failures propagate. See the [stock Git prerequisites](../git/processes.md#search-discovery).

Each catalog retains its observed profile. A changed installation can fail an
invocation; the tools never rediscover, retry, run a command or fall back to
ordinary file reads. A new catalog can observe different support.

## Search semantics

To find class declarations under `plugins/search_tools/lib`, pass `search`:

```json
{"pattern":"^(final )?class ","path":"plugins/search_tools/lib"}
```

`pattern` is a single-line regular expression in the provider's syntax
(stock: standard ripgrep regex), case-sensitive and line-oriented by default.
Prefer a known narrow `path`: a literal Environment-relative regular file or
directory. Omit it or use `""` or `"."` for root. Only `/` separates components;
spaces and glob characters are literal. A missing or unsafe scope fails rather
than broadening to root.

Each matching line gives a file path, one-based line number and bounded
display snippet. Snippets can be clipped or lossy. Use
[`read_file`](../filesystem_tools/README.md#read-a-file) for exact source and a
revision before editing.

## Glob semantics

`glob` takes a case-sensitive, Environment-relative POSIX pathname `pattern`,
not a separate `path`. `plugins/*/pubspec.yaml` matches manifests one directory
below `plugins`. `*` matches root files; `**` recurses. In the pinned matcher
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
`~/notes`. The top-level search `path` still records the canonical
workspace-relative query.

A read is a separate policy decision. Discovery does not guarantee readable
UTF-8 text or a file within the provider's read limit.

## What did the results cover?

Both tools respect `.gitignore`, `.ignore` and `.rgignore` by default. Set
`includeIgnored: true` to disable project ignore filtering. Hidden paths are
eligible unless ignored; Git metadata stays excluded. There is no fixed list
of excluded dependency or build directories. Naming a scope does not override
ignore rules.

Optional `limit` (1–100, default 100) counts matching lines for `search` or
regular-file paths for `glob` across the whole call. `complete` covers all
eligible matches, possibly none. `matchLimit` means an extra match was observed:
raise a small limit or narrow the query. Errors invalidate the whole call.
Host data includes canonical arguments, ordered matches, coverage, `truncated`,
`retainedCount`, Environment identity and observed engine/version.

## Validation

The [shared executables](lib/search_tools_plugin.dart) check argument shape and
use [Environment requests](../../packages/environment/lib/adele_environment.dart)
for Unicode, path normalization and bounds (1–512 UTF-16 code units per pattern,
4096 UTF-8 bytes per scope). The provider validates pattern syntax at execution.
Invalid syntax is a declared failure, not an empty result. For matching, ignore
and traversal cases see the [Git tests](../git/packages/backend/test/search_files_real_test.dart).

From the repository root, run `dart tools/adele.dart test --target NAME` with:

- `search_tools_plugin` for [native semantics and cancellation](test/search_tools_plugin_test.dart).
- `search_tools_backend` for [generated search calls](packages/backend/test/remote_search_integration_test.dart)
  and the [profile route](packages/backend/lib/search_tools_backend.dart).
- `adele_desktop` for [invocation and retirement tests](../../app/test/core/remote_model_tool_integration_test.dart).
- `adele_plugin_interactions` for [stock search followed by an authorized read](../../app/plugin_interactions_test/agent/environment_read_agent_integration_test.dart)
  and [workspace versus home reads after discovery](../../app/plugin_interactions_test/execution/external_file_read_interaction_test.dart).
