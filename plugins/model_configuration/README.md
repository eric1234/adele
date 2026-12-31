# Model Configuration

A **Model Preset** names a model on one configured provider, with an optional
reasoning effort. Define presets in Global Settings. A Session automatically
selects an existing preset when it needs one. The desktop has no implicit model
and does not create presets for you.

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
4. **Check the Session's Model Preset.** The details show the requested provider,
   model and effort, not a readiness check. Open **Model Preset** to switch to
   another saved preset. There is no clear option. After editing Settings, use
   **Refresh** to update the control; changes do not appear live.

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

**How the Session chooses:** loading or refreshing the selector, opening the
choices and preparing a new Run each check the saved presets. A complete list
keeps the current preset, even after a rename or an earlier insertion. If the
choice is missing or deleted, the Session selects the first preset by name
(record ID breaks ties). Deleting the last preset leaves no selection on the
next check. Saving or deleting a preset does not scan Sessions.

**If the list is incomplete:** a visible selected preset is usable. An omitted
or unset choice stays unresolved; you can choose a visible preset explicitly.
An unavailable list is not an empty one. After **Change not confirmed**, use
**Refresh** to check what was stored, then **Refresh** again to reload choices
and details. The selector never replays an unconfirmed change.

## Records and persistence

The [record schema](records.schema.json) declares an initially empty collection;
Settings does not need a running Model Configuration backend to edit it. For
each Session, the plugin stores only a stable preset record ID (or null) and a
revision in Project storage, not a name, filename or model details. Reusing a
deleted preset's name does not restore its identity. See [record editing](../../docs/architecture/profiles-and-configuration/records.md#creating-and-editing-records)
for filename conflicts and draft recovery.

For each new Run the [preference contributor](packages/backend/lib/src/model_preset_run_preference_backend.dart)
uses the selected **preset definition** from that check, not the provider's
catalog of models. Only a confirmed empty list means no preference. If the
expected contributor is missing, capture fails, or the host cannot bind the
exact provider, preparation stops; there is no substitute. The host retains
the binding, model and effort through tool turns and approval waits. Editing,
switching or deleting a preset affects future Runs only. See
[Model Preset ownership](../../docs/architecture/profiles-and-configuration/configured-instances.md#model-presets)
and [Run model preferences](../../docs/architecture/execution-model/inference.md#run-model-preferences).

For implementation and focused tests, see the [editor and selector](packages/frontend/README.md),
the [catalog and selection contract](packages/contract/README.md), and the
tests for [conditional selection](packages/backend/test/model_preset_selection_test.dart)
and [Run capture](packages/backend/test/model_preset_run_preference_test.dart).
