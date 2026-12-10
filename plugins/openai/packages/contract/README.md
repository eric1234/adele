# OpenAI contract

`openai_contract` is the pure-Dart package shared by the OpenAI backend and
frontend. It owns the saved ChatGPT authentication service declaration and the
OpenAI native activity identities. It does not implement OAuth, protected
storage, Responses parsing or widgets. For user instructions, see [provider
setup](../../README.md) or the [saved ChatGPT controls](../frontend/README.md#manage-a-saved-chatgpt-account).

## Configured ChatGPT authentication

[`ChatGptAuthenticationService`](lib/chatgpt_authentication.dart)
(`dev.adele.openai.authentication`) addresses the **owning backend**, not a
selectable model provider. The saved-slot mount supplies one Settings record
ID; the backend fixes the `providers` collection,
`dev.adele.openai.siwc` type and `session` slot. A syntactically valid ID is
neither an account selector at OpenAI nor permission to read a secret.

Status is a local observation, not a remote eligibility or quota check. The
optional [bounded email hint](lib/chatgpt_account_hint.dart) is for display,
not account selection. An authorization subscription controls one attempt;
cancelling it or losing its result does not prove rollback. Read status before
choosing a recovery; do not replay the mutation. Results distinguish protected
credential settlement from publication of the inference/catalog pair: one can
succeed without the other. No tokens, references, route handles, authorization
URLs or raw errors cross this boundary.

## Other service boundaries

| Consumer | Service and authority |
| --- | --- |
| A Run making a model request, or the preset editor asking for available models | The public inference and catalog Capabilities expose [`ModelProviderService.invoke` and `ModelCatalogService.listModels`](../../../../packages/model_provider/README.md). The selected registration targets one configured instance; there is no account argument for switching credentials. |
| Global Settings applying confirmed record changes | Private `dev.adele.openai.configuration` handlers declared in the [stock backend descriptors](../../../../tools/backend_artifacts.dart). Refresh republishes the selected record's configuration, not a sign-in. |
| A prepared frontend mounting the account panel | The [stock frontend descriptor](../../../../tools/stock_frontend_descriptors.dart) limits the mount to this service, exact record and method kinds. The [saved credential access architecture](../../../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#saved-credential-presentation-access) defines the host grant; possessing the generated client grants nothing. |

## Native activity identities

[`openai_contract.dart`](lib/openai_contract.dart) declares distinct version-1
identities. `openai.responses.item.v1` identifies the raw Responses item; only
native metadata supplies exact replay data. `openai.responses.reasoning-summary.v1`
identifies optional **display** data: `summaryParts` (ordered, trimmed,
nonblank strings) and `truncated` (loss from the full display limit, not just a
shortened heading). It carries no native IDs, compatibility metadata or encrypted
content. A presentation is never a substitute for the replay envelope.

The [backend projector](../backend/lib/src/openai_native_presentation.dart)
owns classification and bounds; the [frontend](../frontend/README.md#safe-presentation-boundary)
validates and escapes the projected text. Generic Chat need not interpret raw
OpenAI fields to display activity.

## Validation

From the repository root, `dart tools/adele.dart test --target openai_contract`
checks [selectors, method kinds, cancellation and wire values](test/chatgpt_authentication_test.dart)
and [activity identities](test/openai_contract_test.dart), not live authentication.
Edit the authored declarations; [contract generation](../../../../docs/development/toolchain.md#generated-contract-artifacts)
produces the native client and dispatcher, and the frontend compiler derives
its interpreted client from the same service.
