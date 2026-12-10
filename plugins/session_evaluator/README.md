# Session Evaluator

Session Evaluator (`dev.adele.plugin.session-evaluator`) is a **trusted,
development-only diagnostic** for one durable Session. It is not a production
export feature, strategy, model tool or automated evaluator.

<a id="retained-evidence"></a>

**Reading a handoff?** [Evidence v2 and coverage](evidence-format.md) explains
`evidence.json`; [summary v1](evidence-format.md#deterministic-summary) explains
usage and context growth in `summary.json`. For the generated README's Git hints
see [source inspection](handoff.md#source-inspection).

<a id="desktop-export"></a>

## Desktop handoff

**Invoking the Command immediately prepares unredacted files.** There is no
confirmation, redaction step or destination picker. Use private local storage:
prompts, model responses, paths, command arguments and full output can contain
secrets. The destination is under [ADELE's local-state root](handoff.md#output-location-and-privacy),
not the Project or launching repository.

1. Open a durable Project and select the Session, preferably after work settles.
2. Choose **Prepare Evaluation Handoff...** in the Command Palette. The normal
   [Linux checkout launch](../../docs/development/toolchain/desktop-artifacts.md#local-plugin-compilation)
   includes the plugin (`dart tools/adele.dart run linux` after bootstrap).
3. Wait for the automatic clipboard acknowledgement. The Command copies only the
   absolute `README.md` path. If preparation succeeded but the OS copy failed,
   select the path in the feedback message instead of preparing another handoff.
   A preparation failure supplies no path.
4. Review before sharing. Give the path to a separate evaluator AI with local
   file access. The generated README contains the complete evaluation assignment:
   read `summary.json` first, verify in `evidence.json`, then inspect available
   source. No extra prompt or automatic evaluator launch is involved.

A missing frontend means no Command. With the frontend active, the Command is
hidden without a selected Session and disabled if its backend is unavailable or
the registration already has an operation pending. No strategy pane or runnable
strategy is required. Successful preparation can still yield [partial evidence](evidence-format.md#coverage)
or no usable source hints.

## Ownership

The [two services](packages/contract/lib/session_evaluator_contract.dart) accept
only a Session ID on the owning backend's default configuration route. Clients
cannot supply a Project, Environment, backend selector or destination.

| Service | What successful completion means |
| --- | --- |
| `SessionEvaluatorService.collectSession` (read-only) | Chunks of one validated document, no files. [Native assembly](packages/contract/lib/src/read_session_evidence.dart) requires successful stream completion, size and schema checks. |
| `SessionEvaluationHandoffService.prepareSession` (effectful on listen) | A new local directory with all three files. The [frontend Command](packages/frontend/README.md) accepts exactly one README path and successful EOF, not streamed JSON. |

The [collector](packages/backend/lib/src/session_evidence_collector.dart) deliberately
reads selected product, execution, Chat and Command Tools schemas using its backend
generation's [Project storage grant](../../docs/architecture/contracts-and-capabilities/infrastructure-access.md#project-relational-storage).
The Session address selects the **open database**, not a set of permitted rows.
It uses `queryForSession` in `durable` mode, scopes records explicitly and checks
the Session's canonical same-Task Environment association. This [exception](../../docs/architecture/plugin-system/persistence.md#access-and-lifetime)
does not make private tables a public API. It imports no producer implementation,
opens no SQLite connection, creates no schema and neither initializes nor repairs
producer state. It does not resolve a strategy, materialize an Environment or
start a Run. Closed, unknown or volatile Sessions get no temporary fallback.

### Collection bounds

The collector allows **100,000 returned query rows and 16 MiB of encoded results
in total**, including schema and final validation reads. Each query response
must fit the host's 1 MiB bound; the final evidence JSON has a **separate 16 MiB
UTF-8 limit**. A full transcript can exceed the budget even with a small model
result. The collector emits no chunks until validation succeeds; each is at most
16 Ki UTF-16 code units. Discard an incomplete stream. Oversize data, unsupported
schemas, broken relationships and failed reads never yield a truncated success.
See the [selected columns](packages/backend/lib/src/evidence_tables.dart),
[validators](packages/backend/lib/src/evidence_validation.dart), [capture reader](packages/backend/lib/src/command_evidence.dart)
and [collector tests](packages/backend/test/session_evidence_collector_test.dart).

## Exercise and validate

After [bootstrap](../../docs/development/toolchain.md), run `dart tools/adele.dart
test --target NAME` from the repository root. Choose the owner of the assertion:

- `session_evaluator_contract`: [routing and stream assembly](packages/contract/test/session_evaluator_contract_test.dart). `session_evaluator_backend`: collector and summary fixtures, [source checks and writer faults](handoff.md).
- `session_evaluator_frontend`: [compiled operation tests](packages/frontend/README.md#validation) and a [hosted desktop test](packages/frontend/test/desktop/session_evaluator_integration_test.dart) with the actual prepared Command and AOT backend. Gated writes distinguish cleanup on retirement from effects surviving lost feedback.
- `adele_plugin_interactions`: [evidence versus actual Chat, Run, Command Tools and Git records](../../app/plugin_interactions_test/evidence/session_evaluator_interaction_test.dart) in a durable Project. The [command capture interaction](../../app/plugin_interactions_test/execution/command_output_capture_integration_test.dart) checks an unsealed prefix, evaluator-only reopen, over-budget refusal before emission and SQLite range seeks on successive capture-header pages.
