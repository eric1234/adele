# Handoff files and source provenance

For the palette procedure see [desktop handoff](README.md#desktop-handoff); for
what the JSON measures see [evidence and summary formats](evidence-format.md).

## Output location and privacy

The backend writes `README.md`, `summary.json` and `evidence.json` together in
a new `evaluations/session-<random>/` beneath ADELE's **local-state root**. On
default Linux this is `~/.local/state/adele/state/evaluations/`. The
[platform storage policy](../../packages/platform_storage/README.md#paths)
determines the root; the [backend lookup](../../docs/architecture/contracts-and-capabilities/infrastructure-access.md#backend-local-state-location)
returns a path, not permission to write. The caller cannot choose the destination.

The [writer](packages/backend/lib/src/session_evaluation_handoff_writer.dart)
resolves existing path aliases and rejects unsafe or ambiguous locations rather
than choosing a fallback. Output cannot go inside a checkout (including the
launching repository), the selected Project source, or a `.adele/worktrees/`
hierarchy. If it cannot resolve an exclusion, even a dangling Project source
alias, preparation fails. These are filesystem checks, not protection against
concurrent path replacement.

Use a private local location. On Linux/macOS the writer requires `chmod` on
`PATH` and applies **0700 to the new directory** before writing sensitive
contents; failure aborts the write. Windows inherits the parent ACL: its privacy
has not been validated. The maintained desktop launch is Linux; path support is
not evidence of equivalent desktop behavior on other platforms. Successful
handoffs are neither overwritten nor automatically pruned. Delete them manually
when no longer needed.

## Publication and cleanup

The [handoff service](packages/backend/lib/src/session_evaluation_handoff_service.dart)
admits one preparation at a time per backend generation, independently of the
palette's per-registration guard. On listen it collects and validates the
evidence, checks provenance and encodes the deterministic summary **before**
allocating the directory. Valid partial evidence keeps its coverage. All three
writes must finish with flush requested and the operation must still be valid
before the backend emits the absolute README path. Errors exposed by this service
use `handoff_unavailable`, not SQL, transcripts, paths or provider diagnostics.

Failure or cancellation triggers best-effort removal of the **unpublished**
handoff. Cancellation waits for cleanup; shutdown also closes admission. Neither
can recall an in-flight write. Cleanup failure or forced termination can leave
an incomplete directory; completed files can survive lost delivery. There is no
rollback, power-loss durability guarantee or persistent registry. See [frontend
lifetime](packages/frontend/README.md#operation-lifetime) for retirement versus cancellation.

Use the [writer tests](packages/backend/test/session_evidence_file_test.dart) for
private temporary directories, aliases and write faults. The [service tests](packages/backend/test/session_evaluation_handoff_service_test.dart)
isolate admission, cancellation and failure between writing and publication.

## Source inspection

The generated README can point to a **live worktree**, not a source snapshot.
The [provenance reader](packages/backend/lib/src/session_evaluation_handoff.dart)
checks three things before rendering inspection guidance:

1. **Whose Environment?** Recheck the collected identities against the published
   Session's same-Task association in its open durable Project. Failure to read
   or validate that canonical graph fails preparation; never substitute the Task primary.
2. **Which baseline?** Only supported stock Git v2 provider state identifies the
   expected Environment, branch and relative paths. The original full baseline
   commit comes **only** from the [Git-owned SQL anchor](../git/change-inspection.md#task-comparison-anchors)
   for that exact Environment under the supported Git schema. The stored branch
   reference must agree. Missing, unreadable, corrupt or unsupported Git metadata
   makes the hints unavailable. Do not substitute provider state for the SQL
   baseline, infer it from `HEAD`, or guess a checkout.
3. **Where can the evaluator look?** Resolve the Project source and compare its
   scope with the nearest enclosing checkout marker. Require direct confined
   worktree and source-scope directories and a direct linked-worktree marker;
   do not follow symlinks in those derived paths. Missing or unsafe hints stay
   unavailable. A safe hint is not proof of current branch, Git registration,
   baseline object availability or checkout integrity.

Preparation does **not** restore an Environment or run Git. The generated
README's quoted commands are suggestions for the **separate evaluator**, not
collected Git evidence. Inspect only the selected scope, including for a Project
rooted in a repository subdirectory. Distinguish committed baseline-to-HEAD
changes, staged changes, unstaged changes and nonignored untracked files. Record
later observations separately from what the Session actually did.

The worktree may change, disappear, or be shared by multiple Sessions. Do not
attribute its current diff automatically to the captured Session. No source
snapshot, patch archive, unsaved editor buffers or isolated reproduction bundle
is included. Use a qualified report if source is unavailable. The [provenance
and rendering tests](packages/backend/test/session_evaluation_handoff_test.dart)
check nonprimary Environments, nested scope, unsafe paths, absent anchors, and
the generated assignment and inspection examples.
