# Stock plugin topology

Role: Reviewed technical direction for composing the stock development workflow.

Use this guide to decide **who should own a behavior, who needs to consume it,
and what still works if either is absent**. The divisions below are not a
package inventory, a mandatory activation graph, an implementation sequence, or
a checklist of interfaces to build. Search might share an implementation with
Filesystem Tools; forking might stay inside Chat. What matters is whether a
consumer needs the other plugin's *semantics*, not whether both ship by default.
The linked architecture defines accepted boundaries. Stock choices are
revisable; an installation need not include every participant.

## Choosing an interface owner

- **Start with the state or decision that must remain valid.** Core needs to
  validate a Session's strategy at creation and run it without a frontend, so
  the minimal strategy registry and execution facade are public core contracts.
  That does not make conversation history core data. Likewise, Task lifecycle
  needs an Environment provider, not knowledge of Git branches. The
  [product model](../architecture/product-model.md) and [execution model](../architecture/execution-model.md)
  own those invariants.
- **Put a narrower interface with the domain that gives it meaning.** Git can
  implement Diff's review contract without owning it. A Chat turn action, a
  Task Browser summary, or a future Goal iteration hook would belong to its
  specific ecosystem. Look for independent uses before promoting one to core;
  a second contributor alone does not make an interface universal. The
  [extension model](../architecture/plugin-system.md#recursive-typed-extension-points)
  and [dependency rules](../architecture/dependency-rules.md#choosing-a-public-api-owner)
  explain how to share a contract without importing an implementation.
- **Name the role, not the slot.** Navigation results, Session status and
  Inspection details serve different purposes regardless of where they appear.
  [Main Content](../architecture/plugin-system/main-content.md) composes ordered,
  contiguous groups, not a fixed enum of Chat, Diff, Source and Artifact panes.
  Settings and [Commands](../architecture/plugin-system/commands.md) also cross
  workflows: plugins contribute settings, semantic actions and potentially
  suggested bindings; the host composes them and resolves input. A palette or
  keybinding is a way to invoke an action, not a reason to require a pane.
- **Remove one participant from the example.** If Git disappears, a Git-backed
  operation may be unavailable; the host should neither activate a replacement
  nor move work already admitted to one. If only a detail view disappears,
  execution shouldn't fail with it. A contextual default is an installation or
  configuration choice, not a license to ignore a missing required provider,
  policy or grant. Each contract defines its own failure behavior.

## Project selection, Task browsing and Environments

[Local Directory Project](../../plugins/local_directory_project/README.md)
answers *which source?* Its selector turns a directory choice into a URI or
cancellation; its named provider describes backing. Core opens and publishes
the Project. A recent-Project list, a GitHub picker or a cloud catalog could
offer other selectors without redefining Project identity. Multiple selector
actions are choices, not candidates in a priority contest. With none, there is
no picker; a caller with a known source and provider need not use one. A failed
selection does not replace the open Project. See [selector ownership](../architecture/plugin-system/presentation.md#project-selector-ownership)
for the exact selector/provider pairing.

[Task Browser](../../plugins/task_browser/README.md) presents the opened
Project's Tasks and top-level Sessions. It makes sense outside Session Main
Content: users may be choosing what to open before there *is* a presented
Session. The browser submits Task intent or a Session strategy choice; core
owns publication and the window owns navigation. Browsing needs no live
Environment. In a richer browser, domain plugins could contribute Task/Session
summaries and actions: Git status, Session TODO progress, or Accounting cost.
The browser could compose these fragments without reading anyone else's tables.
Missing summaries should leave selection usable. See the intended
[workbench and navigation](../product/development-workflow/workbench-and-navigation.md).

**Why opening a Project doesn't require Git.** A non-repository directory can
be a valid Project source. For a new Task, core selects an Environment
provider in a separate operation. The stock [Git Worktree provider](../../plugins/git/README.md)
establishes a checkout for a suitable source and can reject one that the
Project picker accepted. Task, Environment, branch and worktree are not one
identity. Creating a Session or requesting inference is a separate choice; a
missing model need not prevent creating a Task. Core retains the association;
the provider understands its resources, restoration and any safe release or
destruction. The [Environment lifecycle](../architecture/product-model/environment-lifecycle.md)
defines what establishment and reopen actually guarantee.

A Docker provider could instead establish or reconnect a container and expose
its filesystem and process services. Tools and editors should use the services
available in the Session's associated Environment, not detect Docker or assume
a local checkout. Conversely, Git can offer change inspection, approval, or a
future commit Command independently of providing the Environment itself.

## Strategies and Session interaction

[Chat](../../plugins/chat_strategy/README.md) owns the conversation: its draft,
accepted user and final assistant entries, and decisions about what to send or
do next. Its backend drives the public orchestration facade, not `agent_kernel`.
The host owns Run admission, exact execution bindings, evidence, policy and
approval. For example, accepting a draft into history and scheduling a Run for
that occurrence are different acts; a tool result is evidence, not another Chat
message. The frontend contributes its own ordinary Main Content pane, places
execution controls and groups activity between messages. It does not authorize
tools or choose the model. Chat can execute without its pane, accommodate a
model with no tools, and show a conversation without configuration accessories.
Even an empty workspace can open a retained Session without starting a Run.

A future **Agent Interaction** plugin could offer strategy selection and
shared presentation framing. It would consume core Session creation and the
strategy registry, not sit between every strategy and core. In contrast, a
**Session Forking** action at a Chat turn needs conversation semantics: the
fork point, lineage and navigation mean something to Chat. Those could be
Chat-owned state or a Chat-compatible extension rather than a new core Session
kind. Neither choice is necessary for other strategies to execute.

**Delegation is different from a conversation fork.** In the accepted
[child Session model](../architecture/product-model.md#child-sessions), core
owns the same-Task child relationship and strategy binding; the parent
strategy orchestrates the handoff and presents the child's activity/results.
The child could use a different strategy and share its parent's Environment
or use another in the Task. It isn't normally a peer in the top-level browser;
it needn't have a frontend to do delegated work. This is not a current
child-creation facility. For the intended user experience, see
[Chat and agent workflow](../product/development-workflow/chat-and-agent-workflow.md).

## Configuring a turn and observing it

The controls beside a request need not belong to the strategy rendering the
request. Chat chooses where to mount a [Session execution-configuration location](../architecture/plugin-system/presentation.md#session-semantic-locations);
the contributors can serve another strategy at the same semantic location.
The following contributions affect the same turn in different ways:

- [Agent Configuration](../../plugins/agent_configuration/README.md) owns
  Agent definitions, Session selection and the selected Agent's instructions.
  Selecting an Agent is not selecting an executable strategy or granting tools.
  Agent-associated constraints could contribute to policy; they would not
  override host authorization. No Agent is provisioned by default today;
  possible stock defaults are not a requirement that every Session have one.
- [Model Configuration](../../plugins/model_configuration/README.md) owns the
  Session's Model Preset preference: configured provider, model and optional
  reasoning effort. A provider catalog can inform editing; a preset is not a
  live provider, and publishing a provider doesn't select it. Broader routing
  and model-callable Agent or model controls could change the Session's choice
  for its *next Run*. Editing it during an approval wait does not rebind the Run;
  deliberate intra-Run handoff would be a strategy operation.
- [AGENTS.md](../../plugins/agents_md/README.md) interprets repository guidance
  from the Session's Environment, subordinate to explicit user requests. Unlike
  the Run-captured Agent instructions, this source reads afresh for each
  inference. Chat activates neither source. Skills, Agent Roles, repository
  maps or memory could contribute independently; none belongs to the file
  reader merely because it also supplies context. Each contributes through
  [inference preparation](../architecture/execution-model/inference.md#inference-preparation),
  rather than rewriting a provider request. Composition order confers no authority.

[OpenAI](../../plugins/openai/README.md) supplies configured provider instances
and owns their authentication behavior, catalogs and translation to and from
the provider protocol, not Agent definitions or cross-provider preferences.
For native activity the backend determines what is safe to display and its
frontend interprets that projection; Chat needn't parse OpenAI fields. A
missing rich presenter leaves safe compact activity available. An opaque item
can stay opaque: display text is not replay input, and encrypted or private
reasoning is not display material. See [safe presentation](../../plugins/openai/packages/frontend/README.md#safe-presentation-boundary).

Two possible plugins answer different questions. **Context Monitoring /
Compaction** could combine effective context and model-window metadata, show
Session status and offer an explicit compaction action, invoking a model if
summarization needs one. Retained compaction material would inform later
inference without rewriting visible history. **Accounting / Usage / Quota**
could aggregate measured invocation
usage into turn, Session or Task summaries, estimate cost where pricing is
known, and query a provider for live account allowance and reset times. Token
history alone doesn't establish price or remaining subscription allowance.
An unavailable accounting plugin or failed observation should not fail the
inference it measures.

## Tools, progress and Console content

[Filesystem Tools](../../plugins/filesystem_tools/README.md) should own the
model's file operations, effect descriptions and read-only detail views; the
Environment supplies authorized file access. [Search Tools](../../plugins/search_tools/README.md)
owns the model-facing scope and result presentation. The selected Environment
performs matching and enforces search limits. Failure to read the requested
scope is not a successful empty search or permission to search the root.
A future navigation view could ask to display a hit in Source; neither the
search nor the editor needs the other's implementation. Neither tool family
should fall back to unrelated host files. Tools describe effects, contributors
such as [Conservative Tool Policy](../../plugins/conservative_tool_policy/README.md)
assess them, and the [host authorizes each invocation](../architecture/execution-model/tools-and-authorization.md).

[Command Tools](../../plugins/command_tools/README.md) is the model's
general-purpose escape hatch. It describes the request and its uncertain
effects; the Environment runs the process. Process exit, capture of output and
delivery of a bounded tool result answer different questions. Chat places the
compact account of the invocation; the tool can supply richer Inspection and
a [Command Output tab](../../plugins/command_tools/output-presentation.md)
for the original Session, Run and invocation. Compact and rich presentations
serve different tasks, not just different sizes. The common Inspection host
owns card selection, order and lifetime; a failed detail view neither erases
evidence nor substitutes for an approval control. See [agent tooling](agent-tooling.md#when-to-promote-an-operation)
for when a dedicated model tool earns its place.

**Two resources, one Console.** [Terminal](../../plugins/terminal/README.md)
contributes interactive shells in the presented Session's Environment. A
Session sharing that Environment can revisit the shell. Command Output is
independent read-only content owned by Command Tools, not by Terminal or the
Environment: reading the transcript later doesn't need the original process
provider. Closing its tab doesn't stop a process or delete the transcript.
The [shared Console](../architecture/plugin-system/presentation.md#shared-console)
owns tabs, selection, confirmation and cleanup; contributors supply eligibility
and resource policy. Sharing a renderer is no reason for output to inherit
shell input or shell-close semantics. See [activity and Console](../product/development-workflow/activity-and-console.md)
for the intended path from compact summary to Inspection to expanded output.

**TODO / Progress** could own structured Session work items and model tools
to update them. A status view and Task Browser summary would be two consumers
of the same list: no browser is needed to mark an item complete, and doing so
doesn't move the durable Task to a new workflow category. Other Sessions in the
Task have their own lists. **Plan** would instead own substantive, durable,
model-editable Session content with editing tools, Commands and a Main Content
view. Neither a progress indicator nor a core Task identity is a substitute
for that document.

## Review, feedback and source editing

[Diff Viewer](../../plugins/diff_viewer/README.md) owns the review workflow,
not a core Review entity. One file in a Diff can be inspected, approved,
commented on or opened for editing. Those are independent relationships:

- **Inspect or approve.** Diff defines separate public contracts for change
  snapshots (`ChangeSetSource`) and approval of a displayed selection
  (`ReviewApprovalHandler`). Stock Git supplies the comparisons and retained
  Task baseline; approval stages a change and unapproval unstages it. The
  authoritative state is Git's index, not a working-file edit or a flag in
  Diff. Git can do this in another compatible Environment. Git remains useful
  without Diff; Diff could inspect a compatible non-Git change source. No approval
  handler means inspection without mutation; no inspection source means
  unavailable, not clean. See [inspection and approval ownership](../architecture/contracts-and-capabilities/capability-consumption.md#inspect-changes-and-approve-a-displayed-selection).
- **Comment and send.** Diff owns pending anchored comments and the durable
  outgoing review. A compatible strategy such as Chat owns the accepted
  occurrence; core schedules execution separately. An acceptance receipt is
  neither a staging change nor proof the model ran. With no compatible target,
  feedback submission is unavailable, not an instruction to activate Chat.
  See [Session feedback](../architecture/execution-model/feedback.md) for the
  accepted boundary and [durable review handoff](../../plugins/diff_viewer/README.md#durable-review-handoff)
  for the stock behavior.
- **Display or edit.** A [source-display request](../architecture/plugin-system/main-content.md#main-content-source-display)
  asks a provider to reveal a file, not to lend Diff a buffer. Stock
  [Source Editor](../../plugins/source_editor/README.md) can focus an existing
  document; the Environment and normalized path identify it within the window,
  not the Session view. Navigating away needn't destroy dirty text. Manual
  edits reach the Environment through explicit Save today; future autosave,
  external-change handling and split views belong with document/editor policy.
  An external editor could implement display by launching or focusing a file.
  Without a display provider, Diff still works. A future reveal-at-range
  request need not make one editor intrinsic to review or search.

This division also leaves room for richer review without coupling the tools:
a user could request changes via feedback, edit manually, then commit through
a configurable Git Command. No viewer needs to own Git's comparison state or
invent a second commit workflow. See [review and Source UX](../product/development-workflow/review-and-source.md),
including [documents versus editor views](../product/development-workflow/review-and-source.md#documents-and-editor-views).
