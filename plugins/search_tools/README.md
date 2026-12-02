# Search Tools

Search Tools owns two stock read-only discovery operations over a
Session-authorized Environment: regex content `search`, then pathname `glob`.
The contribution materializes them in that deterministic order:

| Identity | Value |
| --- | --- |
| Plugin, `searchToolsPluginId` | `dev.adele.plugin.search-tools` |
| Contribution, `searchToolsExtensionId` | `dev.adele.plugin.search-tools.model-tools` |
| Tool, `searchToolId` | `dev.adele.plugin.search-tools.search` |
| Search model alias | `search` |
| Tool, `globToolId` | `dev.adele.plugin.search-tools.glob` |
| Glob model alias | `glob` |

Search owns argument validation, regular-expression matching, traversal, stock exclusions,
budgets, and result diagnostics. It does not own Environment identity/lifecycle,
general filesystem access, Capability provider resolution, application
policy/approval, UI presentation, or generic model-tool execution mechanics.
Those boundaries belong to [Environment](../../packages/environment/README.md),
the [model-tool API](../../packages/model_tool/lib/adele_model_tool.dart), and
[remote model-tool architecture](../../docs/architecture/contracts-and-capabilities.md#remote-model-tools).

## Current Composition

The pure-Dart root package, `search_tools_plugin`, supplies shared semantics.
The `search_tools_backend` package adapts them for an AOT backend. Current stock
[preparation](../../tools/backend_artifacts.dart) assembles a `search-tools`
installation with `backend.aot` only;
[frontend preparation](../../tools/frontend_artifacts.dart) supplies no dedicated
Search frontend.

The backend advertises its contribution at the existing
`dev.adele.extension.model-tools` extension point, not a Capability exposure.
Normal activation discovers the prepared installation and registers the advertised
contribution through generic remote adapters. Production `app/lib/**` has no
Search package import, static Search activation, or in-process fallback.
`SearchToolsPlugin.activate` remains available for explicit local composition,
not as a substitute when the prepared backend is missing.

## Authority

Search requires only Session-authorized Environment read access. Exposure
`hostServices` declares `authorizedEnvironmentRead` as a dependency to capture;
the tool descriptor's `executionHostServices` requires that same read service.
Neither declaration grants permission by itself.

Remote materialization and argument validation use `SearchExecutable.unbound()`;
description receives captured identity but no read client. None of these phases
receives arbitrary filesystem authority. Only execution through the normal host
policy path receives a fresh operation-scoped authorized read service, used for
`readDirectory` and `readFile`. Transported Session/Environment IDs cannot select
another Environment: the host supplies authority over the exact captured binding.
No mutation or process service is granted.

Search describes a certain `sourceRead` effect for its canonical scope; the host
owns authorization and any approval requirements. Execution authority ends with
the enclosing operation's settlement, cancellation, or retirement, without
retargeting stale bindings. This host-service boundary is not an OS sandbox.
See [Environment](../../packages/environment/README.md) and
[operation-scoped host calls](../../docs/architecture/contracts-and-capabilities.md#operation-scoped-host-calls).

## Search Semantics

- Required `pattern` is a nonempty, single-line, NUL-free regular-expression
  string of at most 256 UTF-16 code units. Single-line excludes LF (`\n`), CR
  (`\r`), U+2028, and U+2029. Matching uses Dart's `dart:core RegExp` with
  ECMAScript-style syntax and default flags (case-sensitive, no multiline,
  dotAll, or Unicode mode). Patterns are applied independently to each text line,
  never across lines. Alternation (`foo|bar`), classes (`[a-z]+`), and anchors
  (`^foo$`) are supported; escape metacharacters to match them literally
  (for example, `a\.*` matches `a` followed by zero or more literal dots).
  Invalid regex syntax is rejected during argument validation, before description
  or Environment reads. `query` is not accepted as an alias.
  `path` is the only optional argument; omitted or empty scope searches the
  Environment root. Directory scopes recurse; file scopes search only that file.
- Paths stay Environment-relative. Validation canonicalizes redundant `/` and `.`
  segments and rejects a leading `/`, `..` segments, NUL, and malformed Unicode. The
  Environment provider owns filesystem confinement and read eligibility. A failed
  requested scope never broadens to root.
- Stock traversal skips directories named `.git`, `.dart_tool`, `build`, and
  `node_modules`, case-insensitively. An explicit scope is rejected before
  file/directory lookup if any canonical path segment matches one of those names
  case-insensitively, including the final segment even if it would resolve to a
  file. This is a stock Search rule, not `.gitignore` interpretation or a
  configurable exclusion system.
- Directory entries are sorted by relative path and traversed depth-first; matching
  lines retain ascending line order. Each matching line yields one result with
  Environment-relative path, one-based line number, and a bounded snippet.
  Multiple occurrences still produce one result; zero-length matches count.
  The first match's span positions the snippet. A match larger than the snippet
  budget is clipped, not returned in full.
- Current budgets are 100 matching lines, 10,000 visited entries, 16 MiB admitted
  for searching, and 32 failed file reads. Snippets are bounded to 500 UTF-16 code
  units without splitting surrogate pairs. The byte budget applies after a whole
  file read, not as a bound on all provider I/O.
- Structured results distinguish `truncated` (a resource limit stopped searching)
  from `incomplete` (nested Environment read failures caused skips), and include
  stop reasons and counters. Partial results can be successful; success or "No
  matches" does not imply exhaustive coverage. Requested-scope failures and
  binding/infrastructure failures remain failures rather than skipped-success
  results.

Source and semantic tests below define the exact limits, validation rules, and
failure behavior; the backend reuses that implementation rather than maintaining
a second search algorithm.

## Glob Semantics

- `glob` accepts exactly one required string `pattern`, bounded to 512 UTF-16
  code units. Empty, absolute, NUL-containing, malformed Unicode, parent `..`
  segments, invalid glob syntax, and additional arguments are rejected before reads.
- Parsing and matching use the maintained Dart `package:glob`, with an explicit
  POSIX context, `/` separators, and case-sensitive matching on every host.
  Validation initializes the pinned matcher before any reads, rejecting
  expressions it cannot evaluate even if its parser accepts them.
  Syntax is preserved rather than rewritten. Backslash is glob escaping, not a
  Windows separator. In the pinned matcher, `**/` requires a slash: use
  `xyz/{*,**/*}_test.rb` to include both immediate and deeper test paths.
- `*` discovers immediate root entries, `xyz/*` immediate children of `xyz`,
  `**` recursive entries, and `plugins/*/pubspec.yaml` structurally scoped manifests.
  The root itself is never returned. Results contain `relativePath` and generic
  Environment `kind`: `file`, `directory`, or `other`. Directories may match and
  be traversed; `other` entries are returned but never traversed.
- Pure Dart traversal obtains candidates exclusively through authorized
  `readDirectory`, never file-content reads, local-host glob enumeration, or a
  process. A plain literal directory prefix narrows traversal: ancestor listings
  establish that each prefix component is a directory before it is read, without
  walking unrelated subtrees. Absent, file, or `other` prefix entries yield no
  descendants; unreadable required directories remain failures. Prefix resolution
  counts toward the entry budget. Nonrecursive patterns have a finite structural
  depth. Syntax-bearing prefixes are handled
  conservatively, with package:glob alone deciding matches.
- The same stock directory exclusions as Search apply case-insensitively:
  `.git`, `.dart_tool`, `build`, and `node_modules`. Excluded directories and all
  descendants are neither returned nor traversed, even for explicit patterns.
  This is not Git/ignore-file interpretation. No-match output discloses exclusions.
- Traversal is deterministic; retained matches are sorted lexically by relative
  path. At most 100 matches are retained and 10,000 entries visited. A further
  match/entry stops discovery with `truncated`, `stopReason` (`max_matches` or
  `max_entries`), `stopLimit`, `entriesVisited`, and `retainedMatchCount`.
  Nested directory read failures set `incomplete` and `failedDirectoryReads`,
  with model-visible diagnostics. Initial required-root failures remain failures;
  discovery never falls back to another root. Binding/infrastructure failures abort.
- Host results also retain the canonical `pattern`, `matches`, and `environmentId`.
  Glob describes `sourceRead`, capturing the same exact Session Environment binding
  as Search. Metadata, validation, and description perform no reads; only execution
  receives operation-scoped `authorizedEnvironmentRead`. No mutation/process
  authority, new Environment capability, or application filesystem layer is added.

## Boundaries And Dependencies

The [root package](pubspec.yaml) depends on public Environment, model-tool,
and plugin APIs, plus direct `glob` and `path` dependencies for portable pathname matching. The [backend](packages/backend/pubspec.yaml) depends on the root
semantics and public contract, Environment, model-tool, product, and backend-support
APIs. Neither package's production code imports Flutter, application code,
internal host implementations, or another stock plugin's implementation. Search consumes authorized Environment
reads rather than opening host files or invoking a native search command.
See [dependency rules](../../docs/architecture/dependency-rules.md).

## Source And Validation Map

| Anchor | Responsibility |
| --- | --- |
| [`lib/search_tools_plugin.dart`](lib/search_tools_plugin.dart): `SearchToolsPlugin`, `SearchExecutable` | Identities, contribution, shared validation/effects, search, and results. |
| [`lib/src/glob.dart`](lib/src/glob.dart): `GlobExecutable` | Shared Glob validation, effects, bounded directory discovery, and results. |
| [`test/search_tools_plugin_test.dart`](test/search_tools_plugin_test.dart) | Semantic behavior, scope/confinement validation, ordering, bounds, partial results, and liveness. |
| [`packages/backend/lib/search_tools_backend.dart`](packages/backend/lib/search_tools_backend.dart): `SearchToolsBackend` | Remote service adaptation and operation-scoped generated reads. |
| [`packages/backend/bin/search_tools_backend.dart`](packages/backend/bin/search_tools_backend.dart): `main` | Ready advertisement, routing, host-response multiplexing, and shutdown. |
| [`packages/backend/test/search_tools_backend_test.dart`](packages/backend/test/search_tools_backend_test.dart) | Descriptor/semantic parity, authority-free preparation, token-bound reads, and failures. |
| [`packages/backend/test/search_tools_entrypoint_test.dart`](packages/backend/test/search_tools_entrypoint_test.dart) | Extension-only advertisement, generated transport, cancellation, and shutdown. |
| [Native hosted effects](packages/backend/test/native_search_tool_effects_test.dart) | Registers Search in process and checks that approval retains the `sourceRead` effect for `search` and `glob` without reading files. See [focused native commands](../../docs/development/testing.md#focused-native-model-tool-checks). |
| [`packages/backend/test/remote_search_integration_test.dart`](packages/backend/test/remote_search_integration_test.dart) | Stock AOT advertisement and Search semantics through generated calls: canonical scopes, sorted matches, exclusions, truncation versus skipped reads. Runs in `search_tools_backend` with `dart test`. |

Both packages are maintained analysis/test targets in
[`tools/adele.dart`](../../tools/adele.dart). Prepared installation shape is covered
by the [stock publication suite](../../test/tools/stock_installation_publication_test.dart).
The [desktop authority suite](../../app/test/core/remote_model_tool_integration_test.dart)
uses Search to check exact Session/facet capture, retirement and cancellation.
For Search surviving Filesystem retirement or searching only the authorized Git
worktree, use the [stock interaction suite](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart).
See [focused commands](../../docs/development/testing.md#focused-remote-model-tool-checks).
The [normal product workbench interaction](../../docs/development/testing.md#focused-normal-product-workbench-checks)
checks that a rejected Search startup leaves Chat and the other stock tools active.
