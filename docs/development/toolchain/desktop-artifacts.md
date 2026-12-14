# Desktop plugin artifacts

Role: Prepare and diagnose a stock Linux x64 installation from a source checkout.
For a failed build or a suspected cache miss, start with [diagnostics](#diagnostics).

## Local plugin compilation

After [bootstrap and native setup](../toolchain.md), use `dart tools/adele.dart
build linux --profile` to reproduce preparation without launching the app.
`run linux` prepares the same plugins before starting Flutter. Both use the
normal `app/lib/main.dart`, even in release mode. The trusted development-only
Session Evaluator is part of this checkout composition. A release-mode build
still needs the checkout artifacts and SDK; it is not a portable distribution.

| What needs changing? | Owner |
| --- | --- |
| Stock backend source entrypoint, shared host AOT, installation manifests or copied declaration schemas | [`prepareDesktopPluginDefines`](../../../tools/backend_artifacts.dart). Compile backends from the workspace root, outside the app's native-hook dependency graph. A raw AOT snapshot does not deliver native assets. |
| Compiler or inputs for an interpreted frontend | [`prepareDesktopFrontendArtifacts`](../../../tools/frontend_artifacts.dart) selects the Flutter harness under [`app/tool/`](../../../app/tool/); [stock descriptors](../../../tools/stock_frontend_descriptors.dart) describe the installed operations and presentations. Compilation grants no runtime authority. |
| Startup or readiness after a successful build | [Application backend startup](../../../app/README.md#normal-backend-startup) and [frontend activation](../../../app/README.md#prepared-frontend-activation) share a [prepared catalog](../../../packages/plugin_runtime/README.md#prepared-catalog). The installation can declare either, both or neither component. A valid manifest is not a ready backend or a working view. |

The runtime loads prepared artifacts; it neither compiles missing source nor
substitutes stock implementations. Source remains the canonical plugin
distribution form. Rebuild host and backend snapshots together after a wire
change, even if the pre-release protocol version did not change. Keep frontend
EVCs (evaluator bytecode) and their descriptors together too. See the
[transport version policy](../../architecture/contracts-and-capabilities.md#transport-version-policy).

The [reference `DevelopmentPluginBuilder`](../../../packages/plugin_builder/README.md)
is a different path. It reads a source/build manifest, generates the selected
plugin contract, and prepares the backend in a fresh build directory. The caller
builds the frontend; `activate` publishes a development `current.json` pointer,
not a running component. Neither this pointer nor the separate [runtime smoke
fixture](../testing/native.md#native-build-and-runtime-smoke) repairs a normal
checkout deployment.

### Reproduce a frontend compile

To isolate an EVC compiler failure, start from the bootstrapped repository root
with current generated parts. Run only one Flutter command using `app/build/` at
a time. For example:

```sh
root="$PWD"
out=$(mktemp -d)
(
  cd "$root/app" || exit 1
  ADELE_REPOSITORY_ROOT="$root" ADELE_CHAT_FRONTEND_OUTPUT="$out/chat.evc" \
    flutter test --no-pub --concurrency 1 tool/compile_chat_frontend.dart
)
```

Use a fresh output path, never a published cache entry. For another frontend
take the selector, output variable and harness from the [frontend tool](../../../tools/frontend_artifacts.dart).
These are compile-time inputs, not runtime settings. A generated eval client
comes from the annotated contract; the harness's native imports still need the
generated Dart parts. A standalone EVC does not update the installation. Rerun
the maintained launcher to publish it with matching metadata.

## Compiled preparation tools

Linux `run` and `build` prepare or reuse [AOT versions of the generator and
discovery worker](../../../tools/desktop_tool_artifacts.dart) and execute them
with the selected Flutter SDK's matching `dartaotruntime`. They are checkout
tools, not installed plugins. On a warm build the generator still validates all
configured contracts **before** discovery; [generation receipts](../../../packages/contract_codegen/README.md#incremental-linux-preparation)
can avoid fresh semantic resolution, not the check. Discovery runs again before
publication. A missing/damaged tool can be rebuilt; a compile or validation
failure never selects an older tool. Bootstrap, ordinary tests and explicit
generation/check do not depend on this AOT preparation path.

## Artifact identity and invalidation

Look at **which component** reported a miss. The [checkout cache](../../../tools/desktop_artifact_cache.dart)
under `.dart_tool/adele/desktop-plugins/` tracks the shared host, individual
backends and frontends separately. Debug/profile/release app
builds can reuse the same plugin components. A hit skips that compilation, not
SDK inspection, contract validation, discovery, output verification or assembly.

- For an unexpected rebuild, check the [discovery worker](../../../tools/desktop_build_inputs_worker.dart):
  resolved imports, shared bridge code, changed package configuration or SDK can
  affect multiple components. Touching unchanged source *between* runs is not a
  new content identity. For frontends that read source dynamically, keep explicit
  discovery inputs in step with the compiler harness; Dart imports alone cannot
  describe those reads.
- The [Git helper](native-dependencies.md#git-pty-preparation) and its startup
  arguments use the same generation scheme in application data, so opening the
  checkout as a Project does not put the executable under the Project root.
  The checkout snapshot still includes the native build identity. Compiler
  inspection and preprocessing still run on a hit; a failed compiler probe is
  not permission to reuse an old executable.
- A descriptor or copied schema can change the assembled installation without
  recompiling plugin code. Startup argv is published separately. User settings,
  provider credentials and Session model choices are not plugin compiler inputs.

## Publication and lifetime

Preparation holds an exclusive checkout lease and stages privately, even when
all components were cached. The launcher [rediscovers the inputs](../../../tools/desktop_build_inputs.dart)
and [revalidates them](../../../tools/backend_artifacts.dart) before publishing.
The lease does not freeze source writers, pub or the SDK. Even an edit followed by a restore can
fail the final check. See the [input-fence tests](../../../test/tools/desktop_final_input_fence_test.dart).

`components/`, `snapshots/` and `startup/` contain **immutable published
generations**. Reuse verifies receipts against actual files, contents and
executable bits. If no intact generation matches, repair publishes a new one,
not an in-place edit. If assembly and startup inputs match an intact deployment,
the paths stay stable. There is no checkout `current.json`, automatic garbage
collection or fallback to stale incompatible artifacts.

Flutter receives absolute paths to the selected SDK runtime, host snapshot,
installation root and startup-arguments file. They must remain available for
the lifetime of the app **and any bundle to be launched later**. Moving the
checkout, deleting old generations (including those in application data) or
replacing the SDK can break an existing bundle. Build and launch a new one
against the intended checkout and SDK; a
successful repair does not redirect an older bundle.

## Diagnostics

Use the **first failing stage** and its process output, not just the enclosing
`desktop-preparation` failure. Failure before publication does not launch Flutter
with artifacts from last time.

| Symptom | Next step |
| --- | --- |
| Editor verification or SDK inspection fails | Use [source replacement](native-dependencies.md#replace-a-stale-tree) for an altered prepared tree, or check the [selected SDK root and binaries](../toolchain.md#select-the-integrated-sdk). Neither is a plugin-cache problem. |
| Missing package, stale part or uncovered compiler input | Bootstrap after dependency changes; use [`generate --check`](../toolchain.md#generated-contract-artifacts) for parts. If a preparation-tool import really falls outside the resolved inputs, fix the tool's input coverage. Do not edit receipts. |
| A component reports `failed` | Check compiler stderr for the indicated backend entrypoint, [run its frontend harness](#reproduce-a-frontend-compile), or check the [Git PTY prerequisites](native-dependencies.md#git-pty-preparation). A zero exit without the expected usable output is not success. |
| `Build inputs changed during desktop preparation` or a lease conflict | Let competing work finish, stop source/resolution/SDK writers, then retry. `rebuilt` means the compiler finished; it does not mean the launcher published that component. |
| All components report `cached`, but a plugin still fails | Inspect the exact installation and startup file the bundle names. A healthy component can be reused to repair a damaged installation. If the paths and contents are correct, distinguish a catalog failure, a backend/frontend activation failure and a later view failure. See [publication recovery cases](../../../test/tools/desktop_publication_recovery_test.dart). |

To compare preparation time, use consecutive unchanged `build linux --profile`
invocations on the same checkout and SDK without competing writers. Compare
component and `desktop-preparation` durations separately from `flutter-build`.
Revalidation subphases are nested; do not add them to the enclosing stage.
For `run`, **both `flutter-run` and `launcher-total` include the application's
lifetime until Flutter exits**. Neither measures startup to first frame.
