# ADELE development workflow

Role: Intended user experience for the stock software-development composition.

ADELE is an **Agent Development Environment**. The workbench starts with a Task
and a Session, not an editor and a tree of files. The user directs an agent,
understands its activity, reviews changes, and inspects or edits source when
that is the quickest way forward. The interface should make that loop easy
without making the user arrange an IDE before work can begin.

## Choose a workflow

| When designing… | Start here |
| --- | --- |
| Project entry, Task categories, Session selection, pane layout or what a window remembers | [Workbench and navigation](workbench-and-navigation.md) |
| Refining a Draft Request or moving from Requirements to Plan or Code | [Chat and agent workflow](chat-and-agent-workflow.md#draft-request) |
| Choosing an Agent/model or estimating what will fit in the next invocation | [Agent and model controls](chat-and-agent-workflow.md#agent-and-model-controls) and [context, usage and cost](chat-and-agent-workflow.md#context-usage-and-cost) |
| How much activity to show, Progress versus Plan, inspecting an operation, or Console content | [Activity and Console](activity-and-console.md) |
| Reviewing a change, giving anchored feedback, opening Source, editing or handling conflicts | [Review and source](review-and-source.md) |

These are product intentions, not a tour of everything available today. For the
running desktop, use the [application map](../../../app/README.md); for the
likely division among replaceable plugins, use [stock plugin topology](../../direction/stock-plugin-topology.md).

## One workbench, two moments

A newly created stock Chat Session should feel deliberately simple:

```text
┌───────────────────────────────────────────────────────────────────────┐
│ ADELE   Project > Task > New Session           Environment      ? ⚙ │
├─────────────────────────────────────────────────────────┬─────────────┤
│                                                         │             │
│                         Chat                            │             │
│                                                         │             │
│                                                         │             │
└─────────────────────────────────────────────────────────┴─────────────┘
```

Later, the user may want the conversation alongside the changes, two relevant
source files, a Plan or report, and the output of a command they chose to inspect:

```text
┌───────────────────────────────────────────────────────────────────────┐
│ ADELE   Project > Task > Session              Environment      ?  ⚙ │
├───────────────────────────────────────────────────────────────────────┤
│ optional │                                                           │
│ left aux │ Chat │ Diff │ Source 1 │ Source 2 │ ... │ Artifact │Right│
│          │                                                           │
├──────────┴─────────────────────────────────────────────────────┴──────┤
│ Shell │ Server │ inspected command output │ other console views      │
└───────────────────────────────────────────────────────────────────────┘
```

The title identifies the Project, Task, Session and Environment. Below it,
contextual navigation appears on the left, substantial work in the center,
Session status and Inspection on the right, and a shared Console below.
Those positions are stock choices, not plugin interfaces.

The second picture is not a checklist for the first. Agent work should not
open a log on every command, rearrange panes on every edit, or force the user
to watch a Run. Show a summary where the user is working; offer a richer view
when they ask. Closing a view normally leaves its subject intact. Deliberately
closing a live shell, unlike hiding its presentation, can end the resource.

The [initial request mockup](initial-prompt.png) illustrates a composition, not universal
API names, core objects or required plugins. For example, `Artifact` labels a
place to read rich content; the Plan or report has its own owner. A different
strategy need not render Chat at all. [Presentation architecture](../../architecture/plugin-system/presentation.md)
defines roles independent of their physical position; the [product model](../../architecture/product-model.md)
defines the underlying identities independent of the mockups.

Prioritize the loop that lets a developer use ADELE to improve ADELE. Direct
navigation, review and explicit intervention matter more than reproducing the
permanent chrome of a general IDE. Which refinements earn their space should
be tested in real development, not settled by how many panels a mockup shows.
