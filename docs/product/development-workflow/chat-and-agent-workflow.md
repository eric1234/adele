# Chat and agent workflow

Role: Product guidance for writing a request, refining it with an Agent and following the
resulting work in stock Chat. The mockups show the intended experience, not the controls
guaranteed by the installed plugins.

A Chat Session has a home to return to: the conversation and the request you are writing.
Show the user's words on the right and the response on the left, with room for Markdown,
code, tables and links. Alignment should make authorship clear without avatars or a
repeated `You` / `ADELE Agent` label. Between messages, show
[what the Agent did](activity-and-console.md#activity-in-chat), not a wall of tool output.
A different strategy need not present a conversation at all.

In the intended [workbench](workbench-and-navigation.md#arrange-the-work-not-the-session),
Chat is the starting view. Temporarily hiding it to give Diff more room would not
end the Session, clear the draft or stop a Run. Scroll position and
expanded sections can belong to the window. Neither those nor its Inspection cards
belong in conversation history. For what can be opened and run today, see
[using a Chat Session](../../../plugins/chat_strategy/README.md#use-a-chat-session).

## Draft Request

The composer is a **Session document**, not an uncommitted message bubble. Write a
paragraph, a list of constraints or a fenced example in the rich editor; the
representation should remain useful as model input, not an opaque editor object.
Today Chat saves the exact Markdown separately from history. On normal departure it
waits for outstanding edits to be saved; if that fails, the pane stays available for
retry. Reopening a durable Project recovers the saved draft, not the old editor's undo
stack. Simply composing or restoring it does not send it to a model.

```text
Draft Request
    → immutable snapshot becomes user message
    → new empty Draft Request is created
```

**Enter** edits; **Send** submits. An accepted user message is not proof that its Run
started: scheduling is a separate step. See [composer behavior and recovery](../../../plugins/chat_strategy/packages/frontend/README.md#send-and-recovery)
if either step fails.
[Review comments](review-and-source.md#comment-on-the-comparison) are another kind of
user input: accepting Diff's structured submission leaves the Draft Request untouched.

**One document, two intended views.** The [compact composer sketch](initial-prompt.png)
starts with “Add due date to todo items.” Expand the *same* draft when it grows into
requirements. History can yield the pane temporarily, and a workbench focus action
could give the document more space. Collapsing it should require neither copying text
nor submitting the request.

![Design mockup: the expanded Draft Request contains editable due-date requirements and a separate field for requesting changes.](requirement-review.png)

**References and attachments.** In the intended editor, `@` completes a file in the
Session's Environment. `@foo.rb:40` and `@foo.rb:40-80` illustrate references to a
line or range, not just literal path strings; a selection in
[Source](review-and-source.md#work-at-the-point-of-edit) should supply an equivalent
reference. Dragging in an image should keep it visible in the draft. If the effective
model cannot accept it, explain why and let the user choose a compatible model/provider.
Do not silently switch accounts or drop the image. Structured references, image
attachments and the expanded view go beyond today's
[rich Markdown composer](../../../plugins/chat_strategy/packages/frontend/README.md#rich-composer).

## Requirements, Plan and Code

The following is a **configurable workflow**, not a state machine inside Chat. A user
can start in Code, stay in Requirements for several iterations, or skip Plan. Ask and
Debug are other plausible roles.

| Step | What the user should get |
| --- | --- |
| **Requirements**: refine a rough request | Starting from “Add due dates to todo items,” clarify that the field is optional, existing items must still load, and overdue dates should be visible. Investigate the application only to resolve important ambiguity. Use draft tools to improve the Markdown in place and expand a substantial result for review. Don't start choosing storage types or editing the application. |
| **Plan**: turn requirements into an approach | Map the change to the data model, UI and tests. Offer the resulting [Plan document](activity-and-console.md#session-progress-and-plan) for review; the user can request revisions rather than having to approve implementation immediately. |
| **Code**: implement and validate | Work against the reviewed requirements and plan. The user can follow operations, inspect results and [review the changes](review-and-source.md), rather than reading every process line in Chat. |

**Document-specific editing** would let the user type an instruction next to an
expanded draft or Plan, for example `Rename "Due Date" to "Deadline" in the UI and data model`,
and choose **Apply**. The instruction targets that document; the resulting edit should
be one undoable editor transaction. Its inference counts toward Session usage without
needing to appear as another ordinary Chat turn. Today's editor does not provide an
Agent draft-edit tool or an automatic role transition.

## Agent and model controls

Put the Agent choice near the request so the user can see *what kind of work* a
submission asks for. The effective provider, model and reasoning effort should be
visible but visually secondary. `Requirements | Fast · Low | Refine` illustrates the
design: an Agent, a model preference and an action, not three aliases for a strategy.

- **Agent today:** define a named set of instructions in
  [Agent Configuration](../../../plugins/agent_configuration/README.md#authoring-an-agent).
  With no Agents configured, Chat hides **Agent:** and can run without one.
  Creating the first Agent makes the control appear automatically. Use it to
  switch Agents. Saved edits update the open Session. The selector and new Run
  preparation select the first remaining Agent if the choice is missing or
  confirmed deleted, or clear it if none remain. Selection neither installs tools
  nor changes providers. In the fuller design a configuration could
  supply role context, permitted tools, a default Model Preset and a submit label such
  as **Refine**. Requirements is a likely stock initial Agent once defaults exist;
  users could start with another.
- **Model today:** name a preset for its purpose, such as `Fast`. It identifies *one
  configured provider instance and exact model*, with optional reasoning effort; the
  name is not a cross-provider class. Renaming it keeps its ID. In
  [Model Configuration](../../../plugins/model_configuration/README.md#choosing-a-model-preset),
  browse the catalog or enter IDs directly and save the preset. The selector and
  new Run preparation automatically select the first saved preset when a choice
  is unset or confirmed deleted. Use **Model Preset** to switch or **Refresh**
  after editing Settings. Global Settings starts with no presets; unlike Agents,
  a configured model is required to run Chat on the normal desktop.
- **Changing the next Run:** Agent and Model Configuration supply independent
  [execution controls](../../architecture/plugin-system/presentation.md#session-semantic-locations).
  Edit or select either while a Run is waiting for approval: on resume that Run still
  has its captured Agent instructions, provider, model and effort. The *next* Run uses
  the new choices. By contrast the separate
  [Environment-root `AGENTS.md` source](../../../plugins/agents_md/README.md) rereads
  guidance for each inference. See
  [inference preparation](../../architecture/execution-model/inference.md#inference-preparation)
  for this distinction.

A future Agent tool such as `select_agent` could select Plan by **stable Agent ID** so
the next submission is ready. Its instructions could suggest a fixed progression or
leave the choice to the model. This is not a handoff during this Run; that would require
explicit orchestration behavior. A user override of an Agent's default preset could
persist until reset or a change of Agent. For experiments the composer might also offer
a direct provider/model override, displayed as **custom**, not as a named preset.
Neither override is implied by manual ID entry when authoring a preset today.

## Commands and Skills

An **Agent** supplies a continuing role; a **Skill** would supply instructions for one
kind of invocation, such as `review-api`, `security-review` or `write-tests`. Typing `/`
in the composer could discover Skills or application Commands. Choosing `/commit` as an
Ask Agent without SCM-write access must not grant commit authority. A capability-dependent
Command should be unavailable where its requirements are not met.

A **Command** is a semantic user operation, not a Skill or a shell tool. The
[Command Palette](../../../app/README.md#command-palette) works today: for example,
**New Terminal** invokes the same action as the Console menu. The host owns registration,
resolution and admission; plugins can contribute operations. Slash discovery, suggested
plugin shortcuts and configurable host-resolved bindings are direction, not features
of the existing fixed palette shortcut. See [Commands and input](../../architecture/plugin-system/commands.md).

## Following a Run

After submitting, read activity beneath the initiating user entry. Today the composer
locks while the Run is active. If a tool requires a decision, the
[host's approval controls](../../../app/lib/ui/execution/run_execution_status.dart)
identify the proposed operation and offer **Deny** or, when safe, **Allow once**.
That decision concerns this invocation, not all future similar commands. Moving to
another Session is not a decision or a cancellation. An interrupted historical wait
cannot be approved.

The intended timeline keeps decisions visible as actions, never buried in a collapsed
operation group. While work proceeds the activity summary should update and **Send**
should become **Stop** so the user can explicitly interrupt. There is no general
cancellation control today; closing a pane is no substitute
([Run lifecycle](../../architecture/execution-model/lifecycle.md#run-lifecycle)).
Follow streaming work only while the reader is near the bottom. If they scroll up to
compare an earlier answer, leave it in view and offer **Jump to latest**.

## Context, usage and cost

Two future status indicators answer different questions:

- **`Context 37%`: Will the next request fit?** Estimate the input given the current
  strategy, Agent, model window and draft *as if submitted*. Changing models can change
  the percentage without changing a word. A popover could show the token breakdown and
  **Compress Context**. Compression should summarize earlier material for future inference,
  leave the full visible conversation intact and mark where the inspectable summary takes
  effect. This is replaceable context-plugin behavior; current Chat builds a
  [historical projection](../../../plugins/chat_strategy/packages/backend/README.md#historical-execution-projection),
  not aggregate compaction.
- **`Cost $0.42` or `Cost Included`: What did this Session consume?** Account per actual
  invocation, including document edits and work on other conversation branches, not
  using the model selected now. One Session may mix subscription, direct API and
  local/free models. Where evidence exists, a turn detail can show provider/model,
  tokens, caching, billed spend, subscription coverage and API-equivalent value; a
  Session detail can total and break these down without treating equivalent value as
  a bill. Show quota/allowance pools or rate limits only when the provider exposes
  them. If exhausting an allowance changes future billing, make that transition visible.

## Conversation forks

In the intended Chat workflow, editing an *already submitted* user message starts a new
branch and preserves the original continuation. A small `‹ 2 / 3 ›` at the divergence
would let the reader switch: only the active branch contributes conversation context,
but all incurred usage still counts. Forks normally share the same Environment, so
exploring alternative wording does not roll back file edits. Forking into a different
Environment would be a separate explicit operation. This is Chat strategy state, not
a generic Session or SCM branching requirement; the
[current conversation store](../../../plugins/chat_strategy/packages/backend/README.md#canonical-state)
records ordered occurrences.
