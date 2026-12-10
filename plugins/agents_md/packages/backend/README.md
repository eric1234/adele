# AGENTS.md backend

Normal desktop preparation installs `agents-md/backend.aot`. The [entrypoint](bin/agents_md_backend.dart)
advertises `dev.adele.plugin.agents-md.instructions` as a required
`inferenceContextSource`, not a Capability. Activation registers the source;
it does not read a file or require a Session.

On each `snapshot`, [`AgentsMdBackend`](lib/agents_md_backend.dart) binds the
operation's `hostInvocationContext` to `AuthorizedEnvironmentReadService` and
requests `readFile('AGENTS.md')`. The host supplies the captured Session's read
facet; the Session and Run ID arguments cannot select a directory or confer
authority. There is no arbitrary host filesystem, mutation or process grant.
The backend passes the result to the [shared root-file semantics](../../README.md#what-reaches-the-model).
For binding checks and revocation, see [remote inference sources](../../../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-inference-sources).

## Validation

The [service tests](test/agents_md_backend_test.dart) distinguish a missing
file from a transport error with the same `not_found` code. The [AOT integration
suite](test/remote_agents_md_integration_test.dart) activates the advertised
source through the production desktop adapter and observes its reverse reads,
exact text, revisions and failures through a controlled Environment facet.

After [bootstrap](../../../../docs/development/toolchain.md), run
`dart test test/remote_agents_md_integration_test.dart` from this directory for
that path, or `dart tools/adele.dart test --target agents_md_backend` from the
repository root for the whole backend. The [host authority tests](../../../../app/test/core/remote_inference_context_integration_test.dart)
cover retirement during a read; they do not replace the stock AOT test.
