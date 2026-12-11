# Workbench and navigation

Role: Intended stock UX for finding work, arranging it in a window and returning to it.

For the overall shell see the [two workbench mockups](README.md#one-workbench-two-moments).
For a specific design question, go to [Task Browser](#from-project-to-session),
[Environment identity](#show-where-work-happens), [Main Content](#arrange-the-work-not-the-session)
or [restoration](#return-to-work).

## From Project to Session

A Project is the entry into a body of work, not another name for a directory.
In the stock experience, choose a directory with the native picker; a catalog
or cloud selector could serve the same purpose. After selection the user should
land in the Project-level Task Browser. This can be a dedicated screen: there
need not be a Session, Environment indicator or Main Content pane just to see
what work exists. See the [empty Project](empty-project.png) and [Task Browser](tasks.png) mockups.

```text
┌──────────────────────────────────────────────────────────────────────┐
│ ADELE   adele-core > Tasks                                      ? ⚙│
├───────────────┬───────────────────────────────────┬──────────────────┤
│ TASKS         │ Tasks                             │ TASK DETAILS     │
│               │                                   │                  │
│ All        12 │ + New Task        Search...       │ selected task    │
│ Active      5 │                                   │                  │
│ In Review   2 │ task rows...                      │ Sessions         │
│ Waiting     3 │                                   │ Usage            │
│ ...           │                                   │ Activity         │
│ Archive    47 │                                   │                  │
└───────────────┴───────────────────────────────────┴──────────────────┘
```

**Find a Task.** Categories such as Active, In Review and Waiting for QA
represent the user's workflow. They should be configurable and user-controlled.
`All` includes non-archived Tasks; Archive is a separate view, not another
category (a team might use Done before archiving). Keep rows light: title,
short description, Session count, recent activity and category where useful.
Make the accumulated list searchable; last activity is a useful initial sort,
without saved filters or pinning. Optional contributors can add warnings, SCM
status or usage without turning the list into a dashboard. For example, show
aggregate cost across Sessions in details, with provider/model breakdown on demand.

**Attention is not category.** A Task in review can have one Session working
and another waiting for the user. Show both signals without changing its
category or implying that a completed Run completes the Task.

**Choose a Session.** Selecting a Task shows its details and top-level
Sessions. Clicking one enters it; no second Session selector or ambiguous
Resume action. Use meaningful names like `Validate error propagation` rather
than `Session 2`; the stock strategy could suggest one from the initial request
and allow renaming. Opening retained work does not mean executing it. Show
unavailable strategy support without blocking the rest of the workspace.
Delegated child Sessions would be inspected primarily from the parent rather
than mixed into this list. [Child Sessions](../../architecture/product-model.md#child-sessions)
are accepted but their lifecycle is not implemented.

**Create work.** Give **New Task** a prominent place. The [creation mockup](new-task.png)
asks about the work (name and desired category), not how to create a Git
worktree. If a provider choice is useful, expose it without a Git- or
Docker-specific creation form. The [Environment lifecycle](../../architecture/product-model/environment-lifecycle.md#task-establishment)
owns establishment and publication. Task history should remain meaningful even
if a provider can later release an expensive resource.

**New Session** belongs in Task details and could also be a shortcut from
active work. A normal Chat path should lead into the Task's primary Environment
and focus the Draft Request, with configured defaults when available. Separate
Sessions can pursue different questions without duplicating the checkout. Use
*Session* as the product term; a Session's strategy does not change in place.
The [current browser](../../../plugins/task_browser/README.md) has title search,
a title-only creation form, and choices based on executable strategies, not
their frontends. The categories, contributed summaries and suggested names
above describe the intended richer browser, not prerequisites for opening it.
See [presentation and admission](../../architecture/plugin-system/presentation.md#task-browser-presentation)
for the distinction between creating a Session and opening an existing one.

## Show where work happens

```text
ADELE   adele-core > SPHY-4934 > Investigate resolver failure

                                      env: sphy-4934       ?   ⚙
```

The title bar identifies ADELE, the work, Help and Settings. There is no need
for a social profile or avatar. The breadcrumb doubles as navigation: select
the Project to see the browser with no Task selected; select the Task to see
its details and Sessions. The browser and breadcrumb ask the window to
navigate; neither owns the current selection.

The Environment identifies **where this Session works**. Clicking might inspect
it; do not style it as a routine switcher. Navigating between Sessions in the
same Environment leaves that identity alone. Following work into an alternate
Environment should make the exception clear, e.g. `◇ Isolated · sphy-4934-debug`.
In particular, a future child can share its parent's Environment or use another
in the same Task. The label should reflect the actual association, not guess
from the Task name.

For stock Git, one name for the Environment, worktree and branch is convenient;
users should not have to manage three names just to start work. Matching names
are a convention, not an invariant: report divergence rather than pretending
it cannot happen. Nor does a separate checkout isolate ports, credentials or
databases. See the [product model](../../architecture/product-model.md#environment)
and [current Git placement and restoration](../../../plugins/git/README.md#git-worktree-environment).

## Navigate without a permanent rail

Reserve the optional left surface for one contextual view at a time. A command
might open search results, an outline, references, call hierarchy, changed
files or failed tests there. It should be closable and normally absent. The
default workflow has better entrypoints than permanently reserving four icons:

| Need | Preferred interaction |
| --- | --- |
| Other Tasks or Sessions | Use the breadcrumb. |
| A known source file | Invoke Quick Open (`Ctrl/Cmd+P` in the design), type `reso`, choose `lib/core/resolver.dart`. An Explorer is a possible plugin, not required chrome. |
| A project-wide search | Invoke search (`Ctrl/Cmd+Shift+F` in the design) and navigate its results. Agent searches stay summarized in Chat unless inspected. |
| SCM | Go directly to changes, approval, Task comparison or a commit Command. A generic graph, rebase or stash UI is a different job; plugins can provide it. |

Links from agent output and the Command Palette should also reach the relevant
work directly. These shortcuts describe desired interactions, not a keymap for
the current desktop.

## Arrange the work, not the Session

```text
[ Chat ] [ Diff ] [ Source 1 | Source 2 | Source 3 ] [ Artifact ]
```

Read the stock row left to right: one Chat for its strategy, one Diff, as many
contiguous Source editors as the user wants visible, and one presentation of
rich content. Not every group is present. The `Artifact` position might show a
Plan, report or structured search result. Opening another replaces the view;
whether its predecessor persists or can be reopened depends on the owner of
that content. There is no core Artifact identity, permanently pinned dashboard
or collection of generic Artifact viewers.

Keep the initial arrangement one-dimensional. Stock defaults order the groups;
each contributor orders its own panes without interleaving another's. There
are no arbitrary top-level rearrangements or recursive splits. Other plugin compositions
can yield other groups and orders, and a valid Session can have no panes. See
[grouped Main Content](../../architecture/plugin-system/main-content.md) for the
accepted composition, not a fixed set of layout slots.

Divide available width among **panes**, not groups: two Source editors get a
share each, just like Chat. Below a practical minimum, scroll horizontally and
leave title, status, Inspection and Console in place; never auto-hide panes to
make room. Focusing an offscreen pane should scroll it into view, not navigate
to a different Session. Draggable boundaries should redistribute width down to
those minima. A future Focus Current View command could temporarily maximize
a pane, then restore exactly the user's arrangement. General hide/show, manual
resizing, maximize and docking are not implied by today's [grouped host](../../../app/README.md#grouped-main-content).
There **is** a [Diff toggle](../../../plugins/diff_viewer/README.md#presentation):
Diff starts hidden and remembers its own visibility for the Session.

## Return to work

Different windows may present different Projects or independently arrange the
same Session. The conversation, draft, pending review feedback and Plan are
not layouts. A window's pane widths and visibility, focused editor and cursor,
Diff position, open cards, selected Console view and current report describe
how the user is looking at the work. Changing them should not move another
window's panes. Conversely, hiding a view should not discard the draft, delete
the work, or stop an independent execution. [Activity and Console](activity-and-console.md)
distinguishes a live Environment shell from a read-only view of command output.

A future window could start from remembered arrangement without forcing other
live windows to follow it. Restoring a view is not restoring a process, a Run
or execution authority. Today's remembered Diff visibility is an example of
**one preference**, not restoration of a whole workbench. The accepted boundary
is [remembered presentation state](../../architecture/profiles-and-configuration/presentation-state.md);
for current selection and departure see [desktop window context](../../../app/README.md#window-session-context).
