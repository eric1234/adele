# Chat Contract

`chat_strategy_contract` is the pure-Dart API shared by Chat's backend and
frontend. The [annotated declarations](lib/chat_strategy_contract.dart) own the
wire shapes and declared failures; the [identity definitions](lib/src/identities.dart)
distinguish the plugin (`dev.adele.plugin.chat-strategy`), executable strategy
(`dev.adele.strategy.chat`), strategy registration
(`dev.adele.plugin.chat-strategy.orchestration`) and backend route (`chat`).

| Service on Chat's backend | Use it for |
| --- | --- |
| `chat.session` | `snapshot` reads ordered entries, Session instructions and the exact Markdown string `draftRequest`. `setDraftRequest` permits even empty or whitespace-only text. `submitDraftRequest` accepts the exact **nonblank** draft as one user entry and clears it atomically. `appendUserMessage` accepts a message directly; neither it nor `configureSession` consumes the draft. None starts a Run or lets the caller append an assistant answer. |
| `chat.feedbackInspection` | `readAcceptedFeedback(sessionId, occurrenceId)` reads the complete accepted review, including ordered comments and captured source anchors. This service cannot accept or edit feedback. It projects [public Session feedback](../../../../docs/architecture/execution-model/feedback.md), not a second persisted format. |

**Which ID?** `ChatEntry.id` is an opaque occurrence ID within a Session: two
identical prompts can have different IDs. Both `runId` and `feedback` are
required fields even when null. Only a user entry can have a semantic Run ID;
that ID can request an activity lookup, but is neither a pane handle nor proof
of dispatch or retained evidence. Only an accepted feedback relationship gives
an entry typed `kind`, `submissionId` and `commentCount`, without changing its
model-facing `content`. Use the **submission ID** to reconcile acceptance;
use the **occurrence ID** with kind `dev.adele.chat.review-feedback` for
[Inspection](../frontend/README.md#accepted-feedback).

These services use the captured owning-backend channel, not Capability lookup.
The separate `chatMaxModelInvocationsSettingId` names a [startup setting](../../settings.schema.json),
not a snapshot or `configureSession` field. See the [backend](../backend/README.md)
for mutation claims, durability and retrieval failures.

Change declarations, not generated clients. The [generation workflow](../../../../docs/development/toolchain.md#generated-contract-artifacts)
materializes the ignored native sibling; the [frontend compiler](../../../../app/tool/chat_frontend_compiler.dart)
derives the interpreted client from the same source. The [contract tests](test/chat_strategy_contract_test.dart)
check exact identities, wire keys, immutable results, required nullable fields,
declared failures and the read-only Inspection method set.
