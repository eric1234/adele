# Strategy access to historical evidence

Role: Canonical architecture

`OrchestrationExecutionHost.readHistoricalRun(RunId)` lets an advancing strategy
ask what core retained for **one other Run in the same Session**. It reads a
bounded projection of [execution evidence](evidence.md), not the journal, a
plugin transcript, an inference input, or a new source of authority. The host
decides what the caller may read. The strategy decides whether any of those
facts belong in a future model request; core does not inject them automatically.

## Admission and failure

The host derives scope from the captured canonical Session, not a supplied
Session or Project ID. It requires an open lifecycle, the exact live strategy
binding, and an active start or approval-resume operation before terminal
settlement, with no conflicting host operation. Materialization, the quiet
period waiting for a decision, and a closed execution confer no read access.
A read during resume neither consumes nor changes the separately authorized
approval decision. For an installed backend the call uses the existing
[operation-scoped host service](../contracts-and-capabilities/operation-authority.md#remote-orchestration-strategies)
on that exact generation, not a Session-wide token or storage grant.

| Request | Host result |
| --- | --- |
| Retained terminal Run in scope | `terminal`: a matching product `RunRecord` and activity for the same Run, Session and terminal state. This can succeed with no model or tool activity. |
| Unsealed evidence recovered on Project reopening in scope | `interrupted`: no terminal record; activity preserves the last observed nonterminal state, including `waiting`. It does not expose a pending approval. |
| Current Run | `current_run`; it is explicitly ineligible. |
| Unknown or foreign Run, live nonterminal checkpoint, missing or inconsistent retained evidence | `unavailable`, without disclosing membership or content. Absence is not empty success. |
| Capturing the complete projection would exceed a read bound | `result_too_large`, never a partial result. |

Native and installed strategies receive the same complete, validated result,
subject to the same [logical read limits](../../../packages/orchestration/lib/src/historical_run.dart).
The remote host transfers one immutable projection in bounded sequential portions
under the same live grant. An unfinished read admits no other host operation.
Temporary state belongs to the advance; it cannot survive settlement or revocation,
select a different snapshot, or authorize a fallback read. No partial result,
truncation or summary stands in for the selected Run.

A strategy can handle a declared read failure without failing its Run. A broken
transfer, revocation or lifecycle failure is not a history miss. Successful
retrieval does not guarantee that the next inference request will fit. The
[installed-backend test](../../../app/test/core/historical_run_integration_test.dart)
checks scope, failures and parity with native reads.

## What crosses the boundary

`HistoricalRunEvidence` is immutable. Native projection and transport decoding
validate its status, nullable record and activity together. It preserves Run-local
identities and sequences, model text and proposals, proposal provenance and
rejections, tool identity and canonical arguments, policy/effects, approval,
progress, settlement and failure facts. An outcome includes its actual
disposition, effect certainty and model-visible content. A model start with no
settlement and a tool start with no outcome remain incomplete observations, not
implicit success or proof that nothing happened.

The projection omits native-only output occurrences **without renumbering**.
It removes native attachments and presentation, terminal model metadata,
provider-detail maps and outcome `hostData`. It provides no full command
transcript, raw text deltas, host diagnostics, live binding or approval token.
Historical evidence cannot restore native continuation, authorize a retry, or
prove current file contents. See the [projection and decoder](../../../packages/orchestration/lib/src/historical_run.dart);
[presentation history](evidence.md#presentation-history) has a different reader
and can show safe presentation data omitted here.

## Chat as a reader

Stock Chat uses ordered portable conversation items for completed exchanges it
can match to canonical history. For other Runs it presents historical observations
or an explicit notice when evidence is unavailable. A historical proposal is model
input, not authority to execute a tool. Retained provider-native metadata is not
replayed across Runs. The [Chat backend policy](../../../plugins/chat_strategy/packages/backend/README.md#historical-execution-projection)
explains how Chat selects and freezes this input.
