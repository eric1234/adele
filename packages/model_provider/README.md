# ADELE Model Provider

Public, pure-Dart contracts for two independently advertised Capabilities:

| To provide | Implement | Capability (major 1) |
| --- | --- | --- |
| Streaming inference | [`ModelProviderService.invoke`](lib/adele_model_provider.dart) | `dev.adele.model.provider` |
| Optional model discovery | [`ModelCatalogService.listModels`](lib/adele_model_catalog.dart) | `dev.adele.model.catalog` |

The host binds a Run to one exact ModelProvider registration, a provider-local
model ID and optional effort, including for tool continuations. For a configured
provider, that registration selects the account or endpoint; neither the model
ID nor the provider ID grants access to credentials. A later registration under
the same ID does not replace the Run's binding. See [Run model preferences](../../docs/architecture/execution-model/inference.md#run-model-preferences).

## Streaming inference

Translate `ModelProviderRequest` into the provider protocol using the supplied
instructions, **ordered** semantic input and offered tool definitions. Correlate
tool proposals with outcomes by provider call ID; a proposal is data, not
permission to run the tool. Provider-native metadata may accompany an item or
occupy its own position. Preserve its order and compatibility information for a
live continuation. Do not substitute opaque replay data, display summaries or
cache affinity for the canonical input. Terminal `nativeState` is not
automatically fed back; affinity state is private to continuations of that Run.

For [historical item replay](../../docs/architecture/execution-model/inference.md#historical-item-replay),
return a nonsecret `replayScope` on eligible terminals only. Providers that do
not participate return null and use `request.input`. Participants use
`inputWithReplay` to accept or decline each `historicalReplay` group against
the captured submission context. A scope is neither an authentication grant
nor a request field for the upstream service.

`ModelProviderServiceClient.invoke` opens its single-subscription stream on
listen. As a provider, emit `ModelProviderEvent`s as follows:

- Emit **observations** (text deltas) for progress. They are not completed text,
  and a consumer must not concatenate them into a second answer.
- Emit **output** items for completed text, tool proposals and native items in
  semantic order. Keep provider-selected native presentation separate from the
  opaque native envelope; it is display data, not replay input.
- Emit a **terminal** to settle the invocation. `completed`, `incomplete` with
  a reason, and `refused` are distinct from invocation failure. For a provider
  API failure emit `failed` with a `ModelProviderFailure`; reserve the declared
  `ModelProviderContractFailure` for contract/backend errors. EOF or transport
  loss before a terminal is not completion, even if output has arrived.

The [scripted provider](../../plugins/scripted_model/packages/backend/lib/scripted_model_provider_backend.dart)
shows deltas, ordered native items, a tool proposal and its continuation in one
implementation. Use the [inference contract tests](test/model_provider_test.dart)
for exact request and event shapes, and [model invocation](../../docs/architecture/execution-model/inference.md#model-invocation)
for how the host collects and settles a turn.

### Reasoning effort

Supply `reasoningEffort: null` to leave the provider default unchanged.
`ModelReasoningEffort.none` is an **explicit request**: honor the requested value
or fail, never silently downgrade or ignore it. Effort controls the request; it
does not request a reasoning summary, specify output tokens or describe native
reasoning items. See the [OpenAI backend](../../plugins/openai/packages/backend/lib/openai_model_provider_backend.dart)
for concrete lowering; supported values may differ by route and model.

## Model Catalog

`listModels()` takes no account, credential or endpoint argument. Return one
finite, immutable `ModelCatalogSnapshot` for the bound route, preserving provider
order and exact, case-sensitive model IDs. Catalog inclusion proves neither
text/tool inference compatibility nor future availability. Empty success means
the provider observed no models, not unsupported or failed discovery.

For a row's `supportedReasoningEfforts`, distinguish **null** (unknown),
**`values: []`** (known to support no explicit choice), and **`values: ['none']`**
(explicit `none` is supported). None identifies a default. Use distinct enum
names in declaration order. See the [catalog declaration](lib/adele_model_catalog.dart)
for text and count bounds and [catalog tests](test/model_catalog_test.dart) for
validation and wire examples. Report discovery failures with `ModelCatalogFailure`,
caller-safe messages and empty details, not raw errors or a partial catalog.
Interpreted clients reconstruct values without running native constructors; the
[Model Browser](../../plugins/model_configuration/packages/frontend/README.md#settings-editor)
checks the observation before presenting it.

Publish the catalog's `AdeleProviderAssociation` to its sibling inference
registration in the same activation; matching names or configuration context
strings are not an association. The [OpenAI configured catalogs](../../plugins/openai/packages/backend/README.md#configured-model-catalogs)
show the provider side. A [prepared backend consumer](../../docs/architecture/contracts-and-capabilities/capability-consumption.md#call-a-peer-from-a-prepared-backend)
declares `consumesCapabilities`, resolves an explicit provider and
`modelCatalogServiceId`, then uses `ModelCatalogServiceClient` over the granted
unary channel. Release access when finished. Discovery grants neither inference
nor credential access. See [catalog selection](../../docs/architecture/contracts-and-capabilities/provider-routing.md#model-catalog)
for association and field-editor access. A catalog is not required for inference
or for authoring a Model Preset.
