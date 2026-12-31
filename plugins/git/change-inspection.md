# Portable Git change inspection

[Git](README.md) implements [Diff Viewer's](../diff_viewer/README.md)
`ChangeSetSource` Capability. Each request asks one question about the source
directory of the selected Session Environment. It does not select a repository,
branch, baseline or Environment. Snapshots report structured evidence; they do
not stage changes. For index writes, see [Git review approval](review-approval.md).

| Scope | What Git compares |
| --- | --- |
| Unstaged | Index to working content, including nonignored untracked additions. Does not require a HEAD commit. Unmerged paths appear as inline conflict entries. |
| Uncommitted | Staged (HEAD to resolved index) and Unstaged separately, with unmerged paths in a separate conflict collection rather than either layer. Requires a HEAD commit; a detached HEAD is sufficient. |
| Task / Branch | Committed (the [selected Environment's fixed baseline](#task-comparison-anchors) tree to the captured HEAD tree), plus the same Uncommitted layers and conflicts. HEAD can be on any local branch or detached at a commit. |

Each refresh, including after reopening a Session, uses the current checkout.
Committed shows the net tree difference, not a history of the Task's branches
or authors. It includes upstream edits brought into the new branch and omits
work left only on an abandoned branch. No ancestry is required. A change to
HEAD detected *during* inspection invalidates the whole snapshot, even a branch
switch at the same commit.

With HEAD `A`, index `B`, working `A`, both changes matter: Staged shows `A` to
`B`; Unstaged shows `B` to `A`. A staged deletion followed by a working-file
recreation is likewise a deletion and an addition. An untracked or intent-to-add
path has no staged blob. Renames appear as separate deletions and additions;
empty text files can change membership with no hunks. A committed difference can
still be shown on a path now in conflict: the conflict does not change either
committed tree.

## Environment prerequisites

The [backend dispatcher](packages/backend/bin/git_backend.dart) gives each call
its own authorized buffered-process client. This works with an independent
compatible Environment: no private Worktree lookup, direct host filesystem or
process fallback, arbitrary Environment selector, or combined read/process grant.
Diff receives the semantic service, not the process client. See [operation
authority](../../docs/architecture/contracts-and-capabilities/operation-authority.md)
for grant lifetime and retirement.

**Check the selected Environment, not the ADELE host:** the supported command
environment is Linux with `/bin/sh`, `/bin/pwd`, and `/usr/bin/{env,git,stat,head,find}`
(including GNU-compatible `stat` and `find`). Missing prerequisites fail the
operation. The [comparison engine](packages/backend/lib/src/git_portable_unstaged_snapshot.dart)
checks physical cwd against Git's discovered worktree, Git directory and source
prefix, then pins repository routing. This keeps a nested source scoped to that
directory instead of showing the whole checkout. Explicit `core.worktree` is
rejected: it can redirect discovery and make the wrong inventory look clean.
For `git_checkout_changed` from the stock Worktree provider, inspect its separate
[live checkout validation](packages/backend/lib/src/worktree_environment.dart);
it checks for a replaced checkout marker or an intervening repository, not for a
missing Task baseline.

## What a snapshot can establish

- **Path and content evidence.** NUL-framed Git inventories identify literal
  paths; patch header strings do not identify a file. The fixed shell wrapper
  passes names as arguments, not shell source or Git patterns. Git commands use
  a clean environment with fixed PATH and locale, retaining HOME and XDG config
  discovery. The wrapper disables inherited Git routing, prompts, transports, lazy fetch,
  replacement objects, optional locks, hooks and fsmonitor. These
  precautions are not an OS sandbox: the executables and the Environment's
  process implementation still run with the selected user's access.
- **Text versus unsupported content.** Git compares raw bytes, not a clean
  filter's output. It batches parent/leaf metadata and raw hashes for eligible
  tracked files, even when size and timestamps look unchanged. Clean files do
  not need individual reads or diffs. Working-file patches are generated outside
  repository conversion rules; staged and committed sides use captured object
  IDs, not working bytes. External diff and textconv do not run. Parsed text
  hunks must reproduce the captured bytes. Binary, malformed UTF-8, oversized
  content, unsupported modes/flags, symlinks, nested repositories and unsafe
  paths are not rendered as ordinary edits. A conversion attribute can preclude
  a working or staged text comparison without invalidating a comparison of two
  immutable committed blobs. This is a Git inventory, not a walk for untrackable
  special files.
- **Incomplete is not clean.** Before publication Git rechecks discovery,
  inventories, relevant settings/attributes and working observations, plus the
  commits, refs, trees and required objects relevant to the scope. A diagnostic on
  stderr can invalidate even an exit-zero inventory (an unreadable path may look
  deleted). A broken batch, changed observation or exhausted operation budget
  fails the snapshot rather than returning a prefix. An oversized file whose
  change state cannot be verified stays explicitly unknown, not clean.
- **One bounded observation.** All layers share limits on verification work,
  transport bytes, inventories, returned entries, patch lines, processes and
  elapsed time. A path in three layers counts three times toward the result
  bound. See `GitPortableUnstagedLimits` and `_PortableSnapshot` in the
  [engine](packages/backend/lib/src/git_portable_unstaged_snapshot.dart), and the
  [inventory and patch parsers](packages/backend/lib/src/git_snapshot_parsing.dart)
  for exact limits and validation. Rechecks catch observed races, not every
  external writer: there is no atomic filesystem/index snapshot. Timeout fences
  later commands and publication, not an already admitted unary process.

## Task comparison anchors

There are two different places to investigate a failed Task snapshot:

1. **Did this Session select an enrolled Environment?** The
   [persisted adapter](packages/backend/lib/src/git_persisted_change_set_source.dart)
   reads `capturedIdentity()` from the invocation's process grant. Through its
   separate backend-generation Project storage client, the [anchor store](packages/backend/lib/src/git_task_anchor_store.dart)
   checks the recorded Session-to-Environment association and same-Task membership
   before returning the row for that exact Environment. `baseline_association_mismatch`
   indicates a broken association, `baseline_corrupt` malformed retained data,
   and `baseline_storage_failed` failed storage access. Never borrow the Task
   primary Environment's row. Before publication the adapter rereads the
   association and anchor and rechecks the captured identity, under the same
   deadline as the Git work. These checks are not an atomic SQL/Git transaction.
2. **Does the selected repository satisfy that anchor?** The portable engine
   takes a trusted `GitTaskComparisonAnchor` at construction, independent of SQL.
   The original full SHA-1 or SHA-256 ID must match the repository's object
   format and identify an available, verified **commit**, not a tag to peel or a
   revision expression. The original `refs/heads/...` name is immutable enrollment
   metadata: Git validates its syntax but never follows it. Renaming, deleting or
   reusing that name does not move the baseline. `baseline_unavailable` can mean
   no retained row **or** an unavailable commit. There is no current-HEAD,
   merge-base or default-branch fallback. A missing or invalid
   anchor does not prevent ordinary Environment restore, Unstaged or Uncommitted.

For a stock Worktree, [establishment](packages/backend/lib/src/git_worktree_environment_provider.dart)
captures the original commit and branch once; core commits the required
[Git anchor row](packages/backend/lib/src/git_task_anchor_schema.dart) with Task
and Environment creation. The row is not duplicated in the live checkout or
provider state; restore does not recreate it. For an independent compatible
Environment, trusted backend setup may call `enrollForEnvironment` **after
publication**, even before any Session exists. This is insert-only provisioning,
not a Diff action or an automatic first-read repair. Even an identical duplicate
fails; there is no upsert, baseline advance on later commits, or blind retry
after a lost acknowledgement. Durable backing retains rows across reopen;
temporary backing is for an explicitly volatile Project only, never a fallback
after durable storage fails. See [Project storage](../../docs/architecture/product-model/project-storage.md#storage-scope-and-limits).

## Comment comparison identity

`ChangedFile.commentComparisonIdentity` answers **is this the same displayed
comparison?**, not **may I stage it?** For a verified regular UTF-8 comparison
with source lines, Git binds the captured Session and Environment, repository
and source scope, layer, literal path, old/new roles and content identities, and
the exact hunk coordinates, text and newline markers. An unrelated commit,
another file's staging or a timestamp change need not invalidate the location.
Returning to precisely the original comparison can restore its identity. This
is neither a monotonic version nor a [mutation revision](review-approval.md#when-an-action-is-available).

Committed lines can be commentable despite having no approval action. So can
verified lines in a partially staged addition or a filename containing a literal
tab or newline. Empty additions/deletions have no lines to anchor. Unsafe,
unverified, nontext, oversized or conflicted comparisons and paths outside
Diff's [draft path contract](../diff_viewer/packages/contract/lib/review_draft.dart)
remain uncertified; Git does not normalize a backslash into a new location.
An Unstaged deletion needs an already observed safe working-path absence, not
merely an inventory deletion. Staged and Committed deletions instead use
captured object membership. Certification reuses comparison evidence without a
new Git process or per-file storage query. See `commentIdentity` in the
[engine](packages/backend/lib/src/git_portable_unstaged_snapshot.dart) and the
[comparison identity tests](packages/backend/test/git_comment_comparison_identity_test.dart)
for exact inputs, byte preservation and coordinate checks. Diff owns pending
comments, including how it displays outdated or uninspected anchors.

## Focused validation

| Question | Start with |
| --- | --- |
| Is Git returning the wrong repository, layer, or hunk? | Plain-Dart [discovery](packages/backend/test/git_portable_discovery_test.dart), [portable snapshots and scaling](packages/backend/test/git_portable_unstaged_snapshot_test.dart), [pure parsing](packages/backend/test/git_snapshot_parsing_test.dart) and [real-Git object diff tests](packages/backend/test/git_portable_cached_diff_test.dart). |
| Is a Task failure in setup, routing, or the repository? | [Adapter deadline and failure tests](packages/backend/test/git_persisted_change_set_source_test.dart); [real Project storage and enrollment](packages/desktop_tests/test/git_task_anchor_store_test.dart); [branch changes, detached HEAD and missing evidence after reopen](packages/desktop_tests/test/durable_task_git_comparison_test.dart). A storage double does not demonstrate durability. |
| Is the failure at a component boundary? | [Hosted Git service](packages/desktop_tests/test/prepared_portable_git_service_integration_test.dart) uses an independent Environment and compiled test consumer; [desktop authority tests](../../app/test/prepared_portable_git_integration_test.dart) own host admission; [stock Diff/Git interaction](../../app/plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart) exercises the actual pane. |

Use the [testing guide](../../docs/development/testing.md) for setup and target
selection. For request counts rather than correctness, see the [retained
measurements and diagnostic commands](../../docs/experiments/portable-git-measurements.md#reproducing-the-diagnostics).
