# Activity and Console

Role: Product guidance for following Agent work without losing the conversation. Chat summarizes, Inspection explains a selected occurrence, and the shared Console gives streams and interactive shells room. The Session progress and Plan examples are intended contributions, not prerequisites for these surfaces.

## Activity in Chat

When a response takes eight operations to produce, the reader usually wants to know *why*, not see eight expanded log entries. Keep related activity between the initiating request and the next message. Show one presentable operation directly. For several, use a compact, clickable summary. For example, the same place in the timeline could read:

```text
While working:   Investigating resolver cycle handling...
Afterward:       Investigated resolver cycle handling · 8 operations
```

Today [Chat's timeline](../../../plugins/chat_strategy/packages/frontend/README.md#activity-timeline) groups the presentable outputs of a completed **model invocation**, within the activity associated with that user entry. It doesn't group by matching prompt text or attach everything to the latest Run. A batch may have a short model-authored purpose; absent that, a safe compact description or an operation count is enough. Narration is not another operation or a final answer. For provider-native activity, display only detail or summaries the provider actually exposes for presentation. No summary is a valid outcome; opaque continuation data is not material to show. See the [OpenAI frontend](../../../plugins/openai/packages/frontend/README.md) for a presenter that can show reasoning summaries.

A **proposal** is not proof of execution. Distinguish what was proposed, what the user allowed, and what outcome was observed. If only interrupted evidence survives reopening, show the last observed state, not a success mark, synthetic assistant answer or live approval button. An active approval remains an explicit [Run decision](chat-and-agent-workflow.md#following-a-run), never an incidental click on a compact row. [Execution evidence](../../architecture/execution-model/evidence.md#observations-and-activity) is separate from Chat's saved messages and from any tool-owned transcript.

## Inspection cards

Clicking the group should answer “What happened?” in a few lines; clicking **one** operation should answer “What exactly did it do?” without replacing the group. For example, the compact row `✓ Search for foo, bar, or baz` leads to this design sketch:

```text
Inspection

SHELL · Search for foo, bar, or baz

Command
grep -RnE 'foo|bar|baz' ...

Output
first lines...
...

[Show full output]
```

Inspection is a window-local stack, not a history database. In the stock [workbench](workbench-and-navigation.md) it sits on the right and scrolls independently. Each explicit open adds a **new** card at the top, even for the same target. A separate way to focus an existing card might be useful; that is not what opening does. Existing cards stay in place, expanded or collapsed. Collapsing keeps an identifying header; dismissing removes the view, not the operation or its data. Leaving the Session clears the stack. No manual reordering is needed, and neither incoming activity nor reopening history should open cards unasked. See the [Inspection host](../../../app/lib/ui/inspection/inspection_host.dart) and [activity presentation boundary](../../architecture/plugin-system/presentation.md#activity-inspection).

Use the *next surface that answers the question*, rather than requiring every tool to open the same three views:

| Starting point | Useful next view |
| --- | --- |
| A shell command in Chat | Inspect its arguments or script, working directory, outcome and a short live preview. **Show more** explicitly opens the retained output in a read-only Console tab. |
| A file read or edit | A read can lead from an excerpt to [Source](review-and-source.md#display-in-source); an edit can lead to Diff, with no intermediate card if comparison is the point. These are design paths, not guaranteed links for every tool. |
| A search, change set or MCP invocation | A result list, metadata card or plugin-specific structured result may be more useful than Console text. Missing rich presentation need not erase compact evidence. |
| Accepted review feedback | **Inspect** on the Chat row shows all submitted comments and their captured excerpts. This is a [Session content inspection](../../architecture/plugin-system/presentation.md#session-content-inspection), not a tool result, editable draft review or proof the lines still match current source. |

## Session progress and Plan

Some information should appear **without** the reader opening a card. A future TODO/Progress plugin with work items for this Session could contribute status above the explicitly opened inspections:

```text
SESSION PROGRESS

✓ Understand resolver architecture
✓ Reproduce cycle failure
◔ Implement resolver fix
○ Add regression tests
○ Validate test suite

Overall progress
━━━━━━━━━━━━━━━━━━────────────
```

Distinguish complete, in progress and not started; estimates or weights can inform a bar without claiming a precise percentage. Finishing every item in one Session neither finishes the Task's other Sessions nor moves the Task to a different user-controlled workflow category. Progress belongs to the contributing plugin, not to the Inspection stack.

The **Plan** answers a different question: *what approach are we reviewing?* In the intended [Requirements → Plan → Code workflow](chat-and-agent-workflow.md#requirements-plan-and-code), a Plan plugin supplies an editable document and Main Content pane, with an optional document-specific instruction field. Review the approach alongside Chat, or request a revision before starting implementation. A progress list can advance while that document remains available for reference.

![Design mockup: Chat offers Review Plan or Proceed with Implementation; the editable plan and selected activity details remain visible beside it.](plan-review.png)

Neither document nor work items are a Chat transcript or a core Task/Session field. A Plan might live in a versioned Markdown file, plugin-owned storage, or both; whether TODOs are sections of it, derived from it or maintained independently remains open. See the [tooling direction for plans and progress](../../direction/agent-tooling.md#plans-progress-and-user-input).

## Shared Console

Use the Console for a concrete resource or an output stream, not as a single permanent “Terminal” panel. The window hosts the tabs, selection, visibility, creation menu and close confirmation. Contributors own what each tab displays, where it is eligible and what closing it means. Task Browser has no Console.

A new Session starts with the Console hidden, even if another Session in the same Environment has it open. In the Command Palette, choose **Toggle Console** to show or hide the whole strip, even when it has no tabs. **Hide console** in the header also returns the space to the workbench. Neither action starts a shell. **New Terminal** and **Show more** reveal the Console and remember that choice for the current Session.

Only visibility is remembered across a durable Project reopen. A visible Console can be empty after restarting ADELE; it does not recreate tabs or shells. A volatile Project loses the choice when the Project closes.

| | Interactive Terminal | Command Output |
| --- | --- | --- |
| How it opens | Choose **New Terminal** in the Console **+** menu or Command Palette. The palette can reveal a hidden Console and invokes the same creation action. | Inspect a `run_command` occurrence, then choose **Show more**. Neither Agent execution nor opening the card creates a tab on its own. |
| Whose work it is | A writable shell in the presented Session's **canonical Environment**, never a fallback to its Task's primary Environment. The provider chooses the interactive shell and its startup. | A read-only reader for the **originating Session, Run and tool invocation**, whether the command used literal arguments or a shell script. It is not a child of Terminal. |
| Where to find it again | Sessions sharing that Environment can revisit the same live shell. Hiding the Console or visiting Task Browser doesn't stop it; restarting ADELE doesn't restore it. | Reopen the output from the original invocation. Two identical commands can have separate transcripts; sharing an Environment doesn't share the output tab. |
| What close means | Ask before closing an opening or running shell: an idle-looking prompt doesn't prove its work is done. If cleanup is uncertain, say so rather than claim the process stopped. | Dismiss the card and the tab can stay open. Closing the tab does not send input, stop the command or delete retained output. |

**Reading long output.** The card follows recent output; the expanded reader lets you scroll back or select text without being pulled to the tail. Choose **Follow output** to catch up. If capture stopped partway through, label what remains as partial. Opening an output view must not rerun the command.

For today's behavior see [Terminal close and exit policy](../../../plugins/terminal/README.md#terminal-policy), [Command Output and replay](../../../plugins/command_tools/output-presentation.md) and the [shared Console's tab and view lifetimes](../../architecture/plugin-system/presentation.md#shared-console). The same host can accommodate other explicitly opened streams without giving them interactive shell access or forcing them to adopt Terminal's cleanup policy.
