# CI test selection and reproduction

Role: Current repository development procedure. To choose what to test for a
change, start with [testing and validation](../testing.md).

## Reproduce a matrix job

Use the revision that CI checked out, including the merge revision for a PR.
From the repository root with the [pinned SDK](../toolchain.md), run:

```sh
dart tools/adele.dart test-plan --json
```

This works **before bootstrap**. It expands the maintained `testTargets`
registry; it does not search for packages or print the files in a shard.
Match the failed `test / ...` job to its `displayName` in `include`. Pass its
`name` to `--target` and its numeric `shard` to `--shard`. For example, to
reproduce `test / adele_plugin_interactions (2/3)` after installing the
[runner prerequisites](#match-the-runners-prerequisites):

```sh
dart tools/adele.dart resolve-workspace
dart tools/adele.dart test --target adele_plugin_interactions --ci --shard 2
```

If `shard` is null, omit `--shard`. Without a shard or [local filters](../testing.md#focus-on-files-or-cases),
the **whole target** runs. Filters cannot accompany `--shard` and are not part
of the matrix. `--ci` requires `--target` and applies its CI runner arguments.
It does not clear live-provider gates; leave them unset to avoid paid calls.
`--target=NAME` and `--shard=N` are equivalent forms. Use a 1-based integer,
not `2/3`; invalid selections fail before the test command prepares anything.

For a shard, the `SELECT` line and following package-relative paths identify
the exact file set before preparation. If `START test` never appears, inspect
selection, workspace, generation and native setup before debugging assertions.
After `START`, use `FAIL` and the exit code to identify the failed worker.
The aggregate `test` job requires discovery **and** every matrix entry to
succeed. `fail-fast: false` keeps siblings running; inspect the failed job, not
just the aggregate. Sharded entries are emitted first, not guaranteed to start first.

## Match the runner's prerequisites

Each matrix entry has its own Linux runner. Use the conditions and install
steps in [ci.yaml](../../../.github/workflows/ci.yaml), not the test runner's
executable name, to determine what to install:

- `linuxDesktopDeps` selects Flutter desktop build dependencies; `linuxPtyDeps`
  selects `gcc` and `libc6-dev` for the [Git PTY helper](../toolchain/native-dependencies.md#git-pty-preparation).
  The flags apply to all shards of a target even when only some files use the helper.
- `git_backend`, `git_desktop_tests` and `adele_plugin_interactions` require
  checksum-pinned ripgrep 14.1.1. `git_backend` selects a temporary fixture via
  `ADELE_TEST_RIPGREP_DIR` for the
  [native ignore regressions](../../../plugins/git/packages/backend/test/search_files_real_test.dart).
  The other two install the verified executable at `/usr/bin/rg` on disposable
  runners: the stock backend does not read fixture settings or `PATH`. Set
  `ADELE_REQUIRE_RIPGREP=1` to require real search tests as in CI.
  See [Git search prerequisites](../../../plugins/git/processes.md#search-discovery).
- Either `nativeCodeEditor` or `nativeToml` triggers installation of pinned
  Rust. A transitive [TOML hook](../toolchain/native-dependencies.md#native-toml-documents) may need
  it even under `dart test`. The standalone [credential targets](../toolchain/native-dependencies.md#native-credential-storage)
  have separate workflow conditions for the compiler, build tools and native
  linter; they do not need a live keyring.
- The test command verifies both editor sources and generates contracts before
  workers. It builds CodeForge once per invocation if needed and supplies the
  loader directory to the workers that need it. An interaction shard or explicit
  `--file` selection skips that build **only if every selected path** is in
  `nativeCodeEditorExemptFiles`. The whole target, a name alone or any unaudited
  path still needs the library. Compare `SELECT` with the registry, not a shard number.
  Before adding an exemption, trace shared setup and run the file without a
  native library; remove it if the suite or its fixtures start using CodeForge.
  See [SDK selection](../toolchain.md#select-the-integrated-sdk) and the [CodeForge test library](../toolchain/native-dependencies.md#codeforge-native-library)
  for compiler and loader setup.

`analyze` also follows `resolve-workspace` and regenerates before analysis.
The separate `generated` job uses `bootstrap` then `generate --check` to check
the materialized parts without repairing them. `build-linux` follows resolution
with `build linux --profile`; it packages but does not run the app. The
[runtime](../../../.github/workflows/runtime-smoke.yaml) and
[editor](../../../.github/workflows/code-editor-smoke.yaml) smokes are separate
workflows, triggered manually or by matching PR paths, not matrix entries.

## Diagnose shard balance and contention

Sharded targets recursively discover `*_test.dart` under the target's test
directory. Each file goes to exactly one shard. `ciTestFileCosts` are relative
whole-file estimates, not timeouts or an allowlist. The same inputs give the
same partition; a rename, new file or changed hint
can move other suites. A missing discovery root or empty shard is an error,
never a fallback to the full suite.

Distinguish three kinds of parallelism when investigating a timeout:

- **CI jobs:** Each shard prepares independently. Ordinary local `test` and the
  test phase of `check` run each logical target once, not once per shard.
- **Local target processes:** `test --jobs N` (or `--jobs=N`) sets a positive
  limit, normally two or one on a single-processor host. It cannot accompany
  `--target`. Queued targets continue after a failure. The launcher serializes
  Flutter targets sharing a normalized working directory, but only within that
  invocation. Run separate Flutter commands sharing `app/` serially yourself.
- **Files in one process:** `ciTestConcurrency` in the plan is a target's CI
  override, not its shard count. Desktop, interaction and Git backend CI runs
  use one file worker, even when unsharded; tools shards retain Dart's default.
  Raising file concurrency can turn compiler contention into activity timeouts.
  `--jobs` cannot change file concurrency.

To recalibrate hints, compare ordinary worker logs across runs. Separate queue,
preparation and common Flutter startup from file execution; charge suite-local
catalog or lazy compilation to the file that uses it. Tools files can overlap,
so do not sum their elapsed intervals as serial work. Replay the new hints on
another run and recheck native requirements for the resulting file sets. The
[CI timing investigation](../../research/ci-performance-2026-11-26.md) gives a
worked example, not current timings or thresholds.

For changes to selection, use `testTargets`, `testPlanJson` and `_runTests` in
[the launcher](../../../tools/adele.dart); `partitionTestFiles`, `TestTarget`
and `runTestTargets` in [the runner](../../../tools/test_runner.dart); and the
[registry and workflow tests](../../../test/tools/adele_test.dart). Those tests
check pre-bootstrap discovery, shard coverage, worker arguments, prerequisite
flags and failure propagation to the gate.
