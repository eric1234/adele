# Grouped Main Content

Role: Accepted architecture for composing independent pane groups in one presented Session.

**The window selects the canonical Session; contributions decide what to show.**
Each exact registration at `mainContentContributions` owns one group. The host
orders groups by ascending integer `order`, then lexical `ExtensionId`, and lays
out each complete group in the owner's local pane order. A plugin can supply
several groups; no plugin can interleave another's panes. Stock Chat uses an
ordinary registration, not a reserved position or an injected strategy renderer.
Missing strategy UI leaves other groups alone. Zero panes means an empty Session
workspace, not Task Browser or a native substitute.

## Attachment and pane ownership

Attachment grants access to **one registration and one canonical Session object**.
Only that group can open, retitle, reorder, reveal or remove its panes. Pane IDs
are local: reusing one does not transfer callbacks or handles. Updating metadata
or order preserves presentation identity. Close chrome *asks* the owner to close;
removal releases just that pane. A failed group or pane does not retire healthy
siblings or change the Session. Focus, scrolling and layout are not navigation.
Departure, host shutdown or registration retirement ends access; reentry requires
a fresh attachment. None of these events closes an independently owned Run.
See the [public attachment contract](../../../packages/ui/lib/main_content.dart)
and [group composition tests](../../../app/test/main_content_controller_test.dart).

A dynamic prepared contribution initializes its group once per attachment in a
short-lived operation. It can read captured Session, strategy, Task and Environment
identities and open initial panes, but receives no execution, backend or file
services, even if its panes request them. The Environment ID comes from the
canonical Session association without provider resolution or materialization.
Input, pane and finite-operation contexts use that same identity source; copied
operation arguments cannot select authority. Each pane has its own presentation.
An action can open a fresh input form even when there are no panes. Declared
finite operations use fresh evaluators, not retained initializer callbacks; no
background evaluator keeps a departed collection alive.

With an explicit retention grant, the host can keep copied opaque records and
native editor owners in the window beyond an attachment. The plugin owns document
identity, ordering, deduplication, baseline and save/discard policy. The host owns
native resource lifetime and checks exact access. Retention saves no widgets,
evaluators, callbacks or attachment grants. A finite operation admitted before
navigation can finish against its captured owner; it cannot switch Environment
or focus the next workspace. Fresh access can project retained records, not revive
old views. Constructing an editor from text grants no filesystem access; explicit
user file operations have their own [finite-operation grant](../contracts-and-capabilities/frontend-backend-access.md#finite-file-operations).

## Remembered visibility

A prepared contribution may declare one `rememberedVisibility` pane **instead of
an initializer**. On attachment, the host reads the [Session preference](../profiles-and-configuration/presentation-state.md#session-presentation-preferences)
for the semantic Main Content `ExtensionId` and key `visible`. Absence uses the
declared default without writing it; a failed read leaves the attachment unavailable
for changes, not silently defaulted. While hidden there is no pane, evaluator or
pane grant. Only the Boolean survives durable Project reopen; a volatile Project
remembers it for its live lifetime. Neither restores a pane, selection or window.
Stock Diff is [hidden by default](../../../tools/stock_frontend_descriptors.dart).

Live visibility belongs to the attachment, not to every window reading that
preference. Setting the current state again is a no-op on an admissible attachment.
To hide, gate input to **only the target** and await its own deactivation hook,
not its neighbors'. Refusal, hook failure or storage failure leaves the pane
available for repair. Hide and navigation cannot prepare the same pane concurrently.
Revalidate the exact attachment, commit the change, then remove the pane or create
a fresh presentation with the ordinary pane grants. A factory failure stays local;
it does not undo the committed choice. The pane cannot mutate its collection. No
write rearranges another open window. A [visibility Command](commands.md#delegating-to-a-presentation-action)
can toggle this attachment but cannot commit a pending hide after it retires.
Departure or replacement invalidates the capture; reversible exit includes pending
preparation in its time budget, while accepted shutdown fences late publication.
See the [setter](../../../app/lib/frontend/remembered_main_content_visibility.dart)
and [remembered singleton tests](../../../app/test/prepared_main_content_host_test.dart).

## Pane services

Requesting services does not make a pane the Session's strategy. The host checks
the exact contribution and canonical Session, including any controller's captured
strategy binding. Owning-backend services require the same prepared installation;
`owningBackend` strategy affinity additionally requires proof that the *actual
strategy registration* came from that backend. Matching IDs or declaring affinity
is not proof. Missing required services or incompatible affinity fails that pane.
Optional services capture the exact backend and configuration route once, including
absence: the pane may remain usable without them, but cannot upgrade to a later
generation. Service health is tested by the operation, not promised by metadata.
Retirement prevents new calls and late presentation, not effects already admitted.
The [pane service binder](../../../app/lib/frontend/prepared_session_services.dart)
does not own execution. Plugins can place native Run status/approval controls;
core retains the controller, Run, policy composition and approval authority.

Cross-plugin Capabilities need no owning-backend affinity. Context-free access
grants no Environment authority. A mounted pane can separately declare contextual
unary reads from an associated or explicitly Environment-bound provider, or a
buffered-process Capability from an Environment-bound provider with that permission.
The pane invokes the selected Capability, not arbitrary processes. Each request
gets its own grant for the pane's captured Session. Handle release or retirement
revokes grants synchronously, without cancelling independently owned backend work.
Initializers, input forms and finite operations inherit no pane Capability bridge. See
[Environment-bound pane calls](../contracts-and-capabilities/capability-consumption.md#invoke-a-capability-for-the-panes-environment).

## Main Content source display

Displaying a file is a request to a provider, not an editor or file grant to the
requester. `canRequestSourceDisplay` admits only a mounted consumer pane;
`displaySourceFileOperation` designates a provider operation. Neither implies
the other. The host checks the consumer's native Session and canonical Environment
association **before resolution**; a prepared provider must have an approved live
attachment to that same Session. The consumer passes only the unchanged relative
path, never provider or context selectors. Its availability query reserves nothing.

The [public resolver](../../../packages/ui/lib/display_source_file.dart) supports
explicit selection; otherwise zero is unavailable and multiple providers ambiguous.
Invocation validates the exact resolved registration through completion. There is
no native fallback or retry; only a safe status crosses the interpreted bridge,
not provider data or diagnostics. Refresh and focus require the provider's original
attachment **and** still-live display registration. Losing either can prevent late
presentation without undoing admitted work on retained data. A new attachment can
display that data with fresh handles. See [consumer and provider retirement tests](../../../app/test/main_content_source_display_test.dart).

## Main Content exit preflight

[Session departure](presentation.md#session-presentation-settlement) settles the
departing views. **Window exit** also covers opted-in retained collections, even
from Task Browser, without mounting hidden views. The host gates new interaction
and finite operations, drains admitted work and asks participants for exit advice.
An exit operation receives no Session context or Environment grant. The plugin
owns discard policy and wording; the host supplies a two-choice dialog.

| Check outcome | What the host may do |
| --- | --- |
| Explicit `false` | Cancel exit. A refusal is not an incomplete check to bypass. |
| Slow, failed, malformed or unavailable advice | End the abandoned wait and revoke its bridges **before** offering **Keep Working** or **Exit Anyway**. Warn that unchecked data may be lost and unfinished effects are uncertain. Exit Anyway bypasses incomplete advice; it does not certify success. |
| All advice accepted, or explicit bypass | Still ask about active or uncertain work according to its canonical owners. No participant's acceptance permits early disposal while another can refuse. |

One soft threshold (normally five seconds) covers *cumulative nonhuman waiting*,
including the drain and all participants; it pauses during human confirmation.
It neither preempts synchronous code nor converts a timeout into consent. Exit
advice never reconciles panes. A late abandoned check cannot access records or
native resources, open another dialog, or affect a later attempt. Abandonment
does not retire the generation, undo effects or cancel ordinary admitted Save/Close
work. Keep the gate through recovery and the final active-work decision; defer
ordinary work's human confirmations rather than stacking dialogs. Cancelling exit
resumes those confirmations and restores interaction with the same owners, not
the abandoned check. A retry starts fresh. Only final acceptance starts the
**separate** [five-second total cleanup budget](../execution-model/lifecycle.md#accepted-application-exit);
plugins do not have an indefinite veto over it. See [window recovery and exit tests](../../../app/test/application_session_content_inspection_test.dart).
