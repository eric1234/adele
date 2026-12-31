# Git

The stock Git plugin has no frontend. Its [backend entrypoint](packages/backend/bin/git_backend.dart)
publishes a Worktree Environment provider and two independent implementations
of [Diff Viewer's](../diff_viewer/README.md) public Capabilities. Git owns what
the comparisons mean and what an approval changes in the index. It does not
select the Project, publish Task or Environment identities, or own review UI,
comments or editor buffers.

| To investigate | Start here |
| --- | --- |
| Where a Task runs; what happens after a move | [Placement and retained state](#placement-and-retained-state) or [restoration and moves](#restoration-and-moves) |
| <a id="portable-unstaged-inspection"></a>`ChangeSetSource` on this or another provider's Environment | [Portable change inspection](change-inspection.md): scopes, repository observations and [executable prerequisites](change-inspection.md#environment-prerequisites) |
| Why Task comparison is unavailable | [Persisted Task anchors](change-inspection.md#task-comparison-anchors), not Worktree restoration |
| Whether a comment still describes this line | [Comment comparison identity](change-inspection.md#comment-comparison-identity), not an index mutation revision |
| `ReviewApprovalHandler`: stage or unstage a displayed selection | [Hunk, file and complete-layer review](review-approval.md), including [stale or unconfirmed approval](review-approval.md#stale-or-unconfirmed-approval) |
| Read or change files | [Filesystem operations](#filesystem-operations) and [stock `read_file` usage](../filesystem_tools/README.md#read-a-file) |
| Execute or clean up commands | [Direct foreground](processes.md#direct-foreground-execution), [noninteractive shell](processes.md#noninteractive-shell-commands), [buffered binary](processes.md#buffered-binary-processes) or [interactive PTY](processes.md#interactive-terminals) |
| Choose a proof | [Focused validation](#focused-validation); [historical inspection measurements](../../docs/experiments/portable-git-measurements.md) are diagnostics, not gates |

## Git Worktree Environment

### Placement and retained state

[Local Directory Project](../local_directory_project/README.md) can open a
directory that is not a repository. To establish a Git Task, the
[Worktree provider](packages/backend/lib/src/git_worktree_environment_provider.dart)
requires a local `file:` source that resolves to an existing Git worktree with
a commit. It captures the original full HEAD commit once, allocates a new Task
branch and linked checkout, and starts the checkout at that commit, not from
the source's uncommitted edits.

The **whole checkout** sits under `.adele/worktrees/<allocated-name>` beneath
the canonical selected Project source. If that source is `repo/sub/project`,
the **live Environment root** is `sub/project` *inside the new checkout*.
Placement is Git policy; Git neither selects the database path nor edits the
repository's ignore rules. Storage components must be direct directories, not
links even to other in-source directories.

Core retains Git's opaque Environment state: the Environment ID, original branch,
the source scope relative to its repository and the checkout path relative to
the selected source. No absolute checkout path is restoration authority. Git
also supplies a required [initial anchor](packages/backend/lib/src/git_task_anchor_schema.dart)
for that Environment: original commit and expected Task branch. The host
commits the Git row **with** the Task and primary Environment before publishing
them. Neither the provider-state snapshot nor the live object holds a second
comparison baseline. See [prepared establishment state](../../docs/architecture/product-model/environment-lifecycle.md#prepared-establishment-state)
for the transaction boundary.

Failed publication means no new Task/Environment pair, not that Git did
nothing. If establishment itself fails, Git attempts cleanup only with evidence
of its own branch/registration and a still-confined location. Even successful
establishment may be followed by a host commit failure that leaves the checkout
on disk. There is no general rollback of those external effects.

### Restoration and moves

Reopen a moved Project with its database at the new source; [Project opening](../../docs/architecture/product-model/project-storage.md#opening-and-publication)
loads records, not checkouts. When asked to materialize an Environment, Git
resolves the retained checkout and nested scope against the **current** canonical
source. The checkout's gitfile, linked metadata and registration in the common
repository must agree. A Session keeps that checkout across branch switches,
renames, deletion or reuse of the original branch, and a valid detached HEAD.
The original branch and baseline still govern [Task comparison](change-inspection.md#task-comparison-anchors),
not restoration, file access or process execution.

A healthy checkout needs no repair. After a whole-Project move, the existing
checkout must match a unique stale registration by relative placement and Git
metadata. The old path must be verifiably absent, not a copy or symlink.
Git repair can touch siblings, so the provider checks live siblings and rechecks
the inventory before repair, refusing foreign, aliased or ambiguous checkouts.
It verifies the repaired registration, checkout and scope before binding. Restore
never switches branches, substitutes a checkout or rewrites the original anchor.

Using ordinary linked worktrees and repairing only on relocation works with
maintained Git installations that predate native relative worktrees. A move
that requires unsupported or unsuccessful repair fails explicitly. The Git
commands used for placement [strip repository-routing variables](packages/backend/lib/src/git_process_environment.dart)
from the host environment; commands run *as Environment operations* instead
use a [child allowlist](processes.md#child-environment). See the
[provider implementation](packages/backend/lib/src/git_worktree_environment_provider.dart)
for naming, state validation and repair preconditions, and its [move, copy and
registration conflict tests](packages/backend/test/git_worktree_environment_provider_test.dart).

## Filesystem operations

[WorktreeEnvironment](packages/backend/lib/src/worktree_environment.dart)
implements the [workspace file contracts](../../packages/environment/README.md#files-and-authority)
relative to the live root. It lists bounded, sorted direct children and reads
bounded UTF-8 files with provider-produced, opaque revisions. Direct **file**
access rejects a symlink at the target or in any parent component, even one
pointing back inside. By contrast a process cwd can resolve through a directory
alias if its resolved directory remains confined.

The optional [external read](../../packages/environment/README.md#provider-file-addresses)
requires a live Environment in this provider generation. On POSIX, `/` starts at
the local filesystem root and `~/` at the Git backend's `HOME`, not the checkout
or the client's home. A missing or unusable direct home fails with
`home_unavailable` without affecting absolute reads. Both forms read one direct
regular UTF-8 file up to 1 MiB. Git checks the path for links before opening and
after reading, including the home directory's ancestors. This excludes symlinked
SDK paths even when they point inside the workspace; it does not guard against
arbitrary concurrent filesystem changes. [Provider tests](packages/backend/test/external_file_read_test.dart)
cover these limits. The workspace method `readFile` treats `~/` literally.

Create, replace and delete serialize against each other **per live Environment**.
Create is new-file-only under an existing direct parent. Replace and delete
require the observed revision; replacement stages complete bytes alongside
the file, preserves POSIX permission bits and rechecks before promotion.
The revision and path checks protect against stale cooperative edits; an
outside writer can still race the final rename or unlink. On POSIX a failed
create after exclusive reservation can leave an empty file: deleting it by
pathname could delete a concurrent writer's replacement. Inspect the actual
target rather than assuming failure left it absent. These are application
checks, not an atomic filesystem transaction, crash guarantee or OS sandbox.

## Focused validation

| Whose behavior is in question? | Source of evidence |
| --- | --- |
| Git provider semantics, without desktop hosting | Plain-Dart [Worktree and filesystem tests](packages/backend/test/git_worktree_environment_provider_test.dart), [snapshot parser](packages/backend/test/git_snapshot_parsing_test.dart) and [index approval tests](packages/backend/test/git_portable_review_approval_test.dart). The [inspection](change-inspection.md#focused-validation) and [approval](review-approval.md) guides route to narrower cases. |
| Native terminal or process supervision | [Process guide and tests](processes.md#focused-validation); [PTY shared-host integration](packages/backend/test/pty_host_test.dart) exercises the separately prepared native helper. |
| Git using actual Project storage or prepared components | [Git desktop tests](packages/desktop_tests/test/): [normal Task establishment](packages/desktop_tests/test/normal_task_git_integration_test.dart), [durable Task comparison](packages/desktop_tests/test/durable_task_git_comparison_test.dart) and [portable service](packages/desktop_tests/test/prepared_portable_git_service_integration_test.dart). |
| Diff behavior vs. host authority | [Diff Viewer](../diff_viewer/README.md) routes to frontend presentation and backend draft tests. The host owns [captured Capability grants and retirement](../../app/test/core/environment_capability_invocation_integration_test.dart) and [failed publication with surviving Git effects](../../app/test/core/durable_task_git_integration_test.dart). |
| Cooperation between stock plugins | [Move and reopen Local Directory with Git](../../app/plugin_interactions_test/project/durable_project_git_interaction_test.dart); [inspect, approve and open in Source from Diff](../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart). These are interaction tests, not Git API tests. |

For commands and prerequisites use [testing and validation](../../docs/development/testing.md),
[test ownership](../../docs/development/testing/ownership.md) and [native PTY preparation](../../docs/development/toolchain/native-dependencies.md#git-pty-preparation).
