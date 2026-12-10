# Plugin Builder

`plugin_builder` is the internal pure-Dart builder for the Workspace Demo
reference build. It also provides the single-snapshot compiler used by desktop
tooling. It is not a plugin dependency, a Flutter frontend compiler, or an
installer. For normal Linux `run` or `build`, go to [desktop tooling](#desktop-tooling).

## Build the reference plugin

To run the maintained example, follow the [development runtime smoke setup](../../docs/development/testing/native.md#native-build-and-runtime-smoke)
and run `xvfb-run -a dart tools/adele.dart smoke linux --profile` from the
bootstrapped repository root. To change what it builds, start with the
[Workspace Demo source manifest](../../plugins/workspace_demo/adele_plugin.yaml)
and [`DevelopmentPluginBuilder`](lib/src/development_plugin_builder.dart):

1. **Select the contract.** `prepareBackend` takes the repository root, plugin
   directory, Dart and Flutter executables, and expected version strings. Its
   narrow reader takes the ID, contract and backend paths, and backend entrypoint
   from `adele_plugin.yaml`; this is not a general YAML schema. After checking
   `dart --version` for success and the expected text on stdout or stderr, it
   reads the contract package name from its `pubspec.yaml`
   and runs [contract_codegen](../contract_codegen/README.md) with `--source`
   pointing to the absolute `lib/<package-name>.dart`. This writes or refreshes
   the ignored sibling `.g.dart` for that contract only, rather than checking
   freshness or generating every configured contract. A missing source or failed
   generation stops preparation before Flutter or compilation runs.
2. **Build the backend.** The later `flutter --version --machine` check only
   matches `frameworkVersion` text on stdout. The version checks do not prove
   both executables come from the [pinned SDK](../../docs/development/toolchain.md#select-the-integrated-sdk).
   The builder creates a fresh `.dart_tool/adele/development-runtime/plugins/<id>/builds/<buildId>/`,
   runs `dart pub get` in the backend package and compiles its entrypoint to
   `backend.aot`. Inspect the failing stage's `PluginBuildDiagnostic` for its
   command, working directory, exit code, stdout and stderr. Completed backend
   compiler invocations also leave `backend.stdout.txt` and `backend.stderr.txt`
   in that build directory, even on a nonzero exit.
3. **Finish and publish.** `PluginBuildResult.frontendArtifact` is a destination,
   not a compiled frontend. The [smoke caller](../../app/tool/development_runtime_smoke/development_plugin_runtime.dart)
   uses `buildBackendHost` for the separate shared host AOT, starts the backend
   and compiles `frontend.evc` itself. Only when both artifact files exist can
   `DevelopmentPluginBuilder.activate` rename a temporary file to the plugin's
   `current.json`. It publishes paths; it does not validate bytecode, start a
   component, register contributions or write an installed manifest.

The [builder tests](test/development_plugin_builder_test.dart) use an isolated
manifest and fake tools to distinguish selected-source generation failures,
compiler diagnostics and refusal to publish an incomplete build.

## Compile one AOT snapshot

Use [`compileAotSnapshot`](lib/src/development_plugin_builder.dart) when the
caller already knows the Dart executable, working directory, entrypoint, output
and diagnostic stage. It creates the artifact parent and runs `dart compile
aot-snapshot`; it does not select an SDK, resolve dependencies, generate code or
cache the result. Optional `depfile` and `packageConfig` paths are caller-owned.
A compiler that cannot start throws `PluginBuildFailure` without a process
diagnostic. Otherwise the optional diagnostic callback runs and is awaited
*before* a nonzero exit or missing artifact is reported. See the [compiler tests](test/compile_aot_snapshot_test.dart)
for exact arguments and failure cases. From the root the focused target is
`dart tools/adele.dart test --target plugin_builder`.

## Desktop Tooling

Linux desktop preparation shares `compileAotSnapshot`, **not** the reference
manifest reader, fresh-build workflow or `current.json`. [`prepareDesktopPluginDefines`](../../tools/backend_artifacts.dart)
selects the Flutter SDK's bundled Dart and matching `dartaotruntime`, runs
configured contract generation before component preparation, selects stock
backend sources, and assembles the installations. [Frontend preparation](../../tools/frontend_artifacts.dart)
uses Flutter harnesses under `app/tool/`. The checkout tooling verifies and
publishes immutable snapshots and separate startup arguments; the runtime
discovers [installed manifests](../../docs/architecture/plugin-layout.md#prepared-installation-snapshot),
not sources to compile. See [desktop plugin artifacts](../../docs/development/toolchain/desktop-artifacts.md)
for the build command, cache diagnosis and deployment paths.
