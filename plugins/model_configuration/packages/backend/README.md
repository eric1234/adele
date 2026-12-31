# Model Configuration backend

The stock AOT entrypoint binds the generation's host-authorized configuration
reader and Project storage client. Its default configuration context dispatches
the two services in the [plugin contract](../contract/README.md) and the
orchestration contract's `runModelPreference`. The last is advertised as
`dev.adele.plugin.model-configuration.run-model-preference` with empty metadata.
It is an Extension, not a provider Capability.

[Catalog reads](lib/model_configuration_backend.dart) project each preset's
`model` field into a typed reference without resolving the provider or model.
The [catalog tests](test/model_preset_catalog_test.dart) cover exact IDs, incomplete
observations and rejection of malformed references. Selecting requires positive
evidence from a fresh catalog; an incomplete result can confirm a visible ID
but cannot prove absence. Raw reads and explicit clears do not consult
configuration. Deleting a preset does not scan or rewrite Session selections.

[Selection resolution](lib/src/model_preset_selection_backend.dart) reconciles
one Session on request using the [contract's ordering and completeness rules](../contract/README.md).
It validates all choices before writing and returns their authored targets from
that same observation. It never checks provider registration, credentials, model
catalogs or effort support. Only automatic resolutions for the same Session wait
for one another, including across dispatchers. Each reads storage and presets
afresh, even after a failure. Raw reads and explicit updates remain independent.

Each canonical Session's optional preset ID and revision live in the plugin's
Project storage schema. No row means revision zero and no preference. The host
selects durable storage or explicitly temporary Project storage; the plugin
has no fallback. Explicit updates (including clear and reselect) and automatic
changes share the conditional insert or revision-checked update. Each advances
the revision once. Unchanged resolutions write nothing. On `outcome_uncertain`,
read current state; do not automatically retry or infer rollback.

The selector dispatcher and `ModelPresetRunPreferenceBackend` share the same
selection backend. Capture validates both Session and Run identities, resolves
once and projects the selected choice from that observation into a bounded
preference. Each new Run sees definition edits even at an unchanged selection
revision. Only a complete empty catalog returns null. Unconfirmed writes, failed
reads and unresolved choices in partial catalogs fail capture. The backend neither
resolves providers nor stores Run state. See the
[Run capture boundary](../../../../docs/architecture/execution-model/inference.md#run-model-preferences).
