# Command Output

To inspect a `run_command` invocation, open its activity in Chat. To read beyond
the live preview, choose **Show more** in Inspection, not **New Terminal** in
the Console. Command Output displays retained stdout and stderr; it doesn't
attach to a shell. This applies to direct commands and shell scripts alike.

| Surface | What to expect |
| --- | --- |
| Compact activity | A bounded summary of the program and its individual arguments, or of the shell script. Once an outcome is recorded, a label above the summary distinguishes tool decisions or failures from process exits and timeouts, and flags unconfirmed capture. No transcript reader or terminal projection is created. |
| Rich Inspection | Shows the direct argv entries or multiline shell text, working directory, timeout and reported outcome. Display escapes distinguish control characters from literal text; they don't change the command or its captured output. Shell interpreter and dialect appear only when reported. A small read-only preview follows recent output, even while text is selected. |
| Expanded Console | **Show more** opens a separate reader for the original Session, Run and tool invocation. Repeating it within the same contribution generation and Session focuses the existing tab without resetting its position. Identical command text in another invocation opens a different tab. |

Inspection watches the original invocation **before paging**. Open it while a
command is waiting for approval and it can report no admitted capture; leave it
open and it observes admission without a manual refresh. Open a historical
activity after settlement and it reads the same retained evidence. Read the tool
status separately from the capture: prepared or denied is not an empty transcript,
a completed capture can contain no output or have a nonzero exit, and a failed
or interrupted capture can still offer **Show more** for its committed prefix.
A reader failure is not evidence that capture failed. Normal output comes from
the transcript, not from the model's bounded head/tail preview.

Neither reader executes, approves, reruns or sends input to a command. The host
supplies any approval controls for the pending invocation. Opening the card does
not open the Console; closing the card leaves its output tab alone. Closing the
tab needs no process confirmation, cancels no execution or capture, and deletes
no history. Tabs are
eligible only in their originating Session, unlike [interactive Terminal](../terminal/README.md).
If the exact Command backend becomes unavailable, the reader does not switch to
a replacement. Close and reopen to try fresh permitted access; reading retained
output doesn't need the original Environment provider.

## Replay and history

In the expanded tab, scroll away or select text to freeze the displayed region
immediately, even if a read is in flight. The reader still observes new committed
output, and the Inspection preview keeps following independently. There are two
ways to read older output:

- **Paused live tail:** scroll back to the rendered end to resume following from
  the exact text already displayed.
- **Historical window:** **Beginning**, **Earlier**, **Middle** and **Later**
  let you read beyond ordinary scrollback. Scrolling to a window's local bottom
  does not resume following. Use **Follow output** to catch up. **Middle**
  uses the rendered extent this reader has seen, not a guessed file offset.

Each reader has its own native parser and viewport. A fresh parser needs the
prefix from the beginning: a tail alone can start halfway through a control
sequence or miss an earlier cursor movement. Feed chunks in recorded order;
advance only by the text the projection accepts, including part of a chunk.
There's no need to wait for a newline or command completion. Replay is
incremental and cancellable. Keep reconstruction hidden until the target prefix
and viewport have settled; a following reader reveals a finite initial prefix,
then catches up with newer output.

**Warm tab switch:** while the expanded reader stays resident in the same
Session Console, it keeps its watch, parser and position. Reselecting it needs
no replay; a following hidden reader can consume new output, while one paused
in history stays put. Hidden controls cannot act, and reselection does not
revive old callbacks.

**Cold return:** hiding the Console, Session departure or eviction releases
the reader, not the retained transcript. A surviving tab restores bounded
reading intent and a native checkpoint of accepted text extent and scroll
position. Hiding the tab mid-seek saves the intended destination, not just
replay progress. The retired view cannot overwrite the new view's checkpoint.
Cold restoration and historical seeks cost time proportional to the prefix;
the checkpoint is not a durable emulator image.

For changes to these behaviors, start with the [activity presenters](packages/frontend/lib/command_tools_frontend.dart)
or the [output reader](packages/frontend/lib/command_output_view.dart). The
[UI bridge guide](../../packages/ui/README.md#show-a-terminal-or-read-only-output)
defines projection access; the [shared Console](../../docs/architecture/plugin-system/presentation.md#shared-console)
defines residency and interaction lifetime.

## Validation

- **Change a summary or card:** the [compiled presenter tests](packages/frontend/test/command_tools_inspection_frontend_eval_test.dart)
  check argument boundaries, display escaping and reported outcomes. The
  [compiled reader tests](packages/frontend/test/command_output_frontend_eval_test.dart)
  cover admission after absence, exact **Show more** identity, replay and follow.
- **Diagnose warm/cold behavior:** the [hosted native projection test](packages/frontend/test/desktop/prepared_command_output_host_test.dart)
  mounts the compiled stock reader in the Workbench Console. A fixture backend
  gates page reads so the test can distinguish a retained parser from a replay,
  and check scroll/selection checkpoints, stale controls and sibling isolation.
  It uses neither the Terminal plugin nor the stock Command backend.
- **Test coexistence:** the [Console residency interaction](../../app/plugin_interactions_test/console/prepared_console_residency_interaction_test.dart)
  keeps stock Terminal live across reader retirement. The [normal workbench suite](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
  covers a real Git PTY alongside foreground Command capture and independent
  Inspection/Console readers (`adele_plugin_interactions`).

After [bootstrap with the native test prerequisites](../../docs/development/testing/native.md),
run the hosted file or the complete frontend target from the repository root:

```sh
(cd plugins/command_tools/packages/frontend && \
  flutter test --no-pub --concurrency 1 test/desktop/prepared_command_output_host_test.dart)
dart tools/adele.dart test --target command_tools_frontend
```
