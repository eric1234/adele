# Model Configuration

A **Model Preset** names a model on one configured provider, with an optional
reasoning effort. Define presets in Global Settings, then choose one in each
Session that needs a model. Saving a provider or preset does not select it.

## Choosing a Model Preset

For stock Chat, [set up an OpenAI API or ChatGPT provider](../openai/README.md)
for the account you want to use. Several presets can use the same account. You
can also author a preset offline if you know the exact provider and model IDs.

1. **Start a draft.** Open **Global Settings > Model Presets**. Choose **Add**
   and enter a **Name**, or open an existing preset and choose **Edit**.
2. **Choose the model and account together.** **Browse models...** reads each
   provider's associated catalog without running a model. Search, filter by
   provider, or sort the loaded rows. If the same model appears on Work and
   Personal, choose the row for the intended account and click **Use model**.
   This changes the draft, not the file. **Cancel** leaves it alone.
3. **Set Reasoning Effort**, or leave **Provider default** to omit the effort.
   **None** explicitly requests no reasoning effort. Choose **Create** or
   **Save** to store the preset.
4. **Select it for a Session.** Open **Model Preset** in the Session's execution
   controls and choose the saved preset. The details show the requested provider,
   model and effort, not a readiness check. Choose a different preset to switch,
   or **No Model Preset** to clear. The normal desktop has no implicit model;
   select a preset before starting another Run.

**If a model is not listed:** a provider can run models without publishing a
catalog. **Provider status** shows which catalogs answered; one unavailable
catalog does not hide another provider's results. **Refresh**
requests new catalogs; searching does not. For manual entry, choose **Enter
manually**, pick the configured provider (or **Enter provider ID instead**), enter
the exact model ID and choose **Use reference**. Correct any invalid property in
the dialog. Saving checks the field syntax, not authentication or model support.

**If effort choices differ:** the dropdown is disabled until there is a model.
If a row reports supported efforts, the dropdown offers those choices plus
Provider default; an empty list offers only the default. A manual pair, a
reopened preset or a row without effort data allows all declared choices as
unverified. Confirming the same pair with new evidence warns about an
unsupported current effort but retains it. Switching to a different pair known
not to support it resets the draft to Provider default.

**If the Session choice looks stale:** open the choices to reread saved presets;
use **Refresh** to reread both the presets and this Session's selection.
**Missing Model Preset** means a complete list lacked that ID. **Unresolved
Model Preset** means the list was incomplete or unavailable. Neither clears the
selection. Each change requires the revision the selector read. You can select
a preset visible in a partial list, or clear a readable selection with no list
at all. If the selection itself is unavailable, refresh before making a change.
After **Change not confirmed**, refresh to see what was stored; the selector
does not retry the write.

## Records and persistence

The [record schema](records.schema.json) declares an initially empty collection;
Settings does not need a running Model Configuration backend to edit it. For
each Session, the plugin stores only a stable preset record ID (or null) and a
revision in Project storage, not a name, filename or model details. Renaming a
preset preserves the choice; deleting it and creating another with the same name
does not repair it. See [record editing](../../docs/architecture/profiles-and-configuration/records.md#creating-and-editing-records)
for filename conflicts and draft recovery.

For each new Run the [preference contributor](packages/backend/lib/src/model_preset_run_preference_backend.dart) reads the Session's
choice and, for a selected ID, its current **preset definition**, not the
provider's catalog of models. Only a confirmed null means no preference. If the
expected contributor is missing, capture fails, or the host cannot bind the
exact provider, preparation stops; there is no substitute. The host retains
the binding, model and effort through tool turns and approval waits. Editing,
switching or clearing a preset affects future Runs only. See
[Model Preset ownership](../../docs/architecture/profiles-and-configuration/configured-instances.md#model-presets)
and [Run model preferences](../../docs/architecture/execution-model/inference.md#run-model-preferences).

For implementation and focused tests, see the [editor and selector](packages/frontend/README.md),
the [catalog and selection contract](packages/contract/README.md), and the
tests for [conditional selection](packages/backend/test/model_preset_selection_test.dart)
and [Run capture](packages/backend/test/model_preset_run_preference_test.dart).
