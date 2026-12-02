# AGENTS.md Backend

`agents_md_backend` is the pure-Dart AOT entrypoint for the stock root-level
AGENTS.md source, with PluginId `dev.adele.plugin.agents-md`.
[`bin/agents_md_backend.dart`](bin/agents_md_backend.dart) advertises one
inference-context extension with `failureMode: 'required'` and no capabilities or
startup arguments. PluginId belongs to the installation/connection, not the exposure.

[`AgentsMdBackend`](lib/agents_md_backend.dart) implements generated
`RemoteInferenceContextSourceService`. Each `snapshot` binds its opaque
`hostInvocationContext` and `authorizedEnvironmentReadServiceId` through public
`adele_plugin_backend_support.AdeleHostRequestMultiplexer`, constructs an
`AuthorizedEnvironmentReadServiceClient`, and calls `readFile('AGENTS.md')`.
It reuses `agentsMdInstructions` from `agents_md_plugin` to produce instruction
values. Session/Run strings are not read authority; the host-issued operation
context allowlists the read service on the exact connection generation and is
revoked at operation settlement, retirement, and termination. The host supplies
the captured Session's Environment read facet. The backend imports no app, kernel,
internal runtime, or Flutter implementation. This source uses only unary reads;
the shared transport's reverse process streaming grants it no process authority.
This is neither general symmetric RPC nor a sandbox.

Normal preparation installs `agents-md/backend.aot`, loaded through generic remote
extension activation. Root-only reread, `not_found`,
blank-file, exact-text/revision, and required-source semantics are maintained in
[the plugin README](../../README.md).

## Validation

The [integration suite](test/remote_agents_md_integration_test.dart) compiles the
shared host and this backend. Each case starts a fresh host and activates the
stock advertisement through the production desktop adapter. A controlled Session
read facet makes the exact root path, text, revision and failure visible across
generated reverse transport. The desktop and internal hosting packages are
test dependencies only.

After bootstrap with the [pinned SDK and native hooks](../../../../docs/development/testing.md#focused-inference-context-checks),
run `dart test test/remote_agents_md_integration_test.dart` from this directory.
For the whole target, including the [backend service and entrypoint tests](test/agents_md_backend_test.dart),
run `dart tools/adele.dart test --target agents_md_backend` from the repository
root. Both commands use ordinary Dart, not Flutter's test runner.
