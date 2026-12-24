# Chat Frontend

The prepared Flutter frontend contributes a Chat pane and a separate review
Inspection card. In the [stock descriptors](../../../../tools/stock_frontend_descriptors.dart),
the pane requests `chat.session` on its own backend, Session execution, the
rich editor and permission to open Session content Inspection. The initializer
only checks the captured strategy ID and opens pane `chat` on a match. It does
not acquire those services. If the pane cannot bind to its exact Chat backend
and strategy, it cannot switch to a replacement or a native Chat view. See
[pane service ownership](../../../../docs/architecture/plugin-system/main-content.md#pane-services).

Ordinary prompts appear on the right and canonical answers on the left. Both
display read-only Markdown with inert links. Unsupported content (such as a
table or unfinished code fence) shows the entire original as selectable text.
Select within one message to copy displayed text (`**Build**` copies as `Build`).
**Copy message** below the body appears on hover or focus and copies the exact
original Markdown, including line endings. **Copy code** above a nonempty
rendered fence copies its literal body with LF line endings, without the fence
or language. If the text contains a NUL character, Copy reports a failure
rather than placing truncated text on the desktop clipboard.

## Rich Composer

The first successful Chat snapshot creates the native editor from the exact
saved Markdown; restoration is not an edit or a save. The native editor owns
the document, selection, formatting, serialization and undo/redo. Chat owns
when to save the resulting string and when to submit it. History refreshes,
layout changes and Run updates do not replace the editor or undo history.

- **Enter** edits, including a literal newline in fenced code. Use **Send** to
  submit; Ctrl/Cmd+Enter is not bound to Send. Empty heading, list or code
  scaffolding is not a prompt. Chat does not trim a nonblank request.
- **Paste** into an empty top-level paragraph imports supported Markdown; in
  existing prose, a heading, list or code block it pastes literally. For a
  rejected import, **Ctrl/Cmd+Shift+V** pastes literally without losing the
  previous document. A selection spanning code and other blocks can be copied;
  make destructive edits within one block. See the [native editor and clipboard rules](../../../../app/README.md#native-rich-document-editor).
- **Unsupported at load** means the original Markdown is preserved read-only
  and can be sent unchanged. **Unsupported after an edit** means there is no
  safe serialization: correct or Undo the edit. Chat does not save an older,
  degraded or null value in its place.
- **Finish text composition** before saving, sending or leaving. Chat takes
  its Markdown snapshot **before** disabling input for Send; blur and disabling
  input are not IME commits. Neither pending composition nor an unrepresentable
  edit can be treated as a successful save or departure.

Saves are sequential: one request is in flight, and Chat snapshots the latest
document again when it settles. Edits made during a write coalesce into the
next save, even if the older write fails. Selection or
focus alone does not cause a write. There is no cross-window draft merge.

### Send and recovery

Send flushes the latest safe draft, asks Chat to [accept and clear it](../backend/README.md#draft-request),
then calls `startSessionRun()` on a **separate** bridge. Acceptance creates an
empty editor with a fresh undo history: neither Undo nor a delayed callback
from the old editor can restore the submitted prompt. Scheduling acknowledges
a Run handle, not model dispatch, a final answer or successful Run completion.

| What you see | What to do |
| --- | --- |
| History unavailable | Choose **Retry history**. There is no editor until the first successful snapshot. A later history read cannot overwrite newer local edits. |
| Draft not saved | The current document and undo history are still in the pane. Choose **Retry save**, edit again, press **Send** when available, or retry departure. Chat will not loop on the same failed revision. |
| Message not accepted | The pane keeps the draft and does not schedule a Run. Retry **Send** after a confirmed rejection. If the reply was lost, check the canonical history before resending: a missing acknowledgement is not proof of rollback, and ordinary draft submission has no receipt lookup. |
| Message accepted, but Run could not start | In this pane, **Send** with the empty composer retries *only scheduling*. Do not retype the message. The accepted occurrence is in history; the pending retry is local to this view, not restored on remount. |
| Run scheduled but failed later | Read the host's Run status. The user entry remains accepted; a Run failure is not an assistant answer or an invitation to retry submission. |

Editing requires the host's `canStart`, with no submission or accepted-entry
retry pending. Duplicate **Send** is blocked while one is in progress; the
document stays locked during an active Run, including approval waits. The `execution-configuration`
accessory location between history and composer is for independent controls
such as Model Preset, not Chat draft state.

**Leaving the Session** joins the same save queue until the latest draft is
acknowledged. A failed save keeps the pane and text available; a pending Send
refuses departure until it settles. A focus switch is not departure. Returning
creates a fresh editor from the saved Markdown, not from the old undo stack.
Forced disposal cannot guarantee an unacknowledged edit was saved. It releases
the editor and subscriptions and ignores late completions; it does not close
the core-owned Run. See [Session presentation settlement](../../../../docs/architecture/plugin-system/presentation.md#session-presentation-settlement).

## Activity timeline

Read from the **initiating user occurrence**, not from the text of the prompt
or the most recent Run. `buildChat` displays canonical entries in Chat's
order. Between a user entry and the next entry it shows the host's activity for
that occurrence. The scheduled handle belongs only to this presentation. On
reopen, an associated entry's semantic `runId` lets `openSessionRunActivity`
request a fresh Session-validated handle where needed. Missing evidence is
not a reason to schedule work. Reopening restores placement, not old handles,
open Inspection cards or actionable historical approvals.

| Evidence | What appears in the timeline |
| --- | --- |
| Live or terminal Run | For each completed model invocation, count tool proposals and native outputs with safe presentation, not narration or opaque native data. One output gets a compact row (tool alias or safe compact text if no presenter); two or more get one clickable group. With tools, the heading prefers the model's ordered batch narration (e.g. `Read these two files`), then safe native compact text, then `2 operations` for a pair. A proposal is not proof of execution. |
| Interrupted Run | Always shows the last observed state, even with no output. A historical wait is not a request to approve. Unfinished invocations, recorded settlements/failures and partial or settled model text remain labeled as observations; previously recorded tool outcomes remain inspectable. No canonical assistant answer is synthesized. |

The interrupted **display** omits text already used as group narration. It also
omits a last settled answer/refusal if its concatenated text exactly matches
the immediately following canonical assistant entry. Earlier matching text or
a later answer after another prompt is not that occurrence. This is not the
backend's [historical inference rule](../backend/README.md#historical-execution-projection):
interrupted evidence does **not** get final-answer deduplication in model input.

For a stale or doubled timeline, check `refreshCanonical` and `associateActivity`
in [the pane](lib/chat_strategy_frontend.dart): Chat captures `sessionStateRevision`
before hydration, checks it after subscribing and rechecks pending reads. This
discovers a late association or terminal write without polling on activity
updates or merging an older snapshot over a newly accepted entry. The [native
execution source](../../../../app/lib/frontend/session_execution_source.dart)
owns handle admission, compact activity and the Run status/approval controls
below the composer. Clicking a row or group opens [Activity Inspection](../../../../docs/architecture/plugin-system/presentation.md#activity-inspection),
not a tool action. For full command output see [Command Tools presentation](../../../command_tools/output-presentation.md).

## Accepted Feedback

A typed `ChatEntry.feedback` on an accepted review selects a **Review feedback**
row and comment count instead of displaying its model-facing payload. Similar
ordinary prose remains an ordinary message. Only **Inspect** opens the review:
its target is `dev.adele.chat.review-feedback` plus the canonical *occurrence*
ID, not the submission ID or a Run handle. Missing or ambiguous presentation
leaves the row available. Refresh and Run updates never open a card.

`buildChatFeedbackInspection` uses only `chat.feedbackInspection` on the
card's captured backend. It shows every comment in order with its exact text
and captured provenance (including the excerpt and comparison side), escaping
controls for display. These are historical locations, not links to current
source. The card cannot edit the review, inspect the Environment or start a
Run. A failed read shows unavailability, not guessed data or private storage
errors. Retirement cannot retarget the card to another backend; a fresh
explicit opening can capture a new presenter. See [Session content Inspection](../../../../docs/architecture/plugin-system/presentation.md#session-content-inspection)
and [Chat's feedback store](../backend/README.md#structured-feedback).

## Focused validation

- [Compiled Chat tests](test/chat_frontend_eval_test.dart) exercise the actual
  prepared widgets, native editor, save/submit/start failures, timeline grouping,
  hydration races and feedback Inspection. The scheduling retry case checks
  two start attempts but only one submission and draft write. For bytecode
  preparation, see the [Chat compiler](../../../../app/tool/chat_frontend_compiler.dart)
  and [desktop artifact guide](../../../../docs/development/toolchain/desktop-artifacts.md#reproduce-a-frontend-compile).
- [Desktop draft navigation](test/desktop/chat_draft_navigation_integration_test.dart)
  gates a backend write while leaving via Task Browser; rejection keeps the
  same mounted editor, and retry/reopen recovers the latest draft without a Run.
  The [durable Chat integration suite](test/desktop/durable_chat_session_integration_test.dart)
  also lives in `chat_strategy_frontend` for its Flutter test host, **not** its
  widgets: it exercises installed backends and Project storage without Chat EVC.
- For Diff and Chat panes together, see the [prepared Diff/Git review interaction](../../../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart)
  in `adele_plugin_interactions`. For installed Chat and a model request, use
  the [workbench cases](../../README.md#main-content-presentation).
