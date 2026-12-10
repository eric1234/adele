# Workspace Demo Plugin

`workspace_demo` is ADELE's internal source-plugin reference fixture. Its stable
plugin ID is `dev.adele.workspace-demo`; that ID is distinct from this
repository directory and from all Dart package names below.

The nested Dart workspace has a pure-Dart contract package with sibling backend
and frontend consumers:

```text
workspace_demo_contract
          ^
          |-- workspace_demo_backend
          `-- workspace_demo_frontend
```

The frontend and backend never depend on one another. Plugin production code
does not depend on ADELE's internal `plugin_runtime`, `plugin_builder`,
`agent_kernel`, or `adele_desktop` packages. The backend integration test uses
`plugin_runtime` only as a development dependency to exercise the host boundary.

To build the example, use the [development-runtime smoke setup and command](../../docs/development/testing/native.md#native-build-and-runtime-smoke).
It selects this fixture explicitly via `ADELE_DEVELOPMENT_PLUGIN_DIRECTORY`;
it does not discover an installed plugin or exercise normal application startup.
To change the build inputs or diagnose a failed build, start with the
[source manifest](adele_plugin.yaml) and [Plugin Builder's reference build](../../packages/plugin_builder/README.md#build-the-reference-plugin).

The [contract](packages/contract/README.md) owns the annotated filesystem
service and its generated native bindings. The [public contract guide](../../packages/contract/README.md#author-a-contract)
uses its `listDirectory` call as a worked example from declaration to dispatcher.

The [backend](packages/backend/README.md) confines file access to the development
root and serves that contract through the shared backend host.

The [frontend](packages/frontend/README.md) remains an interpreted fixture with
its own small typed async eval bridge, backed by the native generated client.
It does not use the generic generated eval-client path; the native sibling is not
its interpreted client artifact.

For focused validation, choose `workspace_demo_contract` for generated-client
behavior, `workspace_demo_backend`
for filesystem behavior and real shared-host calls, or `workspace_demo_frontend`
for the interpreted widget against a controlled service. The private smoke bridge
probe in [`app/test/`](../../app/test/development_workspace_demo_eval_test.dart)
checks active service failure without mounting this frontend.
