# UI and presentation

Role: Accepted architecture for composing plugin UI and for limiting what a view can do.

A UI extension names a role, not a physical slot. The host owns the shell; a
plugin can place further semantic locations inside its own view. Rendering a
control does not confer ownership of the operation, and observing execution
does not confer approval authority. Composition and failure rules differ by
role: a missing browser is unavailable, an empty pane group is valid, and a
failed rich activity view does not erase the evidence it would have displayed.
See [ADR 0030](../../adr/0030-recursive-typed-plugin-extension-model.md#decision)
for that distinction, [Main Content](main-content.md) for pane groups and
[Commands](commands.md) for operations shared across input surfaces.

## Window Session context

**One window publishes one selection.** `WindowSessionContext` is a pure-Dart,
read-only snapshot and detachable observation interface, independent of any UI
registration. Its publisher belongs to desktop composition, not a plugin, the
product store or `AdeleRuntime`. Separate windows have separate contexts; a
headless runtime has no implicitly selected Session.

The snapshot starts at null, revision zero. After canonical validation, selecting
a different Session object advances the revision; accepted departure to the
browser publishes null. Returning to the same Session starts a new epoch, but
selecting the unchanged object does nothing. A revision is neither a product
version nor a Run or backend generation. No product graph, Environment provider
state or view grants are copied into the context. Registry changes, Run progress
and local tab, pane or card activity do not change selection.

Read the current snapshot on arrival; observers get subsequent committed changes
synchronously in revision order, not a replay. A listener failure is reported to
its registration Zone without undoing publication or skipping healthy observers.
Reentrant publication is rejected. Window shutdown synchronously fences reads and
drops observers without inventing a navigation event. Earlier snapshots remain
immutable facts. A native consumer may capture one at admission; it gains no live
route to the next selection, storage, execution or Environment services. This is
not a notification transport to interpreted code or backends. See the [public
contract](../../../packages/core_extensions/lib/window_session_context.dart) and
[selection and observation tests](../../../app/test/core/window_session_context_test.dart).

## Project selector ownership

The host presents zero or more independent selectors in registration order, with
no priority or default. `ProjectSelectorContribution.selectProject` supplies a URI or
null (cancel); the required `projectProviderId` names the Project Capability
provider that prepares backing. The selector does not open storage or create
identity. A prepared frontend can register before its backend is ready, but it
cannot open a Project on the strength of that registration alone.

For **every prepared selector**, the host must prove that the captured provider
registration belongs to the ready backend of the very same `PreparedPluginInstallation`
as the frontend. Use registration ownership, not matching PluginId, ProviderId,
endpoint metadata or contribution value. Check the pair before picking, after
picking and after provider preparation, before accepting backing. No foreign
same-ID endpoint, replacement generation, default provider or volatile Project is
a fallback. Cancellation or failure leaves the presented Project unchanged.
The host validates backing and commits before publication; the published Project
is not pinned to either generation. Stock Local Directory separates the interpreted
picker (no Session/Environment authority) from the AOT provider (no database
handle); a headless caller can use the provider without the frontend.
See [ADR 0033](../../adr/0033-durable-project-storage-and-provider-backing.md#exact-operations-and-lifetime),
[Project opening](../product-model/project-storage.md#opening-and-publication) and
[selector ownership tests](../../../app/test/project_opening_test.dart).

## Session semantic locations

A strategy chooses **whether and where** to mount `execution-configuration` for
controls affecting subsequent execution; it is not a toolbar or composer slot.
With no mount there is no shell fallback. The first active mount owns the location
for this Session attachment; a duplicate stays empty for its mount lifetime.
At the mount, `sessionAccessoryContributions` compose by ascending `order`, then
lexical `ExtensionId`. An empty location takes no space. Each registration retains its
own presentation on rebuild and retires independently. Reentry creates fresh
access; an inert display during accepted exit does not retain interaction.

The host captures the enclosing canonical Session, not a pane-supplied selector.
Neither the placing pane nor the accessory inherits the other's services. An
accessory can be frontend-only; its declared backend services bind to its own
exact installation, configuration and generation, never a replacement. The
contributor owns configuration and persistence; there is no host selection store.
For example, Chat mounts independent Agent and Model Configuration controls. Not
mounting them does not disable an inference source, deny tools or change a Run
binding. Changing a Model Preset preference is not access to the Run preference
source. See the [accessory contract](../../../packages/ui/lib/session_accessory.dart)
and [mount ownership tests](../../../app/test/session_accessory_host_test.dart).

For a [declared record scope](../plugin-layout.md#prepared-frontend-descriptors),
the host captures the application Settings owner and checks definition identity
against this installation's prepared snapshot. A mounted accessory, even one
rendering an empty widget, can subscribe to [record invalidations](../profiles-and-configuration/persistence.md#record-invalidation).
The first listener starts observation and the last removal cancels it. There is
no initial event or replay. Matching changes coalesce after a frame for listeners
registered at the change and still registered at delivery. A failed listener
retires only its presentation.

The hint means only that saved definitions in scope may have changed. It carries
no data and grants no read. Obtain fresh state through a separately authorized
owning service if needed; backend [`currentRecords()`](../profiles-and-configuration/records.md#live-record-observations)
remains a finite request. Losing the Settings owner, Session attachment,
registration, generation or presentation fences even pending delivery. Accepted
exit can retain the frozen Session ID, never observation. No replacement owner
or later mount inherits a subscription.

## Native editor primitive

The application owns native editor implementations. A code-editor handle selects
one host-chosen text/undo owner for one presentation. It cannot acquire a new
editor after retirement or expose CodeForge types, a controller, filesystem
access or a backend keystroke service. Text and undo can outlive the widget;
retirement ends observation and access, not native work already admitted on that
owner. Focus, clipboard and composition are ordinary component behavior. A
notification revision is not a content or Environment revision; a deliberate
text snapshot is not a save or a promise to include uncommitted composition.
The [code editor bridge](../../../packages/ui/lib/code_editor_bridge.dart) defines
no file policy, diff, LSP or Main Content role.

The [rich-document primitive](../../../packages/ui/lib/rich_document_editor_bridge.dart)
instead owns an editor **within the exact pane presentation**. Remounting the
widget need not lose undo; retiring the presentation does. Unsupported Markdown
is preserved read-only. Pending composition or unrepresentable edits yield no safe
Markdown snapshot: disabling input, blur or unmount is not a commit. The plugin,
not the editor, decides how to persist a draft. See [desktop native bridges](../../../app/README.md#native-presentation-bridges)
for implementation limits, including the distinction between an interactive
terminal surface and a [read-only output projection](#activity-inspection).

## Task Browser presentation

A single exact frontend contribution presents the browser for one Project. Zero,
ambiguous, retired or failed presentation is unavailable: no native Task form,
substitute browser or strategy/backend affinity. The host projects canonical
Project/Task/Environment/Session facts and mediates selection, Task establishment
and Session creation/opening. IDs are lookup data, not permission to cross Project
or Task boundaries. Selection and breadcrumbs are transient; the browser receives
no provider state, plugin Session content, database or execution authority.

**Create** requires an opaque choice capturing a unique *executable orchestration*
registration, not a UI contribution. Display the strategy's optional label or
its ID. Recheck Task membership, uniqueness and binding liveness before publishing;
never silently substitute a fresh choice. **Open** needs only a canonical Session
in the selected Task: strategy execution availability, retained execution status
and navigability are distinct. Browsing or opening a retained Session does not
materialize an Environment or start a Run. Retiring the browser revokes reads,
actions and subscriptions. An admitted Task establishment can still publish product
state; its completion cannot navigate a retired browser. See [window projection
and admission](../../../app/lib/frontend/window_task_browser_source.dart) and
[membership and retirement tests](../../../app/test/window_task_browser_source_test.dart).

## Shared Console

The window hosts one shared Console in the presented Session, not a selected
Terminal provider. Task Browser has no Console surface or creation actions.
`consoleContributions` add independent actions and content. The host owns tab
chrome, selection, reveal, confirmation and bounded cleanup; contributors own
their content's eligibility, metadata, presentation and release. None controls
another's tabs. Terminal uses the [Session's canonical Environment](../product-model/environment-lifecycle.md#interactive-terminal-resources),
not a Task-primary guess. Read-only command output is separate content, not a
Terminal child.

On committed Session entry the desktop reads only the Console visibility Boolean
from [Session presentation preferences](../../../app/lib/core/session_presentation_preferences.dart).
Missing means hidden, with no layout space. Each window keeps its live choice
until the next entry. Toggle, hide and explicit reveals persist changes before
altering the view or admitting work, rechecking the initiating context and owner
after synchronous observers. A failed read disables the Console for this entry;
a failed write leaves the live view unchanged and prevents dependent work.

Creation captures the exact owner, action and host-selected Session. An admitted
creation can finish across navigation only in its original scope, without stealing
the new selection. Access ends on settlement, owner retirement or host close;
late content is released, not published. Retirement removes that owner's content.
A [creation Command](commands.md#delegating-to-a-presentation-action) uses this
same admission and pending action, not another creation contract.

Distinguish three lifetimes:

- **Logical tab:** may retain metadata, lifecycle observation and bounded checkpoint
  state with no widget. Rich Inspection can open read-only content only against a
  declared target in the same installation/frontend generation and Session. A
  bounded, copied descriptor reaches the target's declared factory, not an evaluator
  or callback from the card. Its opaque key deduplicates only within that owner and
  Session; a repeat focuses rather than replacing data. The content can outlive
  the card and reconstruct a cold view with fresh access.
- **Resident view:** selected-only by default. Opt-in permits a lazily visited
  view to remain in one bounded working set for the current Session. The selected
  view counts; evict least-recently-selected hidden residents first. Eviction,
  observed loss of eligibility, content removal or retirement ends the affected
  resident. Hiding the Console, changing Session (including null), unmounting or
  closing the host ends the whole set. Retaining tabs does not keep executable
  views per Session.
- **Selected interaction:** each selection grants a fresh epoch. A hidden resident
  can retain its evaluator, bounded renderer and allowlisted reads/watch, not
  pointer, focus, keyboard, selection or copy. Reselecting never revives a stale
  gesture or asynchronous interaction callback. Resident callbacks still validate
  the exact resident and owner generation.

Close advice is synchronous and advisory, never an asynchronous veto. Absent or
failed advice requires host confirmation. Confirmed close, content-requested
removal, retirement and shutdown release resources without a mounted view. Forced
cleanup skips dialogs; failure or timeout reports a safe bounded warning, not that
execution stopped. See the [Console contracts](../../../packages/ui/lib/console.dart)
and [creation, residency and cleanup tests](../../../app/test/console_controller_test.dart).

## Session content Inspection

The window owns Inspection cards, not their evidence. A content target names a
canonical Session, bounded namespaced kind and opaque occurrence reference stable
within that Session and domain. It is not a payload, route or permission, and
requires no Run or model invocation. The content domain owns meaning and storage;
producer and presenter need not be the same plugin. Explicit opening prepends a
fresh card; collapse retains target and presentation, dismissal removes the view
without deleting content. The stack is not a second history store.

`sessionContentInspectionContributions` must resolve **one presenter for the
kind** before opening. Missing and ambiguous matches reject the open. Each card
captures that exact registration independently of its reference: no factory retry
on rebuild, no same-ID revival. Failed or retired rich UI can still display safe
identity. A fresh explicit open can bind a new presenter.

Only an actual mounted prepared pane declaring `canInspectSessionContent` may
open this way, on explicit user selection, not history hydration. The host checks
the native Session and exact attachment; copied IDs cannot select context. No
initializer, input action, finite operation, Command or `sessionExecution` grant
inherits this access. Opening neither mutates content, accepts feedback, executes
work nor materializes an Environment. Producer departure bars new opens without
tying the card to that evaluator. Session departure, dismissal or exact presenter
retirement revokes card access synchronously before widget cleanup. Late factories
and reads cannot publish into a new card or Session.

Prepared presenters receive frozen references. Optional retrieval captures the
**renderer's** exact owning backend route once per card, including absence, not a
producer-selected backend. Service allowlisting is not method-level read-only
enforcement: the retrieval contract itself must expose no mutations. For example,
Chat's `chat.feedbackInspection` reads accepted feedback; the occurrence remains
Chat data, not a synthetic Run event or a core Review identity. See the [resolver
and context](../../../packages/ui/lib/session_content_inspection.dart) and [card
lifetime tests](../../../app/test/session_content_inspection_test.dart).

## Activity Inspection

Activity targets name a Run and model invocation; a tool occurrence is identified
by Session, Run and tool invocation, not a tool alias or provider call ID. Live
and historical occurrences use the same factual identity, not a handle for
execution. Core supplies public evidence; plugins interpret their own data and
own any fuller history. The [model-native bridge](../../../app/lib/frontend/model_native_activity_bridge.dart)
exposes a frozen presentation snapshot, not the provider's native envelope.
Compact and rich roles each require one exact match by tool ID or safe model-native presentation
kind. Missing, ambiguous or failed rich UI is unavailable, while compact UI can
retain bounded facts. Neither creates a transcript or grants strategy, tool or
approval access.

Rich tool Inspection may use allowlisted reads on its own exact backend and a
separately declared Console target; compact presentation gets neither. Missing
backend observation does not erase the occurrence. A [read-only terminal
projection](../../../packages/ui/lib/terminal_projection_bridge.dart) gives each view
an independent bounded parser, buffer and viewport. Feed/reset and programmatic
reconstruction require no selected interaction; user scrolling, selection, copy
and asynchronous gesture completion do. Neither path permits shell input, paste,
replies, resize, signals or backend access. Hiding or closing a projection does
not cancel capture. See [activity presentation contracts](../../../packages/ui/README.md#activity-presentation).

## Session presentation settlement

Before actual Session departure, the window blocks input but keeps settlement
services and the old observable selection live. Each exact pane presentation can
register **one** asynchronous prepare-to-deactivate hook. Consult affected hooks,
not just the focused pane; no hook means nothing to flush. A new pane's hook
cannot stand in for one captured earlier or be treated as already settled.
Refusal or failure publishes no selection change and leaves live panes usable
for retry. A pending save or message acceptance may need to settle, not the Run.

On acceptance, revoke departing pane access and actions **before** committing the
window selection. Synchronous observers update Console and clear Session-local
Inspection before navigation returns. Main Content keeps its own attachment grant;
the context does not transport tabs, cards, hooks or panes. Reentry gets fresh
view handles over any still-retained owner, never an old action or replacement
backend for retained work. Core-owned preparation, Run advancement, approval waits
and terminal persistence may continue without a view. This [pane hook](../../../packages/ui/lib/session_presentation_lifecycle_bridge.dart)
is not a general plugin shutdown protocol: [reversible exit preflight](main-content.md#main-content-exit-preflight)
and [accepted application cleanup](../execution-model/lifecycle.md#accepted-application-exit)
answer different questions.
