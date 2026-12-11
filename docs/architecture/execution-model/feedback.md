# Session feedback acceptance

Role: Canonical architecture for accepting Session input separately from scheduling a Run.

A compatible strategy can accept structured input without starting execution.
The current [feedback contract](../../../packages/orchestration/lib/session_feedback.dart)
supports one bounded, ordered batch of code-review comments: exact text, original
source anchors and Environment provenance under a caller-retained submission ID.
The anchors are observations, not current file reads or Git approval. Core owns the
recipient Session; the strategy owns the accepted occurrence. There is no generic
message bus or core Review object.

## Capture the recipient

[`CapturedSessionFeedbackTarget`](../../../app/lib/core/session_feedback_host.dart)
requires the canonical Session object, an open lifecycle and the optional feedback
factory on its uniquely resolved strategy. Neither a service ID nor data in the
batch selects a recipient. The host checks the exact binding and any originating
attachment at admission and before publishing success. An opted-in prepared pane
receives [presentation-bound operations](../contracts-and-capabilities/frontend-backend-access.md#strategy-compatible-session-input),
not Session selectors or backend channels. The [remote adapter](../../../app/lib/core/remote_orchestration_host.dart)
uses the captured generation and configured route, with no execution-host grant.
Retirement cannot redirect an admitted operation. A new explicit lookup can
capture a replacement to read what storage actually retained.

## Accept or reconcile

Within the recipient Session, an ID denotes the **entire immutable submission**.
An exact repeat returns the original receipt. Changed content under the same ID
conflicts; identical comments under distinct IDs are distinct inputs.
Acceptance retains the complete structured occurrence and its receipt atomically.
It needs no mounted view and neither materializes an Environment nor calls a model
or tool. While the native lifecycle reports execution occupancy, the host can
reconcile an exact duplicate by lookup only; it rejects new input without queuing.
A replacement backend losing its local claim does not free the host's Run slot.

A matching receipt is positive evidence. A lost or mismatched acknowledgement
after dispatch is **uncertain**, not rejection. Reconcile by reading the original
ID and comparing the frozen payload. A failed or stale lookup is not absence;
even a successful absent read cannot prove an outstanding write will not commit.
Do not resend on remount, timeout or absence alone. See the [host settlement tests](../../../app/test/core/session_feedback_host_test.dart).

For the stock handoff, Diff cannot clear pending comments on an attempted
delivery: only matching strategy acceptance suffices. See [plugin-owned review
state](../plugin-system/persistence.md#review-handoff) and the [cross-plugin reopen tests](../../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart)
for lost acknowledgement on either side of commit.

## Schedule separately

A receipt is **not a Run association**. An explicit scheduling request goes through
the ordinary [Session execution owner](lifecycle.md#run-lifecycle), which retains
the receipt-to-Run admission before asynchronous preparation. The expected receipt
constrains strategy materialization: Chat can associate only that exact eligible
user occurrence, not a newer one. Failure to schedule leaves acceptance intact.

Reconciliation compares the strategy's durable occurrence-to-Run association with
any retained owner admission. An association does not prove a model started, and
missing terminal history does not prove the Run never started. An explicit retry
requires evidence the attempt never reached materialization, not a missing reply.
Durable scheduling attempt numbers keep late replies from resetting a newer attempt.
If the owner is lost and an attempted start has no authoritative association, its
outcome remains uncertain. See the [scheduling and reconciliation path](../../../app/lib/frontend/session_feedback_source.dart)
and [remount, lost-reply and conflicting-association tests](../../../app/test/session_feedback_presentation_test.dart).
