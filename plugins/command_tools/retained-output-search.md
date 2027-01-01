# Search retained command output

Use `search_command_output` when a build or test diagnostic is missing from
the `run_command` preview. It searches the retained decoded text of one
invocation, not workspace files or the rendered terminal screen. It neither
reruns the command nor interacts with a process.

## Recover a diagnostic

1. Run the command normally through host policy and any required approval. Read
   the termination, exit code and capture status before interpreting its output.
2. Copy the exact `runId` and `toolInvocationId` from its **Retained command
   output** reference, not from the current search invocation or a provider
   call ID. Run Command only publishes that reference after acknowledged
   capture admission. A later failure can still leave searchable text.
3. Call `search_command_output` with those IDs and a line-oriented pattern. For
   example, if the command returned `run-12` and `tool-4`:

   ```json
   {"runId":"run-12","toolInvocationId":"tool-4","pattern":"error:|FAILED","before":1,"after":2}
   ```

4. Read the hits and surrounding context. If you need more and the result
   includes a `cursor`, repeat the **same reference, pattern and options** with
   that cursor unchanged. Interpret a no-match result using [coverage](#coverage),
   not just the number of hits in the last response.

Earlier Runs in the **same canonical Session** are eligible. The reference
identifies evidence; it is not authority. The host supplies the Session for the
search, and the reader checks the capture's association. Knowing another
Session's IDs does not grant access. Search is a separate model-tool
contribution with a certain `resourceInspection` effect (see the stock
[policy decision](../conservative_tool_policy/README.md#decisions)). It uses
the Command backend's Project storage access, not a process grant or a
materialized Environment. It can remain available after the originating
provider retires.

## What matches

The pattern is a case-sensitive Dart `RegExp` with default flags. Each pipe has
its own logical lines: stdout first, then stderr, numbered from one in each
stream. Do not infer chronology across pipes. LF, standalone CR and CRLF end
lines, so each CR progress update is searchable. Storage chunks and output on
the other pipe split neither lines nor CRLF pairs. Matches, excerpts and lengths
exclude line endings; ANSI escapes and other text remain literal.

`lines` groups rows by `stdout` then `stderr`, omitting streams with no rows.
`lineFields` describes each row: `[lineNumber, kind, text, details?]`. The
last field is omitted when empty. With no rows, `lines` is `{}` and `lineFields`
is absent. Count only `hit` rows, once per stream and line number. A `context`
row can become a hit on a later page.
For a small sample, set `before` and `after` to zero and lower `maxMatches`.

`details` gives the first match's `matchStart` and `matchEnd` on hits. A clipped
excerpt adds `excerptOffset`, original `length` and both truncation flags;
otherwise the decoded text is the full line. Offsets and lengths are UTF-16
code units, not escaped JSON bytes. A final line without a terminator is
searchable and marked `terminated: false`. Clipping alone says nothing about
[coverage](#coverage).

## Coverage

First check **what was available**. `capture_absent` means no capture for the
exact reference; check the IDs. `capture_live` means capture is still underway;
wait for settlement or [watch the live transcript](capture.md#passive-reads-and-watching).
Neither result performed a search. A `complete` capture can legitimately be
empty. `failed` and `interrupted` captures are searchable, but
`committedOutputOnly` warns that even an exhaustive search covers only the
retained prefix. Storage, association, malformed-record and infrastructure
failures are errors, never successful empty searches.

Then check **how much was searched**:

- `stop` explains why this call ended. Match and text limits can leave more
  hits to retrieve; a work limit can stop a page without returning any hit.
- `reachedEnd` means traversal reached the end of the retained snapshot.
  `exhaustive` additionally requires no coverage gaps across the continuation
  chain. Oversized logical lines are skipped, not regex-tested against a
  misleading prefix. Regex evaluation runs in a request-local isolate; an
  evaluation that times out leaves that line unsearched. `unsearchedLongLines`
  and `regexTimeouts` report those gaps cumulatively.
- `contextIncomplete` means a limit cut short requested after-context. Fewer
  context lines at the actual end of a pipe are not incomplete context. Context
  is distinct from match coverage.

For example, `reachedEnd: true` with `unsearchedLongLines: 1` cannot rule out a
match on the skipped line. Even an exhaustive chain with zero hits says nothing
about output never committed or whether the command succeeded.

## Continuation

An opaque cursor belongs to this Session, Run/invocation, query options,
pattern and capture snapshot. It carries no read authority and starts no
persistent search job. Following successive cursors neither skips nor repeats
admitted matching lines. Context can repeat or become a hit on the next page;
do not count every returned line as a new match. Each response still consumes
ordinary model context.

Malformed, tampered or unrelated cursors fail explicitly, as do cursors for a
changed snapshot. Replacing the Command backend invalidates its old cursors
without deleting the transcript. Start a **fresh search without the cursor**
using the original capture reference; do not rerun the command. If the result
says `continuation: unavailableModelResultLimit`, the next cursor was too large
to send to the model and was omitted whole. That is not `reachedEnd`. Try a
fresh search with less context or a more selective pattern.

## Where to change or verify

- **Lines, coverage gaps or cursor validity:** [CommandOutputSearch](lib/src/command_output_search.dart) owns the scan, regex isolation, bounds and authenticated cursor. Its [storage-backed tests](test/command_output_search_test.dart) exercise interleaved pipes, skipped lines, continuation and corrupt captures.
- **What the model sends or sees:** the [tool adapter](lib/src/command_output_search_tool.dart) owns the schema, effect and bounded result. Its [semantic tests](test/command_output_search_tool_test.dart) distinguish domain failures from no matches and cover cursors omitted for the model budget. The [hosted search test](packages/frontend/test/desktop/remote_command_output_search_test.dart) follows a scripted model recovering omitted diagnostics without rerunning the process.
- **Provider retirement versus Command replacement:** the [backend entrypoint](packages/backend/bin/command_tools_backend.dart) binds one search engine to the generation. The [remote model-tool interaction test](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart) searches historical output without the Environment and checks that an old cursor fails on a replacement Command backend.
