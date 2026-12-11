# Diff Viewer

Use **Toggle Diff Viewer** in the Command Palette to inspect changes in the
presented Session, approve a change, or save line comments for review. Approving
a change and submitting comments are independent: neither implies the other.

## Presentation

Diff starts hidden. Each canonical Session remembers whether its single Diff
pane is visible, including across a durable Project reopen. While hidden, Diff
occupies no layout space and requests no snapshots. Showing it opens a fresh
pane on **Unstaged changes**; it needs no Chat, executable strategy or Run.
If a comment has unsaved text or a comment write is pending, Diff refuses
to hide or leave the Session. The editor and visibility choice stay intact:
wait for the write, or **Save comment** or **Cancel editing**, then try again.
See [remembered visibility](../../docs/architecture/plugin-system/main-content.md#remembered-visibility)
for the host's part in that decision.

Choose the scope that answers your question. Each reads one structured snapshot
of the Session's Environment; the pane does not watch files for changes.

| Scope | What stock Git shows |
| --- | --- |
| **Unstaged changes** | Index to working content, including supported nonignored untracked files. |
| **Uncommitted changes** | Staged (HEAD to index) and unstaged changes separately, plus conflicts. A staged edit and its unstaged reversal both remain visible. |
| **Task / Branch** | Committed changes from the selected Environment's retained baseline to HEAD, plus the uncommitted layers. Committed work remains visible after the working tree and index are clean. |

Use **Refresh** after an external change. If the inspection provider is missing
or a read fails, the scope is unavailable or in error, **not clean**. **Retry**
reads the selected scope again. A missing Git baseline affects Task / Branch,
not the other scopes. Binary, oversized and unsupported entries carry status
rather than pretending to be empty text changes. See [Git change inspection](../git/change-inspection.md).

**Open in Source** on an eligible unstaged text file passes its unchanged
relative path to a Source provider. It opens the working file, not an index or
historical blob; deleted files and staged, committed and conflict rows have no
such action. Missing or ambiguous Source access does not discard the Diff.
[Source Editor](../source_editor/README.md#ownership) owns its buffers and undo.

### Review approval

**Approve** a displayed unstaged hunk or **Unapprove** a staged one. The file
actions apply to the complete displayed file change; certified additions and
deletions, including empty files, have file actions but no hunk actions.
**Approve All Unstaged** and **Unapprove All Staged** mean the *entire* reported
layer in this source scope. An unsupported entry or an aggregate limit can
withhold that action without disabling eligible individual files or hunks.
Committed changes and conflicts are never approval targets.

Each action needs its own kind of provider-issued revision (hunk, file or
layer) **and** access to the approval handler. Diff sends the exact file path
and hunk index for a hunk, the path for a file, and no path list for a layer.
The opaque revision accompanying each selection checks freshness; it is not
permission. Diff neither infers eligibility from rendered text nor calculates
revisions or patches. Missing approval access leaves inspection, Refresh and
eligible Source navigation usable. Stock Git
changes only the index, not working files, commits, Source buffers or the Task
baseline. See [Git review approval](../git/review-approval.md) for eligibility
and index checks.

- **Confirmed:** Diff reads the selected scope again instead of moving rows
  optimistically. If that read fails, retry the **read**, not the mutation.
- **Not confirmed:** select **Refresh**, inspect the resulting layers and make
  a new selection before acting. A read begun during a pending mutation stays
  read-only; refresh again after settlement. Retirement or a scope change
  prevents stale results from updating the pane, but cannot undo an index write
  already admitted. No write is automatically retried.

## Pending comments

Choose **Comment** on a certified line, enter text, then **Save comment**. A
deletion anchors the old side; additions and context anchor the new side. The
provider certifies the displayed comparison independently of whether the change
can be approved, including for committed text. The anchor preserves the original
Environment, relative path, layer, side, coordinates and exact excerpt. It is
not a live file reference. See [Git's comparison identity](../git/change-inspection.md#comment-comparison-identity).

**Pending review comments** lists *all* saved comments for this Session in
creation order, even on a clean Diff or outside the selected scope. Identical
text on the same line still creates distinct IDs. **Edit** changes only the
body; edit and delete use the selected record's version. The pane editor is
single-line: existing multiline comments can be read and deleted, but cannot
be edited in the pane. Refresh and scope changes preserve an open editor.

| Location label | How to interpret the original anchor |
| --- | --- |
| **Current location** | The displayed comparison, side, coordinates and excerpt match the anchor. |
| **Outside current scope / not inspected** | The pane lacks the evidence to compare: for example, a different scope, a failed read, a conflict in the relevant layer or an uncertified comparison. |
| **Outdated location** | There is positive evidence of a changed comparison or location, or the path is absent from a fully inspected layer. Diff never silently reanchors it. |

After a confirmed save or delete, Diff reloads the stored collection. If the
write is **not confirmed**, it may already have committed. **Reload comments**
reads the draft and current handoff without rescanning Git. Check what was
actually saved; if the editor selection was invalidated, its text is retained
until you cancel and explicitly select again. Do not replay a create based on
matching text or location. Unavailable storage means *unknown*, not an empty
draft: any last confirmed comments stay visible, with comment mutations disabled.

## Durable review handoff

Saving a comment is not sending feedback. Drafts survive durable Project
reopen; an explicitly volatile Project can keep pending comments only for its
live lifetime. Failed durable access never falls back to temporary storage.
Submission requires **durable** backing, even if saving comments succeeded.

1. **Prepare.** Save or cancel the open editor. When the Session has a compatible
   feedback target and the host can start a Run, choose **Submit Review**. Diff
   freezes the complete saved batch at the displayed draft revision under one
   submission ID, not just comments on visible lines. Reload a stale batch;
   edit or delete comments in an oversized one. Diff never splits or truncates it.
2. **Deliver.** Diff durably records the delivery attempt before dispatching
   the frozen payload. Until a matching strategy receipt identifies the Session,
   submission and accepted occurrence, the original comments stay frozen. Diff
   records that receipt and clears only the original comment versions in the
   same transaction. New comments can then be saved; the strategy owns the
   accepted occurrence.
3. **Schedule.** Before asking the host to start a Run for that occurrence,
   Diff records a separate numbered scheduling attempt. Confirmation binds that
   attempt and occurrence to a Run ID. Acceptance survives scheduling failure;
   even a confirmed association is not proof of model execution. A new batch
   cannot replace this handoff until its Run association is recorded.

**Recover from an interruption:** reopening or remounting reads the retained
state; it never resends feedback or starts a Run. Use **Reload comments** if
the saved state is uncertain. For a prepared but undelivered review, use
**Deliver prepared review**. After an attempted delivery, use **Reconcile
acceptance**; **Retry same review** is offered only when lookup and host evidence
allow resending that exact payload, not merely because a receipt is absent.
For an accepted review, **Reconcile Run** checks the existing occurrence-to-Run
association without starting another. After a scheduling attempt, **Retry Run**
requires positive host evidence that *that attempt* did not start. A missing
acknowledgement or lost owner can leave the outcome uncertain. See the
[feedback architecture](../../docs/architecture/execution-model/feedback.md).

## Ownership

| Change this | Start here |
| --- | --- |
| Public inspection and approval contract | [Diff declarations](packages/contract/lib/diff_viewer_contract.dart): `ChangeSetSourceService` returns immutable snapshots of files, hunks and lines; `ReviewApprovalHandlerService` accepts revision-bound selections. Compatible providers can implement either Capability; the pane resolves each independently. |
| Pane controls and access | [Diff frontend](packages/frontend/lib/main.dart) and [stock descriptor](../../tools/stock_frontend_descriptors.dart). The host binds each Capability call to its exact provider and the captured Session/Environment; only the provider gets buffered-process access. Diff has no direct process or file grant and imports neither Git nor Source. |
| Pending drafts and outgoing handoff | [Draft declarations and bounds](packages/contract/lib/review_draft.dart) and [Diff storage backend](packages/backend/lib/diff_viewer_backend.dart). `diff.reviewDraft` is an optional service on the pane's exact owning backend, not a discovered Capability. Missing or failed storage does not disable inspection, approval or Source navigation; a captured grant cannot retarget a replacement. |

## Focused validation

Use the [maintained test targets](../../docs/development/testing.md#maintained-test-targets)
with the [pinned toolchain](../../docs/development/toolchain.md). Choose the
owner of the assertion:

| Concern | Target and evidence |
| --- | --- |
| Contract or stored state | `diff_viewer_contract`: [DTO and transport tests](packages/contract/test/). `diff_viewer_backend`: [draft identity and SQL failures](packages/backend/test/review_draft_backend_test.dart), [submission and attempt reconciliation](packages/backend/test/review_submission_backend_test.dart). |
| What the pane offers or recovers | `diff_viewer_frontend`: [compiled pane tests](packages/frontend/test/diff_viewer_frontend_test.dart). The [hosted draft suite](packages/frontend/test/desktop/durable_review_draft_integration_test.dart) in this target exercises the actual backend and Project storage, not the UI. |
| What the host authorizes | `adele_desktop`: [remembered visibility](../../app/test/prepared_main_content_host_test.dart), [contextual invocation](../../app/test/core/environment_capability_invocation_integration_test.dart), [source display](../../app/test/main_content_source_display_test.dart) and [feedback reconciliation](../../app/test/session_feedback_presentation_test.dart). |
| Stock plugins together | `adele_plugin_interactions`: [Diff/Git/Source, including refused hide](../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart), [Git over an independent Environment](../../app/plugin_interactions_test/review/prepared_portable_git_stock_integration_test.dart) and [durable review/Chat reopen](../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart). |
