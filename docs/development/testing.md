# Testing and Validation

Role: Current repository development procedure.

Choose a check that would fail if the changed behavior were wrong. Most edits
need the owning test and analysis, not the full repository suite. Run launcher
commands from the repository root with the [pinned toolchain](toolchain.md).

## Proportionate validation

| Change | Start with | Widen the check when... |
| --- | --- | --- |
| Documentation only | Verify factual claims against current source/tests, follow changed links and fragments (including inbound links), inspect the diff and run `git diff --check`. | A specific factual uncertainty cannot reasonably be resolved by inspection. Do **not** run behavioral suites just to demonstrate unchanged behavior. |
| Isolated Dart or Flutter behavior | Run the affected test in the owning package, analyze as appropriate, and format changed Dart files. | Other packages observe the behavior, or the change affects their compilation. |
| Contract declarations, transport or generation | Regenerate, verify with `generate --check`, and exercise the changed contract and affected consumers. | The generator or launcher itself changed: exercise its own tests as well. |
| New package/plugin or changed wiring | Run the owning maintained target and check workspace membership, analysis/test discovery, and relevant boundary tests. | Composition or startup also changes; verify it in the appropriate host or interaction suite. |
| Cross-system or runtime behavior | Test the owners on both sides of the boundary; use multiple targets or `check` if the effects are broad. | Packaging, native loading, or user input is at issue: add the relevant build, smoke, or human check. |

Keep provider validation deterministic unless a real account is necessary.
**Live-provider tests are opt-in and may incur costs.** Unset live gates for
routine work: `--ci` changes runner options, **not** the inherited environment.
Use the [live-provider procedure](testing/live-providers.md) before opting in.

## Maintained commands

On a fresh checkout, run `dart tools/adele.dart bootstrap` before direct
IDE/Dart/Flutter use. It prepares the pinned CodeForge and AppFlowy sources,
resolves the workspace, then materializes ignored contract parts. This source
preparation does not compile Rust. `resolve-workspace` resolves and lists the
workspace but does not generate parts; it is not a substitute for bootstrap for
direct consumers. See [generated contract artifacts](toolchain.md#generated-contract-artifacts)
if parts are missing, stale, or orphaned.

Use `dart tools/adele.dart` with one of the following commands. These are
alternatives for different tasks, not a checklist:

| Command | Use it for |
| --- | --- |
| `format --check` | Check repository Dart formatting without rewriting files. |
| `generate` / `generate --check` | Materialize configured outputs after editing declarations / compare fresh generation against local outputs without writing. Missing output fails the check. |
| `analyze [--target NAME]...` | Regenerate once, then analyze selected owners with fatal infos. Without selectors, check repository tools and tool tests, then every maintained package. |
| `test --target NAME` | Regenerate, prepare required native editor support, then run one maintained target or [focus on files or cases](#focus-on-files-or-cases). |
| `test` | Run all maintained targets. This and the test phase of `check` run each logical target once; they do not expand the CI matrix. |
| `check` | Run `generate --check`, `format --check`, `analyze`, then `test`, stopping between phases on failure. It neither bootstraps nor runs a desktop build/smoke. The first check detects stale parts **before** later phases can repair them. |

## Discover targets

Both listings work before bootstrap. Each row shows a logical target's name,
runner and repository-relative path or paths, in registry order. Sharded test
targets appear once.

```sh
dart tools/adele.dart analyze --list
dart tools/adele.dart test --list
dart tools/adele.dart analyze --list --filter agent_configuration
dart tools/adele.dart test --list --filter agent_configuration
dart tools/adele.dart test --list --filter=plugins/openai
```

Use one `--filter <substring>` or `--filter=<substring>` to match a literal,
case-sensitive substring of the target name or path. If nothing matches, the
command prints a message and succeeds. Listing never runs targets. To run a
check, use the exact `--target` name without `--list` or `--filter`.

## Choose analysis owners

During development, analyze the affected owners and known consumers:

```sh
dart tools/adele.dart analyze --target chat_strategy_frontend
dart tools/adele.dart analyze --target chat_strategy_frontend --target=adele_contract
dart tools/adele.dart analyze --target adele_tools
```

Repeated targets run once each in first-requested order;
the launcher does not add dependencies or consumers. `adele_tools` checks
`tools` and `test/tools`. Analysis and test names differ: `git` is an analysis
owner, but `adele_plugin_interactions` is test-only. Analyze its files with
`adele_desktop`.

Run `dart tools/adele.dart analyze` for broad or uncertain impact, shared
analyzer configuration, workspace wiring, or to reproduce CI analysis.

### Review a Dart fix

After bootstrap, start with **one authored file and one diagnostic**. Review
the source, `git status --short`, `git diff` and `git diff --cached` first.
Replace the example path in each command with the test that reported the lint:

```sh
dart fix --dry-run --code=curly_braces_in_flow_control_structures plugins/chat_strategy/packages/frontend/test/chat_frontend_eval_test.dart
```

The preview lists files and counts, not hunks. Check every occurrence. A path
limits input (directories can include nested packages) and `--code` selects
diagnostics, **not which files can change**. The pinned SDK can separately
update `pubspec.yaml` for an undeclared import. If a manifest or unexpected
file appears, work overlaps, or only some occurrences are intended, edit by
hand or transfer only reviewed hunks from an isolated checkout. Never apply
repository-wide or edit generated parts or prepared editor sources.

Only if the entire proposal is intended, opt in separately with the same code
and path:

```sh
dart fix --apply --code=curly_braces_in_flow_control_structures plugins/chat_strategy/packages/frontend/test/chat_frontend_eval_test.dart
```

Compare the whole diff and status again. Preserve unrelated staged, unstaged
and untracked work; avoid blanket restores. Check ignored contract parts with
`dart tools/adele.dart generate --check` before regeneration can hide changes.
Format only intended files:

```sh
dart format plugins/chat_strategy/packages/frontend/test/chat_frontend_eval_test.dart
```

Review the result, then rerun `dart tools/adele.dart analyze --target chat_strategy_frontend`
and the relevant tests. Applied fixes do not mean all diagnostics are gone.

## Maintained test targets

```sh
dart tools/adele.dart test --list --filter adele_contract
dart tools/adele.dart test --target adele_contract
```

Use `dart tools/adele.dart test-plan --json` for the [CI matrix, shards and
runner prerequisites](testing/ci.md). Both `test --list` and `test-plan` read
the registry rather than searching for directories containing tests.
When changing workspace wiring, compare
`testTargets` and `analysisTargets` in the [launcher](../../tools/adele.dart)
with the [registry tests](../../test/tools/adele_test.dart) and
[dependency boundary tests](../../test/tools/app_plugin_boundary_test.dart).

### Focus on files or cases

After bootstrap, keep the target's preparation and runner settings while
narrowing the run from the repository root:

```sh
dart tools/adele.dart test --target adele_contract \
  --file packages/contract/test/configuration_context_router_test.dart \
  --name '^retirement fences admission'
```

- Choose exactly one `dart test` or `flutter test` target, not a custom command
  such as `adele_credential_store_native`. Do not combine filters with `--shard`
  or `--target` with `--jobs`. Add `--ci` for the target's CI runner settings
  (including serial desktop tests), not to reproduce a matrix shard.
- Repeat `--file` for exact repository-relative `*_test.dart` entrypoints.
  Use `/` and the owner's test directory (`test/tools` for `adele_tools`,
  separate [app roots](#application-level-test-ownership) below). The launcher
  passes each path once in request order. A wrong owner, directory, helper, missing path or
  runner query rejects the whole request before preparation.
- Use one `--plain-name` (literal substring) **or** `--name` (Dart regex).
  The runner matches across the selected files, or its normal discovery scope
  if no file is given. Quote the value; filters also accept `--option=value`.
  A failed match does not retry a wider selection.

`SELECT` lists explicit files **relative to the worker's package**. A focused
pass covers only that selection. See [native editor examples](testing/native.md#focused-editor-checks)
for multiple files and the Chat paste cases. A name alone never reduces native
preparation.

### Application-level test ownership

Choose the owner by the assertion, not by how many plugins are in its fixture:

- Generic desktop hosting, authority, lifecycle, or native bridges:
  [`app/test/`](../../app/test/) (`adele_desktop`). A real plugin may supply data.
- Observable behavior of one plugin: its own package tests, even when they
  compile a frontend or use a development-only desktop host. For example, start
  a Diff presentation change in the [Diff frontend tests](../../plugins/diff_viewer/packages/frontend/test/),
  target `diff_viewer_frontend`.
- Cooperation between independently owned plugin implementations:
  [`app/plugin_interactions_test/`](../../app/plugin_interactions_test/)
  (`adele_plugin_interactions`). Plain `flutter test` in `app/` selects `test/`,
  not this directory.

For ambiguous cases, the [ownership guide](testing/ownership.md) shows where
hosted single-plugin tests belong and how to split checks across owners without
adding production dependencies.

## Direct local iteration

For a short feedback loop, run the affected file from its owning package, e.g.
`dart test test/configuration_context_router_test.dart` in [`packages/contract/`](../../packages/contract/).
In a Flutter package use
`flutter test --no-pub <test-path>` or `flutter analyze --no-pub --fatal-infos`.
Direct commands assume current dependencies and generated parts. After editing
contract declarations, run `dart tools/adele.dart generate` from the root first.
A passing direct test does not verify maintained target discovery, CI runner
settings, or that the package is wired into the workspace.

Serialize separate Flutter commands sharing a package directory, especially
desktop and interaction tests in `app/`: they write the same build outputs.
The maintained runner serializes such targets **within one invocation**, not
across processes. `test --jobs N` changes concurrent targets, not workers
inside a suite; it cannot be combined with `--target`.

Compiling a widget is not the same as loading native code. For CodeForge,
prefer the [focused launcher](testing/native.md#focused-editor-checks) over
setting up a test library and loader yourself.
An editor-free selection can still require the pinned Rust toolchain for
[native TOML](toolchain/native-dependencies.md#native-toml-documents) or [credential storage](toolchain/native-dependencies.md#native-credential-storage).
Use the [CI reproduction guide](testing/ci.md) for a failed shard, its selected
files and prerequisites. Use [native and manual validation](testing/native.md)
for Linux build/smoke, real keyboard/IME and disposable-workspace checks, or the
isolated Secret Service fixture. A passing widget test does not establish those
runtime or human observations.
