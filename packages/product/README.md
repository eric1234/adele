# ADELE Product

See the canonical [product model](../../docs/architecture/product-model.md) for
cross-system semantics and ownership of Project, Task, Environment, Session, and Run.

[`adele_product`](lib/adele_product.dart) is the public library for the immutable
`Project`, `Task`, `Environment`, `Session`, and `RunRecord` values and their
identities. `Project` retains a source `Uri`, not an open backing. A `Task` belongs
to a Project; an `Environment` belongs to a Task and retains a provider ID and
opaque state snapshot, not the live provider. The [value tests](test/product_test.dart)
cover typed ID equality, validation and snapshot immutability.

`Session` is deliberately minimal: it contains only `id: SessionId`,
`taskId: TaskId`, and `strategyId: OrchestrationStrategyId`. It has no
strategy-owned state, Environment relationship, or parent Session relationship.

`RunRecord` and `RunTerminalState` are terminal product data, not a live Run or an
activity snapshot. Their minimal shape and retention/restore semantics belong to
the [terminal Run history model](../../docs/architecture/product-model.md#terminal-run-history).
Incrementally retained unsealed evidence and its historical interrupted
classification belong to the application's execution owner, not a new product
Run identity or terminal state.

## Strategy Identity

Product owns the canonical `SessionId` and `OrchestrationStrategyId` types.
`OrchestrationStrategyId` is a stable semantic identity for a strategy, not the
generic `ExtensionId` used to register a contribution. Registration replacement
does not change the product identity. Like other product IDs, it has typed value
equality and rejects empty values and outer whitespace without normalization.

Product does not depend on the extension registry. [Orchestration](../orchestration/README.md)
reexports the same strategy ID and resolves it against current registrations.

## Boundaries

A product value is not an executable resource, a UI model or plugin-owned state.
[Session lifecycle and Environment authority](../../docs/architecture/product-model.md#session-and-environment-authority)
and [Project storage](../../docs/architecture/product-model/project-storage.md)
operate on these values; they are not implemented here.
