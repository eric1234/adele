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

With no Agents configured, Chat hides the **Agent:** control. Create your first
Agent in Global Settings and it appears selected in the open Session. Open the
control to switch Agents. Choices are ordered by full trimmed name (case-sensitive),
then stable record ID. Duplicate or clipped labels show their IDs. The Session
stores the ID, not the name or instructions. There is no manual clear option.

The control updates after Global Settings confirms an Agent creation, edit or
deletion, even while the choices are open. Renaming an Agent or adding an
earlier name preserves a valid selection. If the selection is missing or
confirmed deleted, the Session automatically saves the first remaining Agent.
Deleting the last Agent clears the choice and hides the control until another
Agent is created. Deletion itself does not scan Sessions.

Opening the choices, reopening the Session and preparing a new Run each obtain
fresh state. The control does not watch files or track other writers to Session
selection storage. **Retry** is for recovery, not routine synchronization:

| What you see | What to do |
| --- | --- |
| **Agent catalog is incomplete** | An omitted Agent is unresolved, not necessarily deleted. Choose a listed Agent or correct the records and retry. |
| **Agent catalog is unavailable** | The control cannot confirm the choices. Retry after correcting the problem. A failed observation is not an empty catalog. |
| **Agent selection is unavailable** | The stored selection could not be confirmed. Retry reads it before allowing another change. An unconfirmed switch is never replayed. |
| **Live Agent updates unavailable** | Retry to check choices manually. Reopen the Session for a new subscription attempt. |

The [selector](packages/frontend/lib/agent_configuration_frontend.dart) belongs
to Agent Configuration, not Chat. Its [prepared descriptor](../../tools/stock_frontend_descriptors.dart)
declares the `execution-configuration` accessory location, observation of Agent
records and access only to the selection service. See the [selector tests](packages/frontend/test/agent_selector_eval_test.dart)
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
