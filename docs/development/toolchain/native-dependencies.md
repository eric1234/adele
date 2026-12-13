# Native dependencies

Role: Checkout preparation and troubleshooting on Linux x64. Run launcher
commands from the repository root with the [pinned SDK](../toolchain.md).
Every workspace needs the two editor **source trees**; not every target needs
a native compiler, a library loader, or a running system service.

## Editor source preparation

[Bootstrap a fresh checkout](../toolchain.md#bootstrap-a-fresh-checkout) before
IDE or direct Flutter resolution. Both `bootstrap` and `resolve-workspace`
prepare the [root path overrides](../../../pubspec.yaml) before `flutter pub get`,
even for SDK-only consumers. Maintained analysis, test, desktop run/build and
smoke commands also verify the sources before use. CI uses these same commands.

| Source-only command | Ignored checkout | Tracked archive, patch order and expected tree digest |
| --- | --- | --- |
| `dart tools/adele.dart prepare-code-editor` | `.adele/dependencies/code_forge` | [CodeForge manifest](../../../third_party/code_forge/preparation.json) |
| `dart tools/adele.dart prepare-rich-editor` | `.adele/dependencies/appflowy_editor` | [AppFlowy manifest](../../../third_party/appflowy_editor/preparation.json) |

The [CodeForge](../../../tools/code_editor_dependency.dart) and
[AppFlowy](../../../tools/rich_editor_dependency.dart) helpers need only the Dart
SDK, `curl`, Git, GNU `tar` and `sha256sum` on Linux. They do not run pub,
Flutter or Cargo. To stage from a local archive instead of downloading one:

```sh
dart tools/adele.dart prepare-code-editor --archive /absolute/path/code_forge-10.14.0.tar.gz
dart tools/adele.dart prepare-rich-editor --archive /absolute/path/appflowy_editor-6.2.0.tar.gz
```

Each helper verifies the archive SHA-256, applies the tracked inputs in staging,
and checks the package identity and prepared-tree digest before publication. On
reuse it checks the cached immutable files, not just the writable
`.adele-preparation.json` inventory. Missing, changed or unexpected immutable
files fail verification; there is no hosted-package fallback. Change the tracked
patches and reviewed digest, not the materialized source, local ledger or pub cache.

### Replace a stale tree

1. **Stop all consumers**, including IDE analyzers, direct Flutter, Dart and Cargo
   processes, and other launcher commands. Run preparation serially. Each helper's
   exclusive lease covers its own operations and leased callbacks, not every
   compiler or IDE reading the path.
2. Run `dart tools/adele.dart prepare-code-editor --reprepare` or
   `dart tools/adele.dart prepare-rich-editor --reprepare` for the affected tree.
   Either accepts `--archive FILE` too. CodeForge also needs replacement after
   moving the checkout: its enforced Cargokit runner lock uses the absolute
   source path, which is part of the preparation identity.
3. Keep consumers stopped until replacement finishes. The helper verifies a
   fresh tree before swapping it in and attempts to restore the previous tree
   if publication fails. If editor asset declarations changed, run `flutter clean`
   in `app/` to remove stale bundled assets such as the font manifest; this leaves
   `.adele/` intact. From the root, bootstrap again before resuming consumers.

## Linux native prerequisites

[Select the integrated SDK](../toolchain.md#select-the-integrated-sdk), including
`FLUTTER_ROOT` as well as `PATH`. For a CodeForge native build, TOML or credential
storage, install rustup, a platform linker and the exact compiler/target:

```sh
rustup toolchain install 1.93.0 --profile minimal --target x86_64-unknown-linux-gnu
```

Use `dart tools/adele.dart test-plan --json` and the [CI prerequisites](../testing/ci.md#match-the-runners-prerequisites)
to select tools by target, not by whether it runs `dart test` or `flutter test`.
`nativeCodeEditor` and `nativeToml` independently select Rust; standalone
credential targets have separate install conditions. For the full desktop
build, use the Ubuntu package list in the [workflow's `build-linux` job](../../../.github/workflows/ci.yaml):
it includes the Flutter desktop tools and headers, PTY compiler and binutils.
`dart tools/adele.dart build linux --profile` packages the editor dependencies
and both code assets together; it does not launch the app.

## CodeForge native library

For `code_forge 10.14.0`, preparation installs the checkout-specific runner lock
and checks both sides of the generated Flutter Rust Bridge (FRB) binding against
the version and content hash in the [manifest](../../../third_party/code_forge/preparation.json).
The [retained investigation](../../experiments/codeforge-correctness.md)
explains the compatibility/correctness patches and remaining editor limits.

- **Tests:** `dart tools/adele.dart build-code-editor-tests` verifies source,
  runs pinned Cargo with `--locked --release` and `RUST_MIN_STACK=16777216`, and
  prints the directory containing `libcode_forge.so`:
  `.adele/dependencies/code_forge-native/<preparation-identity>/x86_64-unknown-linux-gnu/release`.
  Direct Flutter tests that load CodeForge need `FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR`
  set to that **directory**, not the file. The [launcher](../../../tools/adele.dart)
  builds it once per invocation if required and sets the variable for the workers
  that need it. An interaction shard can skip it only if **every** selected file
  is exempt; the whole target cannot. See [focused editor checks](../testing/native.md#focused-editor-checks).
- **Packaged app:** Flutter builds the prepared package through CMake/Cargokit
  with the pinned Rust toolchain, Cargo lock and enforced runner lock, not the
  test loader. Use the [integrated editor smoke](../testing/native.md#integrated-editor-smoke)
  without loader overrides to verify that the bundle's `lib/libcode_forge.so`
  actually loaded. Upstream Windows and macOS build paths are not validated here.

Keep upstream license files, font assets and normal Flutter notices. The
[patch attributions](../../../third_party/code_forge/upstream-notices.txt) are
not a notice inventory for prebuilt binaries; review the actual shipped contents.

## AppFlowy rich editor

`appflowy_editor 6.2.0` uses the [source preparation above](#editor-source-preparation),
with no separate CodeForge build or loader. The [manifest and adjacent patches](../../../third_party/appflowy_editor/)
own dependency compatibility, desktop selection, composing shortcuts and caret
reveal. Keep AppFlowy types in the app's native adapter, not in public UI or stock
plugin APIs. The [rich-document checks](../testing/native.md#rich-document-editor-checks)
distinguish Linux widget/input coverage from Markdown and prepared-frontend
integration; they do not validate native picker dialogs or other platforms.

ADELE uses the MPL-2.0 option of AppFlowy's MPL-2.0/AGPL-3.0 license. Preserve
the upstream license and embedded attributions. For binary distribution, make
the corresponding covered source **including the patches** available and tell
recipients how to obtain it. Flutter notices alone are not release clearance;
see the [retained notices](../../../third_party/appflowy_editor/upstream-notices.txt).

## Native TOML documents

`adele_toml_document` builds on demand for hook-aware Dart run/test and Flutter
consumers. Its [package hook](../../../packages/toml_document/hook/build.dart)
uses the package's `native/rust-toolchain` and `Cargo.lock` with
`cargo build --locked --release` and bundles a dynamic `@Native` code asset.
Install the [pinned Rust target and linker](#linux-native-prerequisites); no
manual library path or fallback Dart parser exists. Host-native Linux, macOS
and Windows x64/arm64 are mapped, but only Linux x64 is validated; unsupported
targets, cross-compilation, static-only linking and sanitizers are rejected.

The desktop's [Settings host](../../../packages/settings_host/pubspec.yaml)
brings TOML and a **separate** [credential hook](#native-credential-storage).
Tests depending on the desktop can therefore need both, even plain Dart backend
tests such as `chat_strategy_backend`. Neither becomes a plugin production
dependency. Standalone semantic Settings and prepared-catalog parsing need no
Rust. Linux configuration-store writes also need `chmod`; permission tests need
GNU `stat` and an unprivileged user. [Backend credential reads](../../architecture/profiles-and-configuration/credentials.md#backend-credential-delivery)
use GNU `stat` for startup file identity; if that observation is unavailable,
credential access fails closed, not ordinary nonsecret startup.

Keep backend AOT compilation rooted at the repository launcher, outside the
app's native-hook graph: raw `dart compile` on this SDK does not support build
hooks. `dart build cli` is hook-aware but preview and not the backend pipeline.
Backends receive copied scalar settings, not TOML code assets. See the
[package checks](../../../packages/toml_document/README.md#validation) and retain
the [Cargo notices](../../../packages/toml_document/third_party_notices.txt)
when distributing the library; Flutter's notices do not collect them automatically.

## Native credential storage

Build the caller and `adele_credential_store` together. Its independent
[`@Native` code-asset hook](../../../packages/credential_store/hook/build.dart)
uses its own [Cargo manifest and lock](../../../packages/credential_store/native/)
and the [same Rust pin and linker](#linux-native-prerequisites), not FRB or the
TOML library. Only Linux x64 enables the Secret Service backend; other mapped
desktop targets build an unavailable stub. No libsecret or OpenSSL development
packages, credential-library search path or unlocked keyring are needed to build.

Install GNU binutils (`nm`, `readelf`). The hook must verify the final `cdylib`
has only the request export and a private statically linked Rust runtime with
`panic=unwind` before bundling. Do not bypass the audit: confidential panic
diagnostics must be suppressed in this runtime without affecting CodeForge or
TOML. A compiler, platform, linkage or library-format change requires a new
[runtime ownership audit](../../../packages/credential_store/README.md#panic-confidentiality).

Ordinary `adele_credential_store` tests and CI need no live Secret Service.
For `adele_credential_store_native`, also run
`rustup component add clippy --toolchain 1.93.0` (locked Rust tests and Clippy
with warnings denied). Use only the [disposable Secret Service fixture](../testing/native.md#disposable-secret-service)
for real storage checks, never the login keyring; its daemon/bus tools are not
normal build prerequisites.

## Terminal widget

The [app manifest](../../../app/pubspec.yaml) pins published `xterm2 5.2.0`;
the [root lockfile](../../../pubspec.lock) records its archive checksum. There is no patch or manual
build step. The [native emulator](../../../app/lib/terminal/native_terminal_surface.dart)
stays behind the public UI bridge; interpreted frontends do not import `xterm2`.
It does not start processes or enable file transfer. The [bridge test](../../../app/test/terminal_surface_bridge_test.dart)
checks the prepared frontend and the MIT attribution in Flutter's `NOTICES.Z`,
not profile packaging, other platforms or [PTY execution](#git-pty-preparation).

## Git PTY preparation

- **Build on Linux x64:** provide C11 `cc`, libc development headers and
  `libutil` (CI installs `gcc` and `libc6-dev`). [`prepareGitPtyHelper`](../../../tools/git_pty_artifact.dart)
  compiles the [in-tree C source](../../../plugins/git/packages/backend/native/git_pty_helper.c)
  with `-std=c11 -O2 -Wall -Wextra -Werror` and `-lutil`. It links system
  libc/libutil (glibc: LGPL-2.1-or-later). The helper contains no copied PTY
  package source and adds no license grant for the checkout.
- **Run:** Linux 5.3+ pidfd syscalls, readable `/proc` and working `devpts` are
  required; the focused job-control test also needs Bash. Linux desktop `run` and
  `build` [prepare or reuse the helper](../../../tools/git_pty_artifact.dart)
  under `$XDG_DATA_HOME/adele/data/desktop-git` (default
  `~/.local/share/adele/data/desktop-git`). Use a direct, user-owned location
  outside the checkout, not a symlink or shared writable tree. Preparation uses
  Linux `stat` and `mkdir` to check ownership and create private directories.
  Keep the selected generation and its startup file for the [bundle's lifetime](desktop-artifacts.md#publication-and-lifetime).
- **Optional search:** the same helper needs Landlock headers at build time,
  compatible kernel support and a [direct system ripgrep installation](../../../plugins/git/processes.md#search-discovery)
  at execution. Neither activation nor Project opening installs or requires ripgrep.
  A missing helper disables search and terminal creation, not other Git operations.

The version-1 helper process keeps fork, session and signal handling out of the
shared Dart AOT host. Before adding another platform, compare custom code with
an upstream PTY library **inside that isolated process**, not in the shared host.
See the [shared-host proof](../../../plugins/git/packages/backend/test/pty_host_test.dart)
and [Git terminal supervision](../../../plugins/git/processes.md#interactive-terminals)
for provider-owned shell selection, cleanup guarantees and limits. Neither this
helper nor the emulator establishes portable packaging or universal containment.
