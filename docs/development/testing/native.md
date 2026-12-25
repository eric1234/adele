# Native and manual validation

Role: Linux x64 development procedures. For [routine tests](../testing.md), use
the maintained target. Use a profile smoke to verify which library was loaded,
or a desktop session to check focus, paste and input methods. Neither widget
tests nor automated smokes establish human acceptance or macOS/Windows support.

Start at the repository root with the [pinned Flutter SDK](../toolchain.md#select-the-integrated-sdk) and [native prerequisites](../toolchain/native-dependencies.md#linux-native-prerequisites).
Run `dart tools/adele.dart bootstrap`. The app's TOML and credential build
hooks need Rust even for tests that do not use CodeForge. Run Flutter commands
sharing `app/build/` one at a time; do not replace prepared dependencies mid-run.

## Focused editor checks

The [focused launcher](../testing.md#focus-on-files-or-cases) prepares CodeForge
and sets the worker's loader path. Run the native owner and compiled frontend
bridge serially from the root, without exporting a loader or `FLUTTER_ROOT`:

```sh
dart tools/adele.dart test --target adele_desktop --ci \
  --file app/test/native_code_editor_test.dart \
  --file app/test/code_editor_bridge_test.dart
```

These use the real editor through Flutter input and prepared frontend bytecode
(EVC). Use the [integrated smoke](#integrated-editor-smoke), **without** the test
loader, for a claim about loading the packaged library.

### Deferred selected composition reproduction

This entrypoint is outside test discovery. From the root, run
`dart tools/adele.dart build-code-editor-tests`. Then, from `app/`, supply the
**printed directory**, not the `.so` filename, for this command only:

```sh
FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR=/absolute/directory/printed/above \
flutter test --no-pub --concurrency 1 tool/code_editor_smoke/selected_composition_repro.dart
```

In this [investigation](../../experiments/codeforge-correctness.md#remaining-limitations),
replacing selected `a` in `ab` with composing
`x` should finish as `xb`. The control does; blur/refocus and unmount/remount
have yielded `b`, with undo restoring `ab`. Keep the correct `xb` assertion;
these failures are not an acceptance gate. Finish composition before Save or departure.

## Rich-document editor checks

For AppFlowy, Markdown conversion and prepared rich-document hosting, run from
the root. AppFlowy itself needs no CodeForge loader, but the maintained desktop
target still prepares CodeForge:

```sh
dart tools/adele.dart test --target adele_desktop --ci \
  --file app/test/appflowy_editor_smoke_test.dart \
  --file app/test/rich_document_markdown_test.dart \
  --file app/test/native_rich_document_editor_test.dart \
  --file app/test/rich_document_editor_bridge_test.dart
```

Use bounded frame pumps when extending widget tests; cursor/selection animations
need not settle. For the [Chat composer's](../../../plugins/chat_strategy/packages/frontend/README.md#rich-composer)
draft and submission behavior, run `dart tools/adele.dart test --target chat_strategy_frontend` at the root.

For the saved draft **and the actual request body**, run the workbench entrypoint
from the root with Git available. The launcher handles CodeForge here too:

```sh
dart tools/adele.dart test --target adele_plugin_interactions \
  --file app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart \
  --plain-name 'sends exact model input in one Run'
```

The [two paste cases](../../../app/plugin_interactions_test/workbench/chat_configuration_workbench_cases.dart)
inject Ctrl+V and supply plain text through Flutter's clipboard channel. They
compare heading-first and prose-first Markdown with independent expectations in
stock OpenAI's loopback request, not a live account or the OS clipboard. Omit the
name filter to run the whole file; its real shell cases also need `setsid` and
the [Git PTY compiler and runtime prerequisites](../toolchain/native-dependencies.md#git-pty-preparation), not a desktop bundle.

## Native build and runtime smoke

`dart tools/adele.dart build linux --profile` packages the **normal application**
without launching it. Use this build to check that CodeForge, AppFlowy, native
TOML and the credential code asset can ship in the same development bundle.

For preparation changes, test [generated-part freshness](../../../packages/contract_codegen/test/incremental_contract_integration_test.dart)
separately from [launcher validation before publication](../../../test/tools/desktop_final_input_fence_test.dart).
Run `dart tools/adele.dart generate --check` after a warm build. To measure a
speedup, compare consecutive unchanged builds on the same SDK without concurrent
pub resolution or source writers. Compare [preparation stage times](../toolchain/desktop-artifacts.md#diagnostics),
not just cache hits or `run` totals (which include the app's lifetime).

To exercise the **development plugin runtime** instead, install the Linux desktop
build dependencies and Xvfb from the [runtime workflow](../../../.github/workflows/runtime-smoke.yaml).
Run its fixture from the root:

```sh
export ADELE_DEVELOPMENT_REPOSITORY_ROOT="$PWD"
export ADELE_DEVELOPMENT_PLUGIN_DIRECTORY="$PWD/plugins/workspace_demo"
export ADELE_DEVELOPMENT_DIRECTORY="$PWD/.dart_tool/adele/smoke-root"
mkdir -p "$ADELE_DEVELOPMENT_DIRECTORY"
printf 'profile smoke text\n' > "$ADELE_DEVELOPMENT_DIRECTORY/profile.txt"
xvfb-run -a dart tools/adele.dart smoke linux --profile
```

The [entrypoint](../../../app/tool/development_runtime_smoke/main.dart) builds and
starts Workspace Demo and both Resource Inspector backends, creates interpreted
widgets, and checks fresh build IDs and provider removal across restarts. It
does not exercise normal installed-plugin startup or a human UI session.

## Integrated editor smoke

With the same desktop dependencies, `xvfb-run`, `timeout` and `sha256sum`, run
`dart tools/adele.dart editor-smoke linux` from the root. The [runner](../../../tools/code_editor_smoke.dart)
packages the real app with a development entrypoint and `data/editor_frontend.evc`.
It launches from a temporary directory without loader overrides, verifies bundled
`lib/libcode_forge.so` in `/proc/self/maps`, and exercises edit, read-only copy,
snapshots and undo after remount. A second launch temporarily removes the library:
only an initialization failure counts, not a timeout, signal or arbitrary nonzero exit.
Inspect `app/build/code_editor_smoke/logs/` for stage logs, the library hash and
`result.json`; the [editor workflow](../../../.github/workflows/code-editor-smoke.yaml) retains them.

Add `--workspace` to run both checks plus automated navigation in a disposable
Git Project: grouped panes alongside Chat, stock Source Open/Save to the Task
worktree, undo after Session departure/return, and Close. No model Run is needed.
Both modes inject input. `--prepare-only` builds the bundle but runs neither probe.

### Manual entrypoint

For **human** input, launch on your desktop (not under Xvfb). From the root:

```sh
dart tools/adele.dart editor-smoke linux --prepare-only
env -C /tmp -u LD_LIBRARY_PATH -u LD_PRELOAD -u FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR \
  "$PWD/app/build/linux/x64/profile/bundle/adele_desktop" --interactive
```

1. **Focus editable**. Type and delete a short ASCII sequence at a natural pace;
   check grouped Ctrl+Z/Ctrl+Y. **Snapshot** shows text and revision; selection
   and layout can advance revision without changing text.
2. **Copy synthetic emoji** overwrites the clipboard with U+1F600. Refocus the
   editable pane, paste beside existing text, and undo; its neighbor should survive.
   **Copy synthetic CRLF**, refocus, and paste `a\r\nb`. Backspace at the start of
   the `b` line, then undo. Use **Snapshot** at each step and compare the escaped
   text: a rendered line break alone does not distinguish CRLF, LF or a stray CR.
3. **Focus read-only**, select/copy, then try typing, paste and undo; its text must
   stay unchanged. Switch panes and windows; new typing should follow focus.
   A clipboard operation already in flight may finish on its original editor.
4. If testing an IME, commit a short composition in the editable pane; check the
   snapshot before leaving. **Unbind editable**, then **Rebind editable**. Check
   text and undo, not cursor or scroll restoration; **Dispose and close** to finish.

### Manual grouped workspace

Prepare the workspace variant and launch it from the root:

```sh
dart tools/adele.dart editor-smoke linux --workspace --prepare-only
env -C /tmp -u LD_LIBRARY_PATH -u LD_PRELOAD -u FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR \
  "$PWD/app/build/linux/x64/profile/bundle/adele_desktop" --workspace
```

1. Open a **disposable Git Project**, create a Task and a Chat Session. Chat and
   **Editor A** should appear. For a real clipboard check, copy plain text with a
   Markdown heading and list from another app. In an empty Chat paragraph paste
   with Ctrl+V (formatted), undo, then Ctrl+Shift+V (literal). Leave the draft
   unsent; do not configure a model or start a Run.
2. **Open B**, type different text in A and B, **Rename B**, then **Reverse editors**.
   Check equal pane widths, independent text and undo, and an unchanged Chat draft.
   Narrow the window until the panes overflow: **Focus A** and **Focus B** should
   reveal the chosen pane without scrolling the surrounding UI.
3. Finish composition, **Remove B**, then **Open B**. Only B should be fresh. Leave
   via the Task breadcrumb and reopen the Session: the synthetic editors release
   their in-memory owners on departure, unlike stock Source documents below.

## Manual Source workflow

Run the **normal** app with `dart tools/adele.dart run linux` at the root. Open a
disposable Git Project with two committed small UTF-8 text files; create a Task
and Session. Use `git -C /path/to/disposable-project worktree list` to identify
the **Task worktree**. Inspect or externally edit files there, not in the original
source or ADELE checkout. No model is needed. **Finish IME composition before
Save, blur, navigation, Close or exit**; see the [native editor limitation](../../../app/README.md#native-code-editor).

1. Choose **Open Source...**, enter an Environment-relative path, choose **Open**,
   then **Close input**. Reopen that path: it should focus the same buffer. Open
   the second file, reorder with **Move left/right**, and edit and undo independently.
2. Choose **Save** and inspect the diff in the Task worktree: the original file
   in the Project must be unchanged. There is no autosave; edits made after the
   Save snapshot must remain unsaved.
3. Leave dirty text, return to Task Browser, then open a Session in the same Task
   Environment. Text, undo and order should survive. Open the same relative path
   in a different Task: it should have its own buffer.
4. With local edits still open in the first Task, change its file externally and
   **Save**. Expect a conflict, retained local text and no external overwrite.
   **Close** then **Cancel** keeps the buffer; **Close** then **Discard** and
   reopen should show the external version. Saved files close without a prompt.
5. Close all Source panes and reopen a file through **Open Source...**. Make a
   dirty edit, hide the document by returning to Task Browser, then request window
   exit. **Cancel** the aggregate discard prompt; reopen the Session and check
   that undo, editing and Save still work. Save or explicitly discard to exit.

This checks window-local [Source ownership](../../../plugins/source_editor/README.md#ownership),
not recovery after process exit. Report which desktop/input method and steps you
actually exercised; a successful build or automated smoke is not a manual pass.

## Disposable Secret Service

Ordinary [credential store tests](../../../packages/credential_store/README.md#validation)
need no live keyring. To check real protected storage, use **only** the
[isolated runner](../../../tools/credential_storage_smoke.dart). In addition to the
[native credential prerequisites](../toolchain/native-dependencies.md#native-credential-storage), install
`dbus-daemon`, `dbus-run-session`, `gdbus`, `gnome-keyring-daemon` and util-linux
`setsid`. This separate runner requires the absolute pinned SDK root. From the
bootstrapped repository:

```sh
FLUTTER_ROOT=/absolute/path/to/flutter ADELE_CREDENTIAL_STORAGE_SMOKE=1 dart tools/credential_storage_smoke.dart
```

The runner owns a private bus without service activation, disposable daemon
HOME/XDG/control directories, restart and cleanup. **Never enable its inner app
tests against your login keyring**: unsetting `DBUS_SESSION_BUS_ADDRESS` alone
can fall back to the user's runtime bus. Synthetic credentials exercise exact
reads after process/daemon restart, interrupted cross-process reservations and
recovery, prepared sign-in and UI responsiveness while native storage blocks.
This is not live provider authentication or a [packaging check](#native-build-and-runtime-smoke).
