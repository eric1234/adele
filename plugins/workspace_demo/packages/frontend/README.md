# Workspace Demo Frontend

`workspace_demo_frontend` is the interpreted Flutter reference frontend. It is
a plugin implementation package, neither an ADELE public API nor an internal
host package.

Production dependencies are Flutter and `workspace_demo_contract`, not the
sibling backend, ADELE internal packages, or `adele_desktop`.

The smoke adapter compiles this source to EVC. `buildWorkspaceDemo` awaits a
typed directory listing; selecting a file reads its text through the same bridge.
An invalidated request or a disposed widget must not publish a late selection.

The adapter uses explicit `Compiler.entrypoints` and `$Value`-preserving wrappers.
The interpreted widget keeps a disposal flag because `State.mounted` is
unavailable, and uses explicit first/second buttons because `dart_eval 0.8.5`
miscompiles a captured loop index. These are not public plugin conventions.

The [widget suite](test/desktop/workspace_demo_eval_test.dart) compiles the actual
entrypoint in memory with the private eval bridge and a controlled typed service.
It tests selection, cancellation and disposal without starting a backend.
`plugin_runtime` is test-only, for the pending-read `PluginConnectionClosed`
failure. After repository bootstrap, run `flutter test --no-pub test/desktop/workspace_demo_eval_test.dart`
from this package, or `dart tools/adele.dart test --target workspace_demo_frontend`
from the repository root.
