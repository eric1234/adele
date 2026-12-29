# Agent Configuration

An **Agent** is a named set of instructions. Define Agents in Global Settings,
then choose which one each Session uses. An Agent is not an executable strategy
or a [Model Preset](../model_configuration/README.md#choosing-a-model-preset).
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

The **Agent:** control in Chat automatically selects the first configured Agent
when the Session has no selection. Open it to switch to another saved Agent.
Choices are ordered by full trimmed name (case-sensitive), then stable record
ID. The Session stores the ID, not the name or instructions. Renaming the Agent
or adding an earlier name does not displace a valid selection. There is no
manual clear option.

Selection happens when the control loads, when you open the choices or choose
**Refresh**, and when a new Run prepares, even without a visible control.
Deleting an Agent does not scan Sessions. On the next complete observation, a
Session that used it switches to the first remaining Agent. With none left,
the selection clears and Runs can continue without Agent instructions. This
never creates an Agent definition.

| What you see | What to do |
| --- | --- |
| **No Agents configured** | Create an Agent in Global Settings, then choose **Refresh**. The empty label is not a choice. |
| Choices look stale | Open the choices or choose **Refresh**. Changes are not pushed live. Duplicate or clipped labels show their IDs. |
| **Agent catalog is incomplete** | An omitted Agent is unresolved, not necessarily deleted. You can still choose a listed Agent. |
| **Agent selection is unavailable** | A failed read is not **No Agent**. Refresh to check the selection before making a change. |
| **Change not confirmed** | **Refresh** only reads the stored selection. It does not replay the change. If choices are unavailable, refresh again to load them. |

The [selector](packages/frontend/lib/agent_configuration_frontend.dart) belongs
to Agent Configuration, not Chat. Its [prepared descriptor](../../tools/stock_frontend_descriptors.dart)
declares the `execution-configuration` accessory location and access only to
the selection service. See the [selector tests](packages/frontend/test/agent_selector_eval_test.dart)
for recovery and the [backend guide](packages/backend/README.md#selection-storage)
for conditional writes and Project storage lifetime.

## Instructions during a Run

Before strategy materialization, the active Agent source resolves the selection
and contributes **only the saved Instructions** from that same observation,
verbatim if nonblank. A complete empty catalog or blank instructions contribute
nothing. A partial catalog is sufficient only if it contains the selected Agent.
An unresolved selection, unreadable storage or catalog, or unconfirmed automatic
write stops Run preparation rather than reusing old instructions.

If a Run pauses for approval, its continuation uses the host's copy of the
instructions, even if you edit, delete or switch Agents. The next Run resolves
the selection afresh. By contrast, the independent
[root `AGENTS.md` source](../agents_md/README.md) rereads its file for each
inference. See [inference preparation](../../docs/architecture/execution-model/inference.md#inference-preparation)
for how the host combines the two, and the [workbench interaction](../../app/plugin_interactions_test/workbench/chat_configuration_workbench_cases.dart)
for what reaches the provider before and after approval.
