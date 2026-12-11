# Agent Configuration

An **Agent** is a named set of instructions. Define it once in Global Settings,
then choose which Sessions use it. An Agent is not an executable strategy or a
[Model Preset](../model_configuration/README.md#choosing-a-model-preset).
Selecting one does not start a Run, choose a model or grant tools.

## Authoring an Agent

1. Open **Global Settings > Agents** and choose **Add**. Enter a **Name** that
   is nonblank and contains no ASCII control characters. For example,
   `Architecture Reviewer` creates `agents/architecture-reviewer.toml`; that
   initial filename must be available.
2. Write **Instructions** in the rich Markdown editor, for example, "Identify
   the component that owns each change." The field is required but can be empty.
   **Description** and **When to Use** are optional plain text for the reader,
   not instructions for the model.
3. Choose **Create**, or **Edit** then **Save** for an existing Agent. Settings
   saves the global definition, not a Session choice. Editing the name changes
   neither the filename nor the record ID.

The [authored schema](records.schema.json) declares the fields; it does not
provision a default Agent. To change the schema, see [authoring a record type](../../packages/settings/README.md#author-a-record-type).
Settings can edit these records without a running
Agent backend. For filename conflicts, retained drafts or an unconfirmed Save,
see [creating and editing records](../../docs/architecture/profiles-and-configuration/records.md#creating-and-editing-records).

## Choosing an Agent

In a Chat Session, open **Agent: No Agent** (or the current Agent) in the
execution controls. Choose a saved name to select it for this Session, or
**No Agent** to clear. The Session stores the stable record ID, not the name or
instructions. A new Session has no selection. Renaming a selected Agent keeps it
selected; deleting it and creating another with the same name does not replace it.

| What you see | What to do |
| --- | --- |
| Choices look stale | Open the choices to reread the catalog of saved Agents. **Refresh** rereads both the catalog and the Session selection, including changes from another window. Duplicate labels show their IDs. |
| **Missing Agent** | A complete catalog lacked the selected ID. Choose a replacement or clear it explicitly. |
| **Unresolved Agent** | The catalog was incomplete or unavailable. That does not prove deletion. You can select an Agent present in a partial list, or clear a readable selection even without a catalog. |
| **Agent selection is unavailable** | Refresh before changing anything. A failed selection read is not **No Agent**. |
| **Change not confirmed** | Refresh to see the stored selection and its current revision before choosing again. A read does not retry or acknowledge the earlier change. |

The [selector](packages/frontend/lib/agent_configuration_frontend.dart) belongs
to Agent Configuration, not Chat. Its [prepared descriptor](../../tools/stock_frontend_descriptors.dart)
declares the `execution-configuration` accessory location and its catalog and
selection services. See the [selector tests](packages/frontend/test/agent_selector_eval_test.dart)
for recovery and the [backend guide](packages/backend/README.md#selection-storage)
for conditional writes and Project storage lifetime.

## Instructions during a Run

Before strategy materialization, the active Agent source reads the Session
selection once. **No Agent** contributes nothing and needs no catalog read.
Otherwise the source resolves the ID in a fresh catalog and contributes **only
the saved Instructions**, verbatim if nonblank. Blank or whitespace-only
instructions also succeed without contributing text. An unreadable selection,
failed catalog read or selected ID not found in that observation stops Run
preparation. There is no default, reuse of old text or automatic clear.

If a Run pauses for approval with Agent A, editing A or selecting B cannot
change that Run's instructions. Its continuation uses the host's copy; the next
Run uses B, or the edited A if A is still selected. By contrast, the independent
[root `AGENTS.md` source](../agents_md/README.md) rereads its file for each
inference. See [inference preparation](../../docs/architecture/execution-model/inference.md#inference-preparation)
for how the host combines the two, and the [workbench interaction](../../app/plugin_interactions_test/workbench/chat_configuration_workbench_cases.dart)
for what reaches the provider before and after approval.
