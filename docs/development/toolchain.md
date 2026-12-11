# Development toolchain

Role: Current procedure for preparing a checkout and running the desktop app.
Run the commands below from the repository root. The maintained entrypoint is
[`tools/adele.dart`](../../tools/adele.dart).

## Select the integrated SDK

**Linux x64 is the maintained development platform.** Use Flutter **3.38.10
stable** and **its bundled Dart 3.10.9**, not a separate Dart installation.
[`.tool-versions`](../../.tool-versions) selects the Flutter release;
[`toolchain.json`](../../toolchain.json) records the exact framework and engine
revisions as well as the two versions. The SDK range in the
[workspace manifest](../../pubspec.yaml) is not an alternative development pin.
The pinned evaluator works with this framework for the supported frontend
bridges; a working Flutter app alone does not establish bytecode compatibility.
In particular, Flutter 3.44 with the locked `flutter_eval` is not a supported
upgrade. SDKs are provisioned outside the repository.

Locate the installation, not a version-manager shim. For example, on an asdf
installation, `asdf where flutter` from the checkout locates the selected SDK.
Otherwise inspect `flutterRoot` in `flutter --version --machine`, or install the
pinned stable release from the [Flutter SDK archive](https://docs.flutter.dev/install/archive). Select
**both** its binaries and its root before resolving the workspace:

```sh
export FLUTTER_ROOT=/absolute/path/to/the/pinned/flutter
export PATH="$FLUTTER_ROOT/bin:$PATH"
command -v flutter dart
flutter --version --machine
dart --version
```

Check `flutterRoot` against your selected path and the reported versions and
framework/engine revisions against the pin.
An inherited `FLUTTER_ROOT` can point pub or a subprocess at a different SDK
even when the first `dart` on `PATH` is correct. If resolution looks wrong,
check `flutterRoot` and `generatorVersion` in `.dart_tool/package_config.json`,
correct the environment and bootstrap again; do not repair a mismatch by
upgrading packages.

## Bootstrap a fresh checkout

With Git, `curl`, GNU `tar` and `sha256sum` available:

```sh
dart tools/adele.dart bootstrap
```

The [root overrides](../../pubspec.yaml) point to prepared CodeForge and AppFlowy
sources under `.adele/dependencies/`. **Both must exist before pub can resolve
the workspace**, even for a package that never uses an editor. The launcher
prepares or verifies those trees first, runs `flutter pub get` and `dart pub
workspace list`, then generates the local contract parts. The checkout is now
ready for IDE analysis and direct Dart/Flutter commands. Source preparation does
not build a native library or require Rust. The [workspace lock](../../pubspec.lock)
records resolution; inspect an unexpected lockfile change rather than accepting it
as a bootstrap step.

Use `dart tools/adele.dart resolve-workspace` **instead** if the next consumer
will generate its own prerequisites (as in [CI](../../.github/workflows/ci.yaml)).
It performs the same editor preparation and pub resolution/listing but does not
generate or check parts. It is not enough for direct compilation on a fresh
checkout. If cached editor source fails verification, follow
[explicit source replacement](toolchain/native-dependencies.md#replace-a-stale-tree);
do not edit the prepared tree or redirect the override to a hosted package.

## Choose prerequisites by task

| Task after bootstrap | What else is needed on Linux x64 |
| --- | --- |
| Work on an ordinary pure-Dart package | Nothing native if its dependency graph has no native build hook. Use [direct local iteration](testing.md#direct-local-iteration) or a [maintained test target](testing.md#maintained-test-targets). |
| Run a test that loads the native code editor | Pinned Rust and a separately built [CodeForge test library](toolchain/native-dependencies.md#codeforge-native-library). Maintained targets arrange the test loader; that override is **not** how the packaged app loads CodeForge. |
| Use the [TOML](toolchain/native-dependencies.md#native-toml-documents) or [credential-store](toolchain/native-dependencies.md#native-credential-storage) package, including through a desktop test dependency | Each has an independent native build hook and compiler prerequisites. Even `dart test` can invoke a hook. Building the credential asset does not require a live keyring. See [CI prerequisite selection](testing/ci.md#match-the-runners-prerequisites) for a specific target. |
| Build or run the normal desktop app | Install the [Linux native prerequisites](toolchain/native-dependencies.md#linux-native-prerequisites), including the pinned Rust toolchain and Flutter desktop build dependencies. Stock Git also needs the [PTY helper compiler and runtime](toolchain/native-dependencies.md#git-pty-preparation). |

## Generated contract artifacts

The annotated sources in [`contract_codegen.yaml`](../../contract_codegen.yaml)
are the inputs. A sibling `.g.dart` is an **ignored local output**, not source to
edit or commit. Keep its authored `part` directive and add an exact
[ignore entry](../../.gitignore) when configuring a new output.

| Symptom or task | Command from the root |
| --- | --- |
| Missing part in an IDE; stale output after editing a declaration or switching branches | `dart tools/adele.dart generate` after workspace resolution (or `bootstrap` on a fresh checkout). Generation recomputes prospective output and writes only changed content. |
| Need to detect, not repair, missing/stale parts | `dart tools/adele.dart generate --check` compares with fresh generation **without writing**, independent of incremental receipts. `check` runs this before phases that could repair stale output. |
| Need to remove obsolete generated parts | `dart tools/adele.dart clean-contracts` removes configured outputs and specifically marked orphan native parts under `packages/` and `plugins/`. It does not follow symlinks, delete arbitrary `.g.dart` files, or clean SDK/build caches. Regenerate to restore current outputs. Cleaning is not routine branch-switch preparation. |

Maintained analysis and tests regenerate before compiling consumers. Linux
`run`/`build` validate all configured contracts **before plugin input discovery**;
they may reuse content-verified generation receipts even when other components
need to compile. Missing or uncertain evidence requires generation; a generation
error stops preparation, even on an otherwise warm cache. For a receipt or
generator failure see the [incremental generator](../../packages/contract_codegen/README.md#incremental-linux-preparation),
its [integration test](../../packages/contract_codegen/test/incremental_contract_integration_test.dart),
and the [launcher adapter](../../tools/contract_artifacts.dart).

## Build or launch the desktop app

```sh
dart tools/adele.dart run linux              # normal interactive app (debug)
dart tools/adele.dart build linux --profile  # package the normal app without launching it
```

Both commands prepare the checkout's plugin installation and pass its paths to
Flutter. The [normal entrypoint](../../app/lib/main.dart) activates prepared
components; it does not compile plugins on demand. Plain `flutter run` is not
the stock preparation procedure. `--debug`, `--profile` and `--release` choose
the Flutter build mode, **not** a portable release distribution: keep the
referenced checkout artifacts and SDK in place. See the
[application map](../../app/README.md#model-selection-for-a-session) to configure a provider and select a
Model Preset for a Session.

For a missing, damaged or unexpectedly rebuilt plugin, use [desktop artifact
preparation and diagnostics](toolchain/desktop-artifacts.md). To validate actual
library loading or workbench interaction, choose a [native or manual check](testing/native.md);
the development runtime smoke is a different entrypoint from normal startup.
