# Command transcript capture

Command Tools retains the decoded stdout and stderr of `run_command`. This is
not the original bytes, a terminal screen, or a second [Run journal](../../docs/architecture/execution-model/evidence.md#observations-and-activity).
The tool returns a bounded head/tail preview per stream; it does not send the raw stream
as model-visible progress or generic Run activity. A truncated preview can have
a complete transcript. To recover a diagnostic omitted from the preview, use
[retained-output search](retained-output-search.md).

## What commits

Direct and shell execution use the original Session, Run and host-issued tool
invocation ID. Invocation IDs are Run-local; identical command text does not
identify a capture. The [backend entrypoint](packages/backend/bin/command_tools_backend.dart)
binds Project storage for the Command Tools generation, separately from the
invocation's authority to run a process. Native callers must supply a
`CommandTranscriptStore`; there is no default in-memory capture.

Before listening to the lazy process stream, Command Tools ensures the schema
and waits for storage to acknowledge a new, unique capture header. A duplicate
cannot launch a second process or change the first capture. Validation,
description, denied approval and passive reads create no capture rows.

The writer appends received text immediately, even a partial line from a
command that is still running. Each bounded transaction inserts chunks and
advances the header's extent together, conditional on the writer's last
acknowledged position and version. The writer awaits that commit before
notifying readers or taking more output. Chunks have stable one-based positions
and retain their `stdout` or `stderr` provenance. Positions record the order in
which the plugin observed the two pipes, not a guarantee about when the process
wrote to each. Bounded writes and paged reads do not require either side to
keep the growing transcript in memory.

Capture requests [`durableOrTemporary` Project storage](../../packages/project_storage/README.md#service).
A durable Project retains committed output across reopen. Only an explicitly
volatile Project uses temporary on-disk storage: it survives backend replacement
within the live Project, not Project disposal. A durable storage failure is an
error, never a switch to temporary storage or memory.

## Passive reads and watching

Use the plugin-owned [CommandOutputService](packages/contract/lib/command_tools_contract.dart)
with the exact Session, Run and invocation from the activity being inspected.
`getState` distinguishes `absent` (no such capture) from an admitted capture
with `highWater: 0` (no committed chunks). Association and storage errors are
not absence. To follow a command:

1. Subscribe to `watch` **before paging**. It reports initial state, then
   coalesced changes to state and committed extent, not a stream of text events.
   Stay subscribed after `absent`: admission racing the initial read is still
   observable.
2. Start `readAfter` at cursor `0`. Consume each ascending page, then use the
   last consumed chunk's cursor as the exclusive start for the next page.
   Drain to the notified `highWater` and repeat as it advances. An empty page
   means there is nothing more to read **now**, not that the process finished.
3. Inspect state as well as extent and version. A seal can change state without
   adding text; a live failure can become visible without advancing the
   committed version. Pause or cancel the subscription when appropriate. Only
   this observer is affected; capture and other readers continue independently.

For history, `readBefore` with a null cursor starts at the current tail. Pages
are still ascending; pass the **first** returned cursor to continue backward.
A tail page is text, not a terminal checkpoint. Reading retained history needs
fresh permitted access to the compatible Command backend and Project storage,
not the former Environment or process grant.

## Failure and settlement

Inspect the **process outcome** and **capture state** separately. A nonzero exit
or `timedOut` can have a successful tool disposition and complete capture; a
timeout has no exit code. Conversely, even a known zero exit does not make
incompletely drained output complete. None of these facts settles the enclosing
Run. A recorded success does not guarantee the transcript is available now:
an unavailable backend is a read failure, not evidence of missing text.

- **Before launch:** a setup failure prevents the process from starting. If
  admission was not acknowledged, the tool does not publish a retained-output
  reference, even if the header actually committed.
- **After launch was admitted:** an append failure stops consumption and
  requests producer cleanup. Already-dispatched effects can be uncertain;
  cancellation does not undo them. A provider's domain failure is distinct
  from an infrastructure failure while saving output. Neither invalidates known
  termination and exit facts. The writer reports `complete`
  only after all admitted output commits, the provider reports complete output,
  and storage acknowledges the final seal.
- **After a lost acknowledgement:** the append or seal may have committed. The
  writer makes a best-effort failure mark conditional on its last acknowledged
  extent and version. If it cannot confirm that mark, live readers see failure.
  Readers on a fresh backend generation inspect what actually committed: they
  may see additional chunks or a complete seal. A still-`capturing` row without
  a writer is `interrupted` history, not a process to resume. Do not blindly retry the append, overwrite
  the row, or rerun the command to resolve uncertainty.

Backend close stops new admissions, detaches observers and requests cleanup of
active producers. Shutdown cannot extend revoked storage authority to finish a
write. Closing an Inspection card or output tab only detaches its reader.

## Where to change or verify

- **Append, paging or watching:** [CommandTranscriptStore and CommandCaptureWriter](lib/src/command_transcripts.dart) own the schema, transactions and notifications. The [transcript tests](test/command_transcripts_test.dart) exercise racing admission, bounded pages, paused readers and fresh reads after lost acknowledgements.
- **Timeout, incomplete capture or failed cleanup:** [Run Command execution](lib/command_tools_plugin.dart) and the [process-outcome validator](lib/src/process_outcome.dart) own tool settlement and failure diagnostics. Use the [semantic tests](test/command_tools_plugin_test.dart) for preview versus capture and the [remote host tests](packages/backend/test/remote_command_host_integration_test.dart) for cancellation and primary failure when producer cleanup stalls.
- **Durable reopen with real participants:** the [capture interaction test](../../app/plugin_interactions_test/execution/command_output_capture_integration_test.dart) follows output through the stock backend, an interpreted reader and a reopened Project.
