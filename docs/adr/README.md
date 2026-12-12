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

Choose a record by the question it answers, not by its number:

- Why a shared process for plugin backends? [ADR 0019](0019-shared-process-hosted-plugin-backends.md) explains the runtime experiment behind the change in launch mechanism.
- Why ordered Profiles rather than one operating mode? [ADR 0029](0029-ordered-profile-composition-and-configuration-direction.md) revisits the [earlier deferral](0018-full-profile-behavior-is-deferred.md).
- Why isn't every Session a conversation? [ADR 0031](0031-project-task-session-environment-domain-direction.md) distinguishes the domain model from [ADR 0022's execution proof](0022-agent-execution-semantic-foundation.md).
- Why can a plugin store Session state outside a Run? [ADR 0034](0034-plugin-owned-relational-session-storage.md) explains the storage grant and why [Project backing](0033-durable-project-storage-and-provider-backing.md) stays private and [execution authority](0032-remote-backend-extensions-use-operation-scoped-host-services.md) stays operation-scoped.
- Why does the host limit model invocations instead of Chat? [ADR 0035](0035-core-run-model-invocation-limit.md) explains why strategies can check capacity but cannot waive the ceiling.
- Why can't retained native items prove their own eligibility? [ADR 0036](0036-live-historical-item-replay.md) separates live Session and provider provenance from durable evidence.

Read the selected record's status and amendment notes. Keep existing filenames;
use `NNNN-descriptive-title.md` for new records.
