# OpenAI Contract

`openai_contract` is the pure-Dart Contract component of
`plugins/openai/packages/{contract,backend,frontend}`. It owns the configured
ChatGPT authentication wire contract and the native activity identities below.
It has no OAuth client, credential storage, raw-item parser, or dependency on
the backend, frontend, Flutter, app, or kernel.

## Configured ChatGPT Authentication

[`chatgpt_authentication.dart`](lib/chatgpt_authentication.dart) declares
`ChatGptAuthenticationService` (`dev.adele.openai.authentication`). This service
addresses the owning backend, not an advertised model Capability. It is not an
API for listing accounts, editing Settings, invoking a provider, or refreshing
an arbitrary record. The only selector is `ChatGptRecord(recordId: ...)`,
validated by the portable Settings record-ID grammar. The backend fixes the
`providers` collection, SIWC type and managed slot. Knowing the ID does not
grant access to a credential or configuration generation.

| Method | Meaning |
| --- | --- |
| `readStatus(record)` | Fresh local observation, without repair, browser authorization, token renewal, or a remote eligibility check. |
| `authorize(record, intent)` | Explicit browser action: `initial`, `reconnect`, `enablePlan`, or interrupted-operation `recover`. A lazy single-subscription stream returns one terminal result, not progress or browser URLs. |
| `change(record, intent)` | One unary operation: `reconcile`, `signOut`, `recoverSignOut`, `forget`, or exceptional `forgetLocal`. Local forget is not remote revocation or registration deletion. |

Cancel the authorization subscription to request cancellation of **that attempt
only**. Neither cancellation nor transport loss proves rollback. Do not replay
a mutation because a response is missing. Read status; if the observation
requires reconciliation or recovery, use that explicit operation.

Status uses a closed vocabulary. `recordUnavailable` means no
matching ChatGPT record was selected; `notConfigured` means the selected record
has no managed association; `missingLocally` means its associated credential
is absent on this machine. A stale or incomplete observation is not evidence
of absence. Verified identity without a plan grant is distinct from an eligible
or expired bearer. A renewable grant
does not guarantee that renewal or later inference will succeed. `pending`
cleanup means known retained renewables from earlier sessions; it is not set by
the normal current refresh token alone. `unconfirmed` warns that remote cleanup
cannot be established. `noneKnown` is not proof of remote disconnection.
If normal Forget returns `localOnlyRequired`, local sign-out has not resolved
the outstanding remote uncertainty. Guide the user to disconnect ADELE in
ChatGPT Settings and require an explicit local-only removal choice.

A terminal result reports the authentication outcome **separately from**
publication of the inference/catalog pair. `applied` confirms publication of
that pair, not that it can perform inference. A committed authorization or sign-out
can have unavailable or unconfirmed publication; do not undo or repeat it to
repair the routes. `status` is the resulting local state when known (the key is
present with `null` otherwise). Only connected status can carry `accountHint`, a
bounded display-only email hint from a validated, protected registration. It is
not a selector or proof of verified email ownership. No other free text, URL, credential,
capture handle, or provider route appears in a status or result. Unknown keys
and enum names, wrong method kinds, and malformed selectors are invalid wire
input, not alternative selectors or new intents.

Bootstrap and [generate](../../../../packages/contract_codegen/README.md) the
ignored native client and dispatcher from the authored service. From the
repository root, `dart tools/adele.dart test --target openai_contract` checks
the wire boundary. Backend authentication and publication behavior belong to
the [backend](../backend/README.md), not these codecs.

## Identities And Schema

| Purpose | Kind | Version |
| --- | --- | --- |
| Raw Responses item, unchanged | `openai.responses.item.v1` | 1 |
| Safe reasoning-summary presentation | `openai.responses.reasoning-summary.v1` | 1 |

`lib/openai_contract.dart` exports the raw constants `openAiResponsesItemKind` and
`openAiResponsesItemVersion`, plus `openAiReasoningSummaryPresentationKind` and
`openAiReasoningSummaryPresentationVersion` for safe presentation. Raw envelope
compatibility and item data remain the backend's exact native replay representation.
The safe kind is a separate presentation identity, not a replacement raw kind or
a replay format.

Safe presentation `data` contains exactly:

```text
{
  'summaryParts': List<String>,
  'truncated': bool,
}
```

Parts are ordered, trimmed, nonblank provider-supplied summary text. `truncated`
reports loss from the full display bound, not merely compact-heading shortening.
The versioned presentation kind identifies this schema; no raw item, compatibility
map, native item ID, or encrypted content belongs in it.

## Ownership

[Backend](../backend/README.md) owns raw Responses classification, safe summary
projection, all processing bounds, and exact native preservation. It emits
generated `adele_model_provider.ModelProviderNativePresentation(kind, compactText,
data)` through required nullable `ModelProviderOutput.nativePresentation`. Null
means semantic absence; the generated key is still required. The generic app
adapter maps these fields to immutable orchestration `ModelNativePresentation`
on optional `ModelNativeOutput.presentation`, without OpenAI interpretation.

[Frontend](../frontend/README.md) renders only the safe payload and escapes full
display text. Generic Chat escapes compact display text and derives activity
presence from non-null presentation, independently of rich frontend activation.
Production `app/lib/**` imports no plugin packages, including OpenAI Contract.
Prepared presentation activation is generic and descriptor/catalog-driven through
[`ApplicationFrontendBootstrap`](../../../../app/lib/frontend/application_frontend_bootstrap.dart).
Build/preparation tooling supplies stock identities through
[`stock_frontend_descriptors.dart`](../../../../tools/stock_frontend_descriptors.dart);
that is not production application activation. Generic adapters and presentation
hosts carry public semantic presentation data without OpenAI interpretation.

Raw `nativeMetadata` remains exact and the only native replay source. Safe
presentation is never replayed, added to canonical Chat history, or persisted by
this boundary. Encrypted reasoning remains private replay data, not user-facing
content or hidden chain-of-thought disclosure.
