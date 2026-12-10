# Review changes and edit source

Role: Product direction for review and manual editing in the stock development workflow.

Use **Diff** to decide what to accept and what to send back to the agent. Use
**Source** when the hunk doesn't show enough context or a hand edit is quicker
than describing the change. Neither requires making the editor the home of the
Session. The [Diff Viewer](../../../plugins/diff_viewer/README.md) and
[Source Editor](../../../plugins/source_editor/README.md) guides describe the
controls available today.

![Stock design mockup: a pending comment on date serialization in Diff, with the full due-date form visible in Source](code-review.png)

In the mockup, the reviewer asks to store a calendar date rather than a time of
day. They can leave that feedback on the serialization change and inspect the
form in full without losing their place in the review. The mockup illustrates
the interaction, not the exact controls shipped today.

## Choose a review scope

Diff is one review pane, initially hidden. With a Session presented, use
**Toggle Diff Viewer** in the Command Palette. Runs and file changes do not
open it on your behalf. The Session remembers visibility across a durable
Project reopen, not the last scope, selection or scroll position. Showing the
pane starts at **Unstaged changes**. This [remembered toggle](../../architecture/plugin-system/main-content.md#remembered-visibility)
is not a general hide/show system for every pane.

| Question | Scope | What stock Git compares in this Environment |
| --- | --- | --- |
| What still needs approval? | **Unstaged changes** | Index to working files, including nonignored untracked additions. |
| What hasn't been committed? | **Uncommitted changes** | HEAD to the resolved index (staged), plus the unstaged layer. |
| What changed over the whole Task? | **Task / Branch** | The Environment's retained Task baseline to HEAD (committed), plus the uncommitted layers. |

These are sets of changes, not three spellings of `git diff`. If HEAD contains
`A`, you stage `B` and then edit the file back to `A`, **both** changes matter:
the index still holds `B` for the next commit. An unresolved conflict is its own
state, neither approved nor normally approvable. A missing baseline makes the
Task comparison unavailable, not clean. Other SCM providers define their own
comparisons; see [Git change inspection](../../../plugins/git/change-inspection.md)
for the stock provider's rules.

Read one continuous, unified diff, file by file, then hunk by hunk. Keep review
controls with the change, not in a generic Inspection card. For longer reviews,
sticky file headers, expandable context, a Files jump menu or an explicitly
opened Changed Files list would help without requiring a permanent SCM browser.
Side-by-side Diff is postponed: the initial layout leaves room beside the
comparison for the actual source file.

## Approve or request a change

In stock Git, the resolved index **is** approval state. **Approve** stages an
eligible unstaged change; **Unapprove** unstages a staged one. Apply either to
a displayed hunk, file or complete layer when the provider supports that
selection. Neither changes the working file. Committed text can still receive
comments but cannot be unapproved: committing consumed its staging state.

There is no ordinary **Reject** button. Unstaging doesn't mean deleting code.
Ask for a revision in a comment, edit the file, or deliberately invoke an SCM
operation to discard, resolve a conflict or change history. That keeps a
destructive action out of routine hunk review. Likewise, prefer a configurable
Command such as `/commit` rather than a hard-coded Diff workflow. A future
Commit button should invoke that same Command. Committed work leaves
**Uncommitted changes** but remains in **Task / Branch** where it differs from
the baseline. A general branch browser, rebase UI or stash manager can be a
plugin; none is needed for this review loop.

Diff reads Git rather than maintaining a second list of approvals. Today it
rereads after confirmed approval; use **Refresh** after an external `git add`
or file edit. If an approval was not confirmed, refresh and inspect the index
before acting again. The aim is for Diff to observe relevant SCM and filesystem
changes through a cross-platform watcher and update without that manual step.
See [Git review approval](../../../plugins/git/review-approval.md) for current
selection and freshness rules.

## Comment on the comparison

**Save comment** collects feedback; it neither stages code nor sends a message.
Today you can comment on a verified line. Range, hunk and whole-file comments
are also intended. Comments belong to Diff's pending review for the Session.
They retain the original comparison, Environment, path, side, coordinates and
excerpt, not just a line number in today's file. A comment on a deletion
describes the old side; the line need not exist in the working file.

Show **Outdated location** when evidence says the comparison has changed;
**Outside current scope / not inspected** when this view cannot establish a
match. Never move feedback to unrelated text to keep a marker visible. Saved
comments survive a durable Project reopen and remain accessible even on a
clean Diff. Save or cancel unfinished text before hiding Diff or leaving the
Session.

**Submit Review** sends the complete saved batch to a compatible strategy when
durable backing and Run scheduling are available. Stock Chat shows one compact
review entry with a comment count and **Inspect**, not a message per line. It
leaves the user's unrelated Chat draft alone. Diff retains
the originals until acceptance is confirmed. Acceptance and starting a Run to
act on the feedback are separate: reopening the review must not silently send
or start it again. This is not a core Review object. See [the durable handoff](../../../plugins/diff_viewer/README.md#durable-review-handoff)
for recovery and [feedback acceptance](../../architecture/execution-model/feedback.md)
for the boundary between delivery and execution.

## Display in Source

**Open in Source** asks a [`DisplaySourceFile` provider](../../architecture/plugin-system/main-content.md#main-content-source-display)
to show a file; Diff need not know which editor is installed. Today the action
on an eligible unstaged text file sends its relative path. It opens the working
file, not a historical blob or the index, and doesn't position the cursor at a
hunk. Missing or ambiguous Source access leaves the change reviewable.

The aim is to reveal the relevant location from Diff, Chat, Search, Inspection
or a reference. How to navigate a historical location with no working-file
counterpart is still open. The stock internal editor may focus an existing
view; an external editor could serve the same request. Prefer Quick Open for direct
file navigation rather than requiring a filesystem tree. Today **Open Source...**
takes an existing Environment-relative path, not a fuzzy query. In the intended
navigation, ordinary open can replace the active editor, while **open to side**
adds a visible view. Browser-like Back/Forward per pane could retrace locations
without keeping a hidden tab for every file visited.

## Documents and editor views

```text
[ resolver.dart ][ graph.dart ][ resolver_test.dart ]
```

Source editors form a contiguous group in [the workbench](workbench-and-navigation.md#arrange-the-work-not-the-session).
Each is a pane in its own right, not a fraction of one narrow Source pane.
Start with visible editors side by side and vertical boundaries only: a single
order makes keyboard focus, moving a pane and drag reordering easy to reason
about. Hidden document tabs and arbitrary two-dimensional splits are postponed.

A **Document** is the text and its revision at an Environment and normalized
resource path. An **Editor View** is a way of looking at it: cursor, selection,
scroll and folds. Displaying an already-visible file normally focuses it.
A future **Split Current Editor** would explicitly create another view of the
same Document: change the text in one and both see the edit; scroll one and the
other stays put.

Switching Sessions is not closing a Document. Sessions sharing an Environment
in one window can present the same retained text and undo. Switching away must
not discard dirty work, and retention in one window is not recovery after a
restart or sharing between windows. The [native editor](../../../app/README.md#native-code-editor)
uses CodeForge behind an ADELE boundary; the widget does not decide document
identity or Save/discard policy.

## Save and handle outside edits

**Today:** Source uses explicit **Save**, with no autosave or external-change
watcher. Save conditionally writes the existing Environment file using its last
acknowledged revision. A stale revision leaves local text available rather
than forcing an overwrite. To inspect the new disk version, preserve any local
edits you need, close the buffer and reopen the file. Simply opening the same
path again focuses the retained buffer. Then refresh Diff to review what is
actually on disk. See [Open and save](../../../plugins/source_editor/README.md#open-and-save).

**Intended:** let agents, terminals and Diff see hand edits without an IDE
save ritual. Autosave may flush after a short pause; an explicit Save could
flush immediately. When an agent or shell changes a clean open file, reload it
while preserving view state. When local and external edits conflict, surface
the conflict rather than silently overwriting either version. Source and
[agent file tools](../../../plugins/filesystem_tools/README.md#patch-an-observed-revision)
share an [observed-state check](../../direction/agent-tooling.md#mutating-observed-source):
use the file revision that was read, not a guess that it is still current. This
can detect stale writes, not guarantee atomic replacement against every outside
writer on every filesystem.

## Work at the point of edit

Prioritize the aids that help a reviewer understand or change the code in
place: line numbers, syntax highlighting, folding and local find, with hover
documentation, go-to-definition, semantic highlighting, inline diagnostics
and basic code actions as useful extensions. Inline diagnostics need not imply
a permanent Problems panel. Subtle SCM gutter marks could jump to the matching
Diff hunk; approval still belongs in Diff. Avoid a second editor-specific AI
autocomplete/model system that would split Agent, model and cost choices.

A future **Reference in Draft** action on a selection should insert a structured
Environment/file/range reference such as `@lib/core/resolver.dart:72-91` in the
[Draft Request](chat-and-agent-workflow.md#draft-request). That points the agent to the code
the user wants to discuss; unlike a review comment, it isn't evidence about an
old comparison.
