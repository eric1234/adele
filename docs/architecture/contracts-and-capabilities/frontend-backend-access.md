# Owning-backend access and frontend operations

Role: Accepted architecture for direct calls to a prepared frontend's owning backend and for grants confined to one frontend operation.

## Own-backend frontend requests

**Bind the installation, not the plugin ID.** The host captures the exact prepared
installation's ready backend generation and configuration route. Generated unary
and server-streaming clients can call only [descriptor-allowlisted services](../plugin-layout.md#prepared-frontend-descriptors).
No Capability resolution, caller-selected route, same-ID substitution or native
fallback. An allowlist restricts services, not method effects or payload identities:
the service must validate its requests. The route grants no host services,
execution, Environment or approval authority.

Check the owner and presentation or finite operation before dispatch and at unary
settlement. Streams admit on listen, validate each delivery and propagate pause,
resume and cancellation. Loss of the backend or enclosing grant cancels even idle
or paused observations and fences queued callbacks. Safe interpreted settlement
preserves successful values and withholds native diagnostics on failure. Malformed items, error/done delivery
and cancellation affect the observation, not the producer's outcome. See the
[owning channel](../../../packages/plugin_runtime/lib/src/owning_backend_channel.dart)
and [interpreted settlement and stream tests](../../../app/test/owning_backend_stream_bridge_test.dart).

**[Main Content panes](../plugin-system/main-content.md#pane-services).** By
default no strategy is required. `owningBackend` affinity uses the strategy's
advertised configuration instead of the default route: prove the actual strategy
registration originated on this connection and matches any pinned controller
binding. Missing required ownership or incompatible affinity fails the pane.
Optional access captures even absence; a usable pane cannot upgrade that grant
later. See the [service binder](../../../app/lib/frontend/prepared_session_services.dart)
and [optional-route tests](../../../app/test/prepared_session_services_test.dart).

**[Inspection](../plugin-system/presentation.md#session-content-inspection).** Rich
tool activity and Session-content cards may read from the **renderer's** installation,
independently of the requester. Capture the route or its absence without resolving
or materializing a strategy. The fact bridge has no channel; Session and occurrence
IDs (including Run/tool IDs for activity) select data, not authority. Compact
activity gets no channel; unavailable reads do not erase facts. Allowlist a
retrieval-only contract: Chat's [feedback reader](../../../plugins/chat_strategy/packages/backend/lib/src/feedback_inspection.dart)
validates the persisted relationship without exposing mutable `chat.session`
(itself an internal service, not a Capability) or acceptance. Failed retrieval
is not evidence that acceptance never occurred.

**[Read-only Console content](../plugin-system/presentation.md#shared-console).**
Capture the owning route or its absence at content admission. A hidden resident
may keep allowlisted subscriptions; deselection revokes only its interaction
epoch. Queued gestures and async completions must match their initiating epoch.
Eviction, working-set departure, content removal, host close or owner retirement
ends resident access. Reselection revives neither the epoch nor a retired grant.
See the [Console binder](../../../app/lib/frontend/prepared_console_host.dart).

## Strategy-compatible Session input

For feedback, bind a semantic target to the canonical Session and its exact,
explicitly opted-in strategy registration. A matching service elsewhere is not
a target. The [remote adapter](../../../app/lib/core/remote_orchestration_host.dart)
validates its captured implementation route, configuration and generation through
settlement. The consumer gets no backend channel or invocation token. Acceptance
uses generation-scoped storage, not Run authority. Lost acknowledgement can hide
a committed acceptance; failed lookup is not absence. See [settlement tests](../../../app/test/core/session_feedback_host_test.dart)
and [Session feedback acceptance](../execution-model.md#session-feedback-acceptance)
for reconciliation and separate Run scheduling.

## Saved credential presentation access

A saved managed slot may name one `settingsCredentialPresentation`. Bind the
Settings owner's live saved record, exact installed type and slot, frontend
registration and mount, and the owning backend's **default** configuration route.
The entrypoint gets the saved ID and only the scoped owning bridge: no draft
editing or protected storage. Dedicate one service to this slot; do not reuse it
for another presented slot or record apply. [Backend managed-slot authority](credential-access.md)
(`managesCredentialSlots`) grants no frontend access.

Even a direct low-level call must match an allowlisted method **and** its
unary/stream kind. On the bounded immutable request the `record` selector must
contain just `recordId` equal to the captured ID: no missing or additional keys
or sibling ID. The typed service fixes collection, type and slot and validates
all other arguments; the desktop need not interpret authentication intent.

Admission (on listen for streams) needs the original saved baseline, mount, live
frontend registration and backend generation. Losing the baseline blocks new
calls, cancels read-only streams and fences late reads. An admission query grants
nothing. Only **one already-admitted invocation** from the descriptor's bounded
mutating subset may still settle on that mount. This does not admit a second
call. Mount, registration or backend retirement fences even that result and
withdraws subscriptions, without proving submitted work stopped.
For example, [OpenAI's declaration](../../../tools/stock_frontend_descriptors.dart)
permits this exception for unary `change` and streaming `authorize`, not `readStatus`.
See the [scoped presentation](../../../app/lib/frontend/prepared_settings_credential_presentation.dart),
[selector and retirement tests](../../../app/test/prepared_credential_presentation_test.dart)
and [Settings' baseline ownership](../profiles-and-configuration.md#record-credential-management).

## Frontend behavioral operations

A frontend behavioral operation is not a backend Capability. A context-free
prepared Command runs a fresh, no-argument operation with **no bridges** and
must complete with void/null. It has no backend, Session, native
callbacks or retained view; the [Project selector's picker](../plugin-system/presentation.md#project-selector-ownership)
is a different grant. The frontend generation can end admitted work. [Commands
and input](../plugin-system/commands.md#resolution-and-admission) owns Command
identity, uniqueness and synchronous admission, not the operation's services.

### Prepared Session Commands

`sessionCommand` takes one positional string: the selected canonical Session ID
captured synchronously at admission. Only declared `backendServices` bind its
installation's default backend route. No strategy is needed; an empty list needs
no backend. Readiness is local; only an invocation tests service health. Neither ID
nor allowlist grants a live Session, storage, files, processes, dialogs,
execution or approvals.

Navigation and registration-only retirement do **not** revoke admitted work.
Returning ends all bridges, including access for unawaited Futures or streams.
Window shutdown or frontend/captured-backend retirement revokes them and ends
the native wait; no retry or migration. See the [Session Command host](../../../app/lib/frontend/prepared_session_command.dart)
and [admission and retirement tests](../../../app/test/prepared_session_command_test.dart).

Only this form may opt into bounded `clipboardWrite` and `feedback`, independently
and off by default. Clipboard is write-only:
check the operation and any captured backend before submission and after OS
acknowledgement. Return true on acknowledgement, false on platform failure;
invalid/retired access throws but cannot recall a submitted write. Feedback is
selectable, nonmodal text, not a callback or continuing UI grant. Neither text
nor platform diagnostics are logged by the bridge. See the [Command
bridge](../../../app/lib/frontend/command_bridge.dart) and [acknowledgement tests](../../../app/test/command_bridge_test.dart).

### Delegated Commands

A [delegating Command](../plugin-system/commands.md#delegating-to-a-presentation-action)
adds no operation or bridge. It uses its exact sibling's existing admission:
the Console creation action's Terminal bridge, the Main Content input action's
attachment context, or the [visibility setter](../plugin-system/main-content.md#remembered-visibility).
Opening input does not grant file access; a later submission requires separate
finite-operation admission.

### Finite file operations

For each explicit opted-in Open or Save, capture the canonical Session's
Environment association **before awaiting**. No file grant for initializers,
views, input context alone or operations lacking permission or a captured Session.
Neither copied arguments nor Task primary select the Environment. Each capture
makes at most one lazy materialization attempt, remembers failure as well as
success, and checks the exact binding before use. An already valid materialization
can be reused. Navigation cannot retarget it. Only a fresh operation can resolve
again after failure or replacement.

Read complete existing text or conditionally replace it with the plugin's opaque
expected revision unchanged. No model-tool execution, direct I/O, rebase or retry.
An admitted read or write can return its acknowledgement after bridge revocation;
it cannot regain access to a departed view. Declared failures stay structured;
unknown failure or missing acknowledgement proves neither rollback nor local-buffer retention.
See the [file capture](../../../app/lib/frontend/environment_text_files.dart)
and [revision, failure and revocation tests](../../../app/test/environment_access_bridge_test.dart).

### Remote Commands

A context-free backend Command is a ready extension exposure, not a frontend
operation. Its [adapter](../../../app/lib/core/remote_command_host.dart) sends a
generated unary call on the captured backend, configuration and service; an
opaque route selects the implementation *within* that service. No availability
RPC, invocation token or host-service grant; existing infrastructure access is
unchanged. Registration retirement does not cancel or invalidate admitted success.
Transport termination can still fail it. See the [retirement tests](../../../app/test/core/remote_command_integration_test.dart).
