# Portable Git inspection and index review measurements

Role: Retained empirical evidence, not a benchmark target or latency guarantee.
Two Linux diagnostics asked different questions: did inspection batch the work
for clean files across a process boundary, and how many requests and how much
time did a verified whole-layer action take? The tables are historical observations
from the Git README, not new runs. The linked revisions identify the **records**,
not necessarily the exact builds measured.

## Unstaged inspection

The [inspection record](https://github.com/eric1234/adele/blob/91ed937320c401d893aca63ca259ac295ed993e9/plugins/git/README.md)
reported buffered-process requests and elapsed snapshot time, excluding fixture
setup. The local fixture ran real processes; the prepared fixture crossed from
a compiled EVC consumer through a Git AOT service to an independent Environment
AOT provider. The latter included a parent directory in its observations.

| Local process fixture | Requests | Elapsed |
| --- | ---: | ---: |
| 100 clean tracked files | 24 | 1.013 s |
| 500 clean tracked files | 36 | 1.080 s |
| 900 clean tracked files | 52 | 1.606 s |
| 500 tracked files with three text edits | 66 | 1.937 s |

| Independent AOT/EVC fixture | Requests | Elapsed |
| --- | ---: | ---: |
| 500 files, clean | 37 | 1.202 s |
| 900 files, clean | 53 | 1.651 s |
| 500 files, modify/delete/add | 60 | 1.833 s |
| 900 files, modify/delete/add | 76 | 2.173 s |

Clean request counts grew by batches, not by one process per tracked file.
Changed files require extra evidence. These single-host observations do not
measure a transport overhead in isolation and do not predict all repositories,
path layouts, providers or later implementations. Current [snapshot bounds and
consistency checks](../../plugins/git/change-inspection.md#what-a-snapshot-can-establish)
apply across the complete operation, independently of those elapsed times.

## Whole-layer review

In the [review record](https://github.com/eric1234/adele/blob/6051d00c7a0ac1b7ef8f1d3e382a4c783b61d6a7/plugins/git/README.md),
the clock covered a **handler call**: fresh inspection, patch construction,
cached check, one index write if admitted, and verification. It did not just
time `git apply` or include preparation of the original displayed selection.

| Layer | Approve requests / elapsed | Unapprove requests / elapsed |
| --- | --- | --- |
| Two modified files | 100 / 3.079 s | 94 / 2.876 s |
| Six mixed files, including empty additions/deletions | 173 / 5.362 s | 160 / 5.293 s |
| Sixteen modified files | 352 / 10.584 s | 304 / 9.875 s |
| Four files rejected by combined patch bounds | 70 / 2.877 s | 58 / 2.347 s |

Each admitted operation issued one index-writing request; the rejected
aggregates issued none. The measured headroom helped motivate a 16-file cap
within a 30-second operation budget, **not** a promise that any layer of that
size can be mutated. Nor does a 256-entry inspection allowance imply a layer
mutation capacity of 256 files. Pre- and post-write checks remain part of the
cost; later changes to safety reads can change the counts. Use the [current
handler](../../plugins/git/packages/backend/lib/src/git_portable_review_approval.dart)
and its tests for admission limits and deterministic request/write assertions.
The CI checks do not require these wall times.

## Reproducing the diagnostics

Use the [pinned toolchain and bootstrap](../development/toolchain.md), a Linux
environment with the [Git executable prerequisites](../../plugins/git/change-inspection.md#environment-prerequisites),
and [direct package test procedure](../development/testing.md#direct-local-iteration).
The selections below exercise today's fixtures, not a replay of the historical
binary or a requirement to match the numbers above.

- **Local inspection:** in [`plugins/git/packages/backend`](../../plugins/git/packages/backend/),
  run `dart test test/git_portable_unstaged_snapshot_test.dart --plain-name 'clean scans scale by batches'`
  for the deterministic Unstaged regression. In the same [suite](../../plugins/git/packages/backend/test/git_portable_unstaged_snapshot_test.dart),
  `--plain-name 'diagnostic clean'` prints counts and elapsed times for clean and
  edited Uncommitted and Task snapshots at 100, 500 and 900 files.
- **Prepared inspection:** in [`plugins/git/packages/desktop_tests`](../../plugins/git/packages/desktop_tests/),
  run `flutter test --no-pub test/prepared_portable_git_service_integration_test.dart --plain-name 'clean nonprimary prepared snapshots batch 500'`.
  The [fixture](../../plugins/git/packages/desktop_tests/test/prepared_portable_git_service_integration_test.dart)
  prints per-scope process counts and elapsed times. The hosted test requires
  `FLUTTER_ROOT` and the [native TOML toolchain](../development/toolchain/native-dependencies.md#native-toml-documents);
  it is not a desktop bundle build or a stock Diff UI timing.
- **Whole-layer review:** in `plugins/git/packages/backend`, run
  `dart test test/git_portable_review_layer_transitions_test.dart --name 'performance'`
  for [admitted operations](../../plugins/git/packages/backend/test/git_portable_review_layer_transitions_test.dart),
  or `dart test test/git_portable_review_layer_safety_test.dart --plain-name 'aggregate stdin bound'`
  for [rejection before any write](../../plugins/git/packages/backend/test/git_portable_review_layer_safety_test.dart).
  The [tracked-file suite](../../plugins/git/packages/backend/test/git_portable_review_tracked_file_test.dart)
  separately measures one, several and many hunks; its invariant is one write
  regardless of hunk count, not elapsed time.
