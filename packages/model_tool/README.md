# ADELE Model Tools

Public, Flutter-free model-tool contracts and their generated remote transport.
Plugins own tool behavior; the host owns [execution admission, policy and approval](../../docs/architecture/execution-model/tools-and-authorization.md)
and [operation-scoped Environment authority](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools).

## Entrypoints

- **Native:** register a `ModelToolContribution` at `modelToolContributions`.
  Materialize `ToolRegistration`s for the supplied Session, pairing a semantic
  `ToolId` and model-visible alias/schema with an exact `ToolExecutable`. See the
  [public contract](lib/adele_model_tool.dart) and [Command Tools registration](../../plugins/command_tools/lib/command_tools_plugin.dart).
- **Remote:** implement [`RemoteModelToolService`](lib/remote_model_tool.dart).
  Materialize descriptors with an opaque executable route, not just a model alias.
  The [Command Tools backend](../../plugins/command_tools/packages/backend/lib/command_tools_backend.dart)
  adapts the same tool semantics to the generated service.

The schema guides the model; `validateAndNormalize` produces the authoritative
`CanonicalToolArguments`. Do not classify transport or binding failures as bad
arguments. `describe` predicts effects and targets without performing them. Once
admitted, `execute` streams optional progress and one terminal `ToolOutcome`.
Keep model content separate from host diagnostics and report whether effects
are known to have occurred.

## Effect targets

`EffectDescription.targets` is an ordered list of `EffectTarget`s. Keep each URI
paired with its `FileSystemScope`, even when URIs repeat. The generated tool
reply and policy snapshot both carry `targets` as objects with `uri` and `scope`:

- If all effects are `fileRead` or `fileMutation`, supply at least one target
  and declare `workspace` or `external` on every target.
- With no file effects, use explicit `null` on each target. A command's working
  directory does not describe the extent of its effects.
- File and non-file effects can occur together with scoped and unscoped targets.
  There is no correspondence between effect and target positions.

The executable declares scope, not the model. Do not infer it from a URI, tool
name, arguments or summary. Missing or invalid fields are contract failures, not
policy decisions.

### Native single-file reads

Implement `SingleFileReadTool` to use one registration for workspace and external
files. Normalize the `path` string with [EnvironmentFileAddress.parse and render](../environment/README.md#provider-file-addresses).
Describe just `fileRead`, with no uncertainty and one scoped target. For a
workspace address keep the workspace URI and use the existing read facet. For
home or filesystem root use `EffectTarget.externalFile` with the captured
Environment ID and typed address. The `adele-external-file` URI encodes the ID,
origin and literal components separately. `SingleFileReadTool.externalRequest`
checks that description against canonical arguments without resolving the URI.

Only [authorized external dispatch](../../docs/architecture/contracts-and-capabilities/operation-authority.md#native-single-file-reads)
supplies `execute` with `readExternalFile`. Call it once, without arguments,
while the execution stream is active. Absence is not permission to use another
service. See the [stock `read_file` implementation](../../plugins/filesystem_tools/lib/filesystem_tools_plugin.dart).

### Native single searches

Implement [`SingleSearchTool`](lib/tool_search.dart) with one `searchOperation`
per registration: `discovery` (filename glob) or `content` (line regex). Do not
combine it with `SingleFileReadTool`. Both operations accept workspace, home and
filesystem-root scopes. During materialization, get the catalog's observation
with `context.requireHostService<EnvironmentSearchProfile>()`. This is immutable
data shared with the host binding, not an execution service. Use
`AuthorizedEnvironmentAuthority` for identity and liveness as in
[stock Search Tools](../../plugins/search_tools/lib/search_tools_plugin.dart).
Calling the description facet's `describeSearch()` separately requests a fresh
observation. Only `search_unavailable` means absent support.

- Return `ToolSearchQuery.normalize(operation, profile, proposed).arguments`.
  Supply a verbatim string `pattern`, optional literal string `path` (default
  workspace root), optional boolean `includeIgnored` (default false) and optional
  integer `limit`. Only `content` accepts optional integer `context`. Keep
  both integers out of the snapshot when omitted; the request applies the
  [Environment defaults and bounds](../environment/README.md#search-discovery).
- In `describe`, use `ToolSearchQuery.canonical(operation, profile, arguments)`
  and its `target(environmentId)` as the only target of one certain `fileRead`.
  The host checks the normalized proposal, snapshot and prediction independently.
- Only [authorized dispatch](../../docs/architecture/contracts-and-capabilities/operation-authority.md#native-single-searches)
  supplies `discoverFiles` or `searchContent` to `execute`. Call the matching
  callback once without arguments and listen once. Use the query's
  `scope.fileAddress(path).render()` for returned origin-relative paths. A match
  never authorizes a file read. See the [native probes](../../app/test/core/model_tool_single_search_test.dart).

## Remote materialization

`RemoteModelToolMaterialization` describes the captured Session and optional
Environment. A supplied `shellProfile` or `searchProfile` requires an Environment
ID. This snapshot does not authorize execution or a new binding lookup.

The generic host requests shell discovery only for an exposure declaring
`authorizedEnvironmentShellServiceId`. A null profile means that the exposure
requested no shell description or the captured Environment explicitly reported
`shell_unavailable`. Unexpected discovery failures must remain failures, not a
silent null profile or fallback interpreter.

Use `RemoteEnvironmentShellProfile.fromLocal` / `toLocal` to preserve the
provider's exact [Environment shell profile](../environment/lib/adele_environment.dart).

Declaring any search service requests one search observation.
Only `search_unavailable` yields a null profile for that dependency. Omit search
descriptors in that case; unrelated tools may remain. Otherwise retain the
`RemoteEnvironmentSearchProfile` with the exact executable route, not as shared
backend state. A descriptor requesting the parameterized, workspace-only
`authorizedEnvironmentSearchServiceId` must describe only a certain `fileRead`
and may additionally request independently declared file reads.
See the [remote probe](../../app/test/core/fixtures/remote_model_tool_probe.dart).

For **one fixed search**, declare the generated service ID in `hostServices`
and list it alone in that descriptor's `executionHostServices`:

| Operation | Service ID | Generated client method |
| --- | --- | --- |
| `discovery` | `authorizedEnvironmentSingleFileDiscoveryServiceId` | `discoverAuthorizedFiles()` |
| `content` | `authorizedEnvironmentSingleContentSearchServiceId` | `searchAuthorizedContent()` |

The exposure shares the [catalog observation and query rules](#native-single-searches)
with the host, even with both operations and ordinary search among its tools.
Use `searchProfile.toLocal()` for normalization and description. During execution
bind the matching client with `AdeleHostRequestMultiplexer.bind` and listen once.
The same empty request applies at every origin. The stream returns the validated
`EnvironmentFileDiscoveryResult` or `EnvironmentContentSearchResult`; use the
canonical scope to render paths. Failure or cancellation does not permit replay.

Materialization, argument validation and effect description receive no invocation
authority. Only execution can receive the host-issued operation context; an empty
service set needs no token.

For a [remote single-file route](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools),
declare `authorizedEnvironmentReadServiceId` and `authorizedEnvironmentExternalFileReadServiceId`
in the exposure's `hostServices` and exactly that pair in the descriptor's
`executionHostServices`. Follow the [same normalization and description rules](#native-single-file-reads).
Bind the generated client with `AdeleHostRequestMultiplexer.bind` for this execution
only. A workspace call gets the ordinary read service; an external call gets only
`AuthorizedEnvironmentExternalFileReadServiceClient.readExternalFile()` with no
arguments. A failed attempt consumes the reader too.

## Validation

See the [native value tests](test/model_tool_test.dart) and [remote contract tests](test/remote_model_tool_test.dart)
for materialization, failure translation and execution streams. After bootstrap,
`dart tools/adele.dart test --target adele_model_tool` regenerates contracts and
runs this package's tests.
