# ADELE Product Model

Role: Canonical architecture

Implementation status: Partial; child Session lifecycle is accepted but not implemented.

## Core relationship

A Project contains Tasks. Environments and Sessions belong to a Task; each
Session has one authorized Environment in that Task and can have many Runs.
Core owns these identities and relationships. This is a graph of shared meaning,
not a directory layout or a chain of execution grants:

```text
Project
  `-- Task
       |-- Environment(s)
       `-- Session(s) -- Run(s)
              `-- authorized Environment (same Task)
```

For the immutable values, see [`adele_product`](../../packages/product/lib/adele_product.dart)
and its [value tests](../../packages/product/test/product_test.dart).
For how core opens and validates that graph, see [Project storage](product-model/project-storage.md);
for when an Environment becomes usable, see [Environment lifecycle](product-model/environment-lifecycle.md).
[ADR 0031](../adr/0031-project-task-session-environment-domain-direction.md)
explains why these concepts are independent of Chat, Git and the workbench.

## Project

A Project has a stable core ID distinct from its source URI. It is not a
directory handle or a repository. A selector returns a source or
cancellation; the explicitly selected Project provider describes its backing.
Core, not either plugin, opens or creates the canonical identity. Suitability
for particular Task work is a separate decision for the Environment provider.

One durable Project has one inspectable SQLite database. Moving the source
with its backing preserves its ID. [Backing and publication](product-model/project-storage.md)
defines what commits, what must validate before anything becomes live, and why
an explicitly volatile Project is never a fallback for failed durable storage.

## Task

A Task is the durable unit of user intent within a Project. Its current value
records membership and title, not a workflow status. Completing a Run, tool or
TODO does not complete a Task; status belongs to the user or domain. Plugins
can enrich a Task without owning it. [Task Browser](plugin-system/presentation.md#task-browser-presentation)
presents the live graph; it does not own Task identity or Environment selection.

## Environment

An Environment is the Task's practical source and process context. A Task has
one finalized primary Environment and may have additional ones. Creation
currently establishes only the primary; the model can retain additional
Environments and associate a Session with one. A Git worktree is one provider's
implementation, not a universal Workspace identity.

Tool authority determines which ADELE operations an agent may invoke. The
Environment provider determines how execution is isolated. Git worktrees
separate working copies; they are not an OS sandbox. For example, a search
grant permits source search, not arbitrary commands, but does not confine the
search process's filesystem access. Stronger isolation belongs in providers
such as containers or remote VMs, not in individual worktree operations.

[Establishment and restoration](product-model/environment-lifecycle.md) distinguish
the provider-owned snapshot in the product record from the live binding that
can use it. An interactive terminal belongs to an Environment, not to a Run,
Session or widget.

## Session

A Session is a stable lifecycle container permanently bound to one semantic
`OrchestrationStrategyId`. Core stores its ID, Task ID and strategy ID; the
strategy owns its own Session state. Changing strategy requires a new Session.
The strategy ID identifies the behavior, not an `ExtensionId` or an activation
generation. Core owns [strategy resolution](../../packages/orchestration/lib/adele_orchestration.dart);
plugins implement strategies. These are four distinct operations:

| Operation | What it requires or changes |
| --- | --- |
| Create | Exactly one live contribution for the requested strategy ID. Zero or ambiguous matches fail without a default; neither a frontend nor a model provider is required. Publish the Session with its Environment association. |
| Open an existing Session | Select the published canonical Session. Its strategy backend, frontend, model and Environment materialization may all be absent. No identity is allocated and no execution starts. See [window selection](plugin-system/presentation.md#window-session-context) and the [browser tests](../../app/test/window_task_browser_source_test.dart). |
| Resolve its strategy | Resolve the **stored** strategy ID. A fresh resolution may find a replacement generation; an already captured binding never migrates. Failure leaves the Session valid. |
| Start a Run | Resolve afresh or validate a retained exact selection, then prepare and materialize a new execution. [Run lifecycle](execution-model/lifecycle.md) owns admission and advancement. |

## Session and Environment authority

At Session creation, [the lifecycle coordinator](../../app/lib/core/product_lifecycle.dart)
validates the published Task, exact strategy and same-Task Environment before
allocating an ID. Omitting the Environment selects the Task's primary **at
creation**. Core rechecks the strategy and verifies the ID is unused. Where
there is backing, it commits the Session and association together before
publishing both. A failed write publishes neither
([Session lifecycle tests](../../app/test/core/durable_session_lifecycle_test.dart)).

Thereafter `requireSessionAuthority` supplies the actual association, not a
fresh guess from the Task's primary. This is a semantic relationship separate
from the Session value, not a token. A transported ID cannot grant filesystem
or execution access. See [live Environment access](product-model/environment-lifecycle.md#live-access)
for how the host uses the association.

## Child Sessions

**Accepted, not implemented.** The model allows a delegated child with its own
strategy state in the **same Task**. It may use another strategy, share its
parent's Environment or use another Environment in the Task. Core owns creation
and parent linkage; orchestration owns the handoff and how the child participates
in the workflow. A child can be inspectable without being directly steerable and
is primarily surfaced through its parent, not as a top-level Task Browser item.
There is no parent field or public child-creation lifecycle today; this decision
requires neither a particular storage shape nor a separate `Subtask` identity.

## Run

A Run is a bounded execution attempt in a Session, not a message, model call or
unit of strategy history. It may span multiple invocations, tool turns and
approval waits. The strategy chooses sequencing and completion; core owns the
execution lifecycle, public evidence and the [per-Run invocation ceiling](execution-model/inference.md#per-run-invocation-ceiling).
In the window, one Session may have at most one active Run, including while
waiting for approval. Other Sessions can run independently; changing the
presented Session does not transfer or stop execution.
See [Run lifecycle](execution-model/lifecycle.md) for execution and binding lifetimes.

### Terminal Run history

`RunRecord` is immutable: the Run ID, the published Session it ran in, and its
actual terminal state (`completed`, `failed` or `cancelled`). Core cannot replace
a record for an already recorded ID, reassign it to another Session, or invent
an outcome to close resources. The [runtime](../../app/lib/core/adele_runtime.dart)
supplies one shared `RunIdSource` across Session owners, not a per-controller
or durable counter. Reopening allocates no Run IDs. Neither IDs nor record
enumeration establish chronology.

The minimal record carries no activity or execution authority. Durable sealing
requires matching evidence for that same Run, Session and state; unsealed evidence
may exist without a terminal record. [Execution evidence](execution-model/evidence.md)
owns finalization and read-only recovery. [Strategy access to history](execution-model/historical-access.md)
is separately authorized; it cannot resume the recorded work.

## Core-owned and plugin-owned durable state

The canonical runtime graph is `InMemoryProductStore`, not a SQL facade.
Loading identities and associations does not load executable strategies,
provider materializations or grants. Those require fresh live authority; none
is serialized. Durable semantic identity does not mean live execution survives
restart.

Sharing the database does not make a plugin's data core Session state. Chat
owns its conversation, configuration and plain-text Draft Request; another
plugin can own state associated with the very same Session. Owners load and
validate that state on access. See [plugin persistence](plugin-system/persistence.md)
for their commit boundaries and [ordinary configuration](profiles-and-configuration/settings.md#ordinary-configuration-resolution)
for settings outside the product graph.
