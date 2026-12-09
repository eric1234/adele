# ADR 0035: Core owns the Run model invocation limit

## Status

Accepted. Amends [ADR 0031](0031-project-task-session-environment-domain-direction.md)
only where it couples the invocation budget to stock Chat. Strategy-owned Session
state and sequencing, including Chat's final-slot behavior, remain unchanged.

## Context and decision

A model invocation consumes resources regardless of which strategy requests it.
A limit checked by a cooperative strategy cannot constrain a different strategy,
and a Chat setting would make a host execution guarantee depend on installing Chat.
Core therefore owns one global setting, and the Run host enforces the value
supplied by the application at Run creation. The limit and its counter are not
plugin-owned Session configuration under [ADR 0034](0034-plugin-owned-relational-session-storage.md).

A strategy may need a model continuation after a tool effect. Rejecting only
the next model call would let Chat perform work that it already knows it cannot
continue. Forbidding all tools after the last call would instead prohibit valid
strategies that can finish without another inference. The host therefore also
offers a non-consuming availability check. Chat checks before a proposal batch;
other strategies decide whether their sequencing needs that guarantee. Neither
this check nor the limit grants authority to execute tools.

See [configuration](../architecture/profiles-and-configuration.md#run-model-invocation-limit)
for the setting and its apply boundary, and [execution](../architecture/execution-model.md#per-run-model-invocation-limit)
for admission and failure semantics.
