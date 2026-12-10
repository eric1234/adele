# Git review approval

In the [Git plugin](README.md), review approval means **changing the Git index**,
not approving a model tool, saving a Source Editor buffer, or accepting review
feedback. [Diff Viewer](../diff_viewer/README.md) owns the controls and the
[public selections](../diff_viewer/packages/contract/lib/diff_viewer_contract.dart).
Git implements the separate `adele.diff.review-approval` v1 Capability. The
[contextual dispatcher](packages/backend/bin/git_backend.dart) supplies only the
selected Environment's authorized buffered-process client per invocation. The
handler needs neither a private Worktree provider nor a Task anchor. Snapshot
access alone cannot mutate; missing approval access need not disable inspection.
See [inspection and approval authority](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#inspect-changes-and-approve-a-displayed-selection).

## What changes in the index

Approve consumes an **Unstaged** selection and moves the index toward working
content. Unapprove consumes a **Staged** selection and moves it toward HEAD. Git
may create a blob and updates the index under its own lock. It does not write
working files, editor buffers, commits, branches or Task baselines. There is no
ADELE approval database: approved changes are staged alongside any unrelated
work already in the index.

| Selection | Effect when Git has certified the selection |
| --- | --- |
| Hunk | Apply the chosen index-to-working hunk of a tracked text modification, or reverse the chosen HEAD-to-index hunk. Other hunks are not implicitly approved. |
| Complete modified file | With HEAD `A`, index `B`, working `C`, **Approve File** leaves `C` in the index, incorporating the unstaged edits on top of `B`; **Unapprove File** on the original Staged comparison puts `A` in the index. In both cases the working file is still `C`. |
| Complete addition | Approve a nonignored untracked regular text file absent from HEAD and index. Unapprove removes the staged addition from the index, even when its working bytes have since changed. It never removes the working file. Further edits to a staged addition have no Unstaged *complete-file* action. |
| Complete deletion | Approve a tracked regular text deletion by removing its index entry. With HEAD `A`, index `B`, working path absent, this supersedes the staged modification. Unapprove restores the HEAD mode and blob `A` in the index, **not** `B` and not the working file. |
| Complete layer | **Approve All Unstaged** or **Unapprove All Staged** performs those complete-file transitions for the entire reported layer in the selected source scope. A nested source is not the whole repository. The handler cannot accept a path list, skip ineligible entries or stage a successful prefix. |

An empty text file can be added or deleted: these are changes in index
membership, not invented empty hunks. Additions and deletions have no partial
hunk action. Neither Committed changes nor unresolved conflicts are index review
targets. Task uses its separate Staged/Unstaged layers, not a baseline-to-working
comparison.

## When an action is available

Check the snapshot, not just the file label. `reviewRevision`,
`fileReviewRevision` and `layerReviewRevision` certify different selections:
path and hunk index, complete path, or complete layer. A missing revision means
that action is unavailable. The revisions bind the captured Session/Environment,
repository/source scope, layer and observed Git/working state. They are opaque
preconditions, not credentials or interchangeable digests. In particular, an
unrelated **index** edit can make an approval stale while a file's
[comment identity](change-inspection.md#comment-comparison-identity) remains valid.

- Git requires safely inspected, bounded regular text. Binary or invalid UTF-8,
  unsupported modes or index flags, content conversion/custom diff attributes
  and control-character filenames have no approval revision. Literal punctuation
  is not a request to interpret a path. A file with individually eligible hunks
  may be too large for one complete-file patch.
- Check HEAD, index and working membership for additions/deletions. Intent-to-add,
  a recreated staged deletion, file/directory replacements and collisions across
  nested repository boundaries are not ordinary membership transitions. A Git
  deletion listing or failed `stat` cannot prove a path absent: an unreadable
  parent, symlink or nearer `.git` could make the handler act on the wrong entry.
  It requires a successful literal directory observation along verified physical
  parents and rechecks that proof before and around mutation. A missing parent
  can prove absence without traversing the missing suffix.
- A layer must be nonempty, with a complete-file revision for **every** entry.
  Conflicts within the selected scope disable whole-layer review; an out-of-scope
  conflict must be preserved, not resolved. The combined patch, membership
  growth and verification must fit one operation budget. A separate changed-file
  cap leaves time for verification. A missing layer revision does not take away
  otherwise eligible file or hunk actions. See `_layerReviewRevision` in the
  [handler](packages/backend/lib/src/git_portable_review_approval.dart) for the
  current limits; the [historical measurements](../../docs/experiments/portable-git-measurements.md)
  are not a throughput guarantee.

## Stale or unconfirmed approval

The [handler](packages/backend/lib/src/git_portable_review_approval.dart)
reinspects the captured target and compares the exact selection revision; it
does not reselect a hunk at an old offset. It derives patch paths, content and
the expected index result from verified evidence, never caller-supplied patch
text. It uses the same [pinned routing and command hygiene](change-inspection.md#what-a-snapshot-can-establish)
as inspection, rather than invoking repository hooks or content filters to stage
files. It reserves verification work, runs a bounded `git apply --cached --check`,
revalidates the observation and issues **one** cached apply (reverse for
Unapprove). For a whole layer this is one combined patch and write, not a loop
over file actions.

Success requires verifying selected index membership, modes and blob bytes (or
absence), working state and the raw unrelated index records, even outside a
nested source. The index lock protects Git's write, but a separate check and
apply are **not compare-and-swap**. An external writer can intervene between them
or after verification; neither the filesystem nor the index is frozen for the
duration of a request.

| Observation | What to do |
| --- | --- |
| Missing target, `stale_selection` or unavailable hunk/revision | Refresh and explicitly reselect from the current layer. A validation, inspection or timeout rejection before the write made no index change on the handler's behalf. |
| `mutation_failed` | Git rejected the attempted write **and** the handler verified unchanged state. A nonzero exit alone does not establish that. Inspect the current snapshot before another action. |
| `outcome_uncertain`, lost acknowledgement or retirement without a result | The write may have happened. Invalidate the old selection; obtain fresh evidence and explicitly reselect. Do not replay the write or roll back unrelated index state. |
| Confirmed success, but refreshing the pane failed | Retry the read, **not** the confirmed mutation. The fresh split between Staged and Unstaged comes from Git, not an optimistic row move. |

## Focused validation

- For changes to the Git mechanism, use the [real-Git apply feasibility tests](packages/backend/test/git_hunk_apply_feasibility_test.dart)
  (including the non-CAS boundary) and the [production handler tests](packages/backend/test/git_portable_review_approval_test.dart)
  for exact hunk effects, hostile configuration, stale selections and uncertainty.
- For a complete-file discrepancy, choose [tracked modifications](packages/backend/test/git_portable_review_tracked_file_test.dart),
  [additions](packages/backend/test/git_portable_review_new_file_test.dart),
  [deletion transitions](packages/backend/test/git_portable_review_deletion_transitions_test.dart)
  or [deletion absence and races](packages/backend/test/git_portable_review_deletion_safety_test.dart).
  For whole layers, use [index transitions and nested scope](packages/backend/test/git_portable_review_layer_transitions_test.dart)
  and [bounds, stale membership and lost outcomes](packages/backend/test/git_portable_review_layer_safety_test.dart).
- For production wiring, the [hosted Git service test](packages/desktop_tests/test/prepared_portable_git_service_integration_test.dart)
  exercises the generated client. The [stock Diff/Git interaction](../../app/plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart)
  checks the actual controls against an independent Environment; the [prepared
  Diff/Git suite](../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart)
  exercises nonprimary Git indices. See the [testing guide](../../docs/development/testing.md)
  for prerequisites and target selection.
