# Architectural Decision Records

Role: Durable decision rationale and historical context.

Write an ADR when there are meaningful alternatives, a durable architectural
decision, and a likely future reason to ask "why?" A routine refactor, individual
PR, package move, or API detail does not by itself warrant an ADR. Explain the
context, alternatives, decision, and consequences rather than summarize the work.

## History and authority

Accepted ADR bodies are historical records. Acceptance does not imply complete
implementation. Later decisions should explicitly supersede or amend earlier
records, not silently rewrite their rationale. Link the related decisions and
identify the replaced scope and any constraints that still apply; an explicit
amendment should leave the original decision visible.

Current architecture belongs in [architecture docs](../architecture/overview.md),
not in an inferred reading of "the latest ADR." See the
[documentation policy](../README.md) for the authority model.

## Existing records

Numbered records remain in this directory with their existing filenames. Continue
the `NNNN-descriptive-title.md` numbering convention for new records. Read each
record's own status and supersession/amendment notes: historical wording includes
proposed, deferred, qualified acceptance, and partial supersession, not a uniform
status taxonomy to normalize during documentation reorganization.

[ADR 0035: Core owns the Run model invocation limit](0035-core-run-model-invocation-limit.md)
amends [ADR 0031](0031-project-task-session-environment-domain-direction.md)
on budget ownership. Chat retains its own sequencing and Session state.

[ADR 0034: Plugin-owned relational Session storage](0034-plugin-owned-relational-session-storage.md) narrowly amends
[ADR 0033](0033-durable-project-storage-and-provider-backing.md) for durable Sessions
and plugin-owned relational state, and
[ADR 0032](0032-remote-backend-extensions-use-operation-scoped-host-services.md) for
distinct generation-scoped infrastructure access. Product semantic ownership,
private Project backing, and operation-scoped execution authority remain intact;
the earlier records retain their historical scope.
