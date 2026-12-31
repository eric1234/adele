# Model Configuration frontend

For the user workflow, see [choosing a Model Preset](../../README.md#choosing-a-model-preset).
The [prepared frontend declarations](../../../../tools/stock_frontend_descriptors.dart)
give the Settings editor and the Session selector different access.

## Settings editor

[`buildModelReferenceEditor`](lib/model_reference_editor.dart) reads its `model`
field and provider labels without listing models. Opening the [Model Browser](lib/model_browser.dart)
or refreshing it requests `listModels()` only from a catalog **associated with
the exact inference registration**. The editor can call that catalog, not the
inference service. It cannot read credentials. See [associated field-editor access](../../../../docs/architecture/contracts-and-capabilities/capability-consumption.md#capture-an-associated-provider-in-a-field-editor).

The browser validates each provider's [catalog](../../../../packages/model_provider/README.md#model-catalog)
separately and bounds concurrent calls and retained results. Search, filters
and sorting work locally. Refresh drops the old offers; a stale row cannot be
confirmed against a replacement provider. Confirmation proposes the whole
`provider-id`/`model-id` pair against the draft revision that opened the browser.
Cancel or a rejected proposal changes neither the accepted pair nor its context.

[`configurePresetForm`](lib/preset_form.dart) guides the effort dropdown from
ordinary draft values and any effort list attached to the accepted pair. It has
no catalog access. The reported list is transient: only the authored values are
saved, never a catalog snapshot, provider handle or claim of model support.

## Session selector

[`buildModelPresetSelector`](lib/model_configuration_frontend.dart) mounts at
`execution-configuration` for one Session. Mount, opening the choices and normal
Refresh each call the installation's [selection service](../contract/README.md)
once for the snapshot, completeness and ordered choices with details. Rebuilds
do not poll. The empty state is not selectable. An explicit choice submits its
ID and offered revision. Only an acknowledgement for that Session, preset ID
and next revision confirms the update. After an unsuccessful resolution or
update, Refresh only reads stored state until confirmed. A separate Refresh
loads choices again; no requested change is replayed.
Leaving the Session discards the view, not an already admitted write. The
selector does not bind the provider or capture preferences for a Run.

## Focused validation

From a bootstrapped checkout, `dart tools/adele.dart test --target model_configuration_frontend`
covers the [draft editor without a backend](test/model_reference_editor_eval_test.dart),
[associated browsing and effort guidance](test/model_browser_eval_test.dart),
[selector revisions and recovery](test/model_preset_selector_eval_test.dart), and the
[hosted suite](test/desktop/model_preset_integration_test.dart) with its
[Run capture and approval cases](test/desktop/model_preset_run_cases.dart).
For cross-plugin changes, `adele_plugin_interactions` owns the [stock selector composition](../../../../app/plugin_interactions_test/configuration/model_preset_selector_interaction_test.dart)
and [configured OpenAI browser, save and restart](../../../../app/plugin_interactions_test/configuration/openai_model_browser_interaction_test.dart)
tests; the latter uses loopback endpoints, not a live account.
