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

Declaring `authorizedEnvironmentSearchServiceId` requests one search observation.
Only `search_unavailable` yields a null profile for that dependency. Omit search
descriptors in that case; unrelated tools may remain. Otherwise retain the
`RemoteEnvironmentSearchProfile` with the exact executable route, not as shared
backend state. A descriptor requesting search must describe only a certain
`sourceRead` and may additionally request independently declared file reads.
See the [remote probe](../../app/test/core/fixtures/remote_model_tool_probe.dart).

Materialization, argument validation and effect description receive no invocation
authority. Only execution can receive the host-issued operation context; an empty
service set needs no token.

## Validation

See the [native value tests](test/model_tool_test.dart) and [remote contract tests](test/remote_model_tool_test.dart)
for materialization, failure translation and execution streams. After bootstrap,
`dart tools/adele.dart test --target adele_model_tool` regenerates contracts and
runs this package's tests.
