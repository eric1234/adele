# Model Configuration Contract

The [contract source](lib/model_configuration_contract.dart) declares two
services on Model Configuration's owning backend. They are not Capabilities.
The Session selector has access only to `modelPresetSelection`.

`modelPresetCatalog.readPresets` returns current definitions in stable record ID
order. Names are editable and need not be unique. An empty list is meaningful
only with its `isComplete` flag; unavailable access is a failure, not a list.
Each definition's `model` is a `ModelPresetModelReference`: `providerId` names
one configured provider and `modelId` is an exact ID in that provider's namespace.
The same model ID on a different provider is a different target. Both IDs are
authored strings, not live bindings. The generator only accepts locally declared
enums, so reasoning effort travels as a nullable string checked against
`ModelReasoningEffort` on the native side. Null means unspecified; `none` is an
explicit request.

`modelPresetSelection` separates three operations:

- `readSessionSelection` returns the stored reference without looking it up,
  even after deletion. Null at revision zero means untouched; null at a positive
  revision means cleared.
- `updateSessionSelection` explicitly writes against the observed revision.
  A non-null choice needs a visible preset, even in a partial catalog. Clearing
  needs no catalog. Both reselecting and clearing advance the revision.
- `resolveSessionSelection` returns the stored or newly acknowledged snapshot,
  completeness and immutable choices from one fresh observation. Choices sort
  by full trimmed name (ID if blank) using `String.compareTo`, then stable ID.
  Each carries its full authored name, exact model reference and nullable effort,
  not the description. A complete catalog preserves a present ID, otherwise
  selects the first choice or null. Only a change is written. A partial catalog
  can confirm a visible ID but never triggers a write; a null or omitted choice
  remains unresolved.

After `outcome_uncertain`, use `readSessionSelection`, not another mutation or
resolution. Neither service establishes model readiness or changes an active Run.
The selector and Run contributor both use `resolveSessionSelection`. The
selector offers only non-null updates. Run capture uses
the separate [orchestration contract](../../../../packages/orchestration/README.md#run-model-preferences),
not a new method on the selector API. See the [plugin](../../README.md)
for storage ownership and the [generator](../../../../packages/contract_codegen/README.md)
for native and interpreted client generation.
