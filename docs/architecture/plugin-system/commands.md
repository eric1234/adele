# Commands and input

Role: Accepted architecture for invoking a semantic user operation from different input surfaces.

A menu, button, keyboard shortcut and the application Command Palette can invoke
the same Command. Core owns registration, resolution and admission through the
existing `ExtensionRegistry`; the surface owns presentation, not a second operation
contract. A Command is neither a model tool that runs an external program nor a
pane or Console action that happens to have a label.

## Resolution and admission

`CommandId` identifies the operation; `ExtensionId` names a registration. Zero
Commands is valid. Distinct IDs coexist, but two live claims to one Command ID
are ambiguous even if one is hidden. Discovery omits duplicates without testing
availability; explicit resolution distinguishes missing from ambiguous. A resolved
Command captures one registration, not a recipe for looking it up again.

Availability is cheap, synchronous and side-effect free: **hidden** means
irrelevant, **disabled** means relevant but not invokable, **enabled** permits an
admission attempt. Evaluation errors fail closed. Consumers refresh on registry
changes and may observe a contribution's broadcast `availabilityChanges`. That
signal asks for reevaluation; it carries no state, changes no membership and grants
no authority. At invocation, `ResolvedCommand.invoke` checks liveness and unique
resolution to the same binding on both sides of availability evaluation. Retirement
or ID reuse cannot revive it. After admission, the Command domain neither cancels
nor rechecks completion. The operation's owner defines settlement; the consumer
contains failures rather than displaying arbitrary exception text.

See the [resolver and invoke contract](../../../packages/core_extensions/lib/commands.dart)
and [conflict, invalidation and retirement tests](../../../packages/core_extensions/test/commands_test.dart).

## What a Command captures

No presentation contribution is required. An in-process Command may receive a
separate read-only [window Session context](presentation.md#window-session-context);
it captures what it needs *before* asynchronous work, not after navigation.
There is no general Command context or argument channel.

- **Context-free backend:** advertise the Command when ready or omit it for this
  generation. Availability checks local liveness, not product context, an RPC or
  a polled cache. Invocation uses the captured backend and configuration route,
  with no host-service grant, replacement, retry or post-completion registration
  check. Backend termination can still fail the request. See [remote Commands](../contracts-and-capabilities/frontend-backend-access.md#remote-commands).
- **Context-free prepared frontend:** declare a behavioral extension. Availability
  likewise checks liveness without executing plugin code. Each invocation runs the
  exact generation's no-argument operation in a fresh evaluator and accepts only
  void/null completion. It receives no native bridges, owning backend or Session
  state. Plugin or bridge failure fails the call; generation retirement can end
  admitted work.
- **Prepared `sessionCommand`:** hidden without a selected canonical Session;
  disabled if its declared backend is unavailable or this registration already
  has a pending operation. Selection and readiness changes invalidate availability
  locally. Neither a strategy pane nor an executable strategy is required; an
  empty service allowlist needs no backend. Admission captures the Session ID as
  one positional string and, if requested, allowlisted services on the backend of
  the *same prepared installation*. Bounded clipboard write and nonmodal feedback
  require separate opt-ins. The ID is data, not permission. This guard does not
  replace the service's own cross-client admission policy.

Navigation does not revoke an admitted Session Command; its next invocation can
capture a different Session. Closing the registration stops new calls, not the
pending one. Window shutdown or retirement of the frontend or captured backend
revokes operation bridges and ends the native wait, even for an idle or paused
stream. Returning ends access; there is no detached subscription or retry on a
replacement. See [prepared Session Commands](../contracts-and-capabilities/frontend-backend-access.md#prepared-session-commands)
and [Session Command lifetime tests](../../../app/test/prepared_session_command_test.dart).

## Delegating to a presentation action

Only an explicit descriptor exposes a sibling action or remembered pane in the
same frontend component. Activation binds the exact target. Its retirement,
including raw registration closure, retires dependent Commands; retiring just the
Command leaves the surface usable. Replacement requires a fresh binding. These
adapters grant no native services and never turn a local action ID into a global one.

- **Console creation** uses the sibling action's label. Hidden without canonical
  Session context or a live target; disabled without the Session's Environment
  authority, when Console visibility is unavailable or while that exact owner/action
  is pending. A hidden Console is still eligible. *New Terminal* reveals it and
  invokes the same action as the `+` menu. Admission rechecks the original
  Session and owner after the preference write.
  [Console](presentation.md#shared-console) owns creation, resources and safe warnings.
- **Main Content input** uses the sibling action's label and the same single
  window-local input route as its button. Hidden without a current Session host
  or live target; disabled for a missing, pending or failed attachment, blocked
  interaction or occupied route. Admission rechecks the action and ends on
  opening, not on user submission. Factory failure stays local; departure or
  action retirement dismisses the captured input. Stock *Open Source* takes no
  path and reads no file: only submitting the form invokes Source's finite
  `display` operation, with errors in that form.
- **Main Content visibility** supplies its own static label and toggles the
  [remembered singleton's live attachment](main-content.md#remembered-visibility),
  not a stored Boolean. A hidden (zero-pane) attachment is eligible. No current
  Session host or live target means hidden; attachment initialization or failure, pending
  settlement or blocked interaction means disabled. Availability reads no storage
  and runs no plugin code. Retiring the Command during hide preparation prevents
  its commit, not use of the contribution's separately captured setter.

## Keyboard input

The fixed desktop *Show Command Palette* shortcut obeys shell-route focus and
modal ownership and uses the same live Command admission as the toolbar. It is
not a public keybinding registry. [ADR 0030](../../adr/0030-recursive-typed-plugin-extension-model.md#decision)
assigns binding resolution and overrides to ADELE; plugin suggestions, conflict
resolution and user/Profile/Project overrides are not implemented by this shortcut.
See [desktop palette hosting](../../../app/README.md#command-palette).
