# Terminal

In a Session, choose **New Terminal** from the Console **+** menu or the
[Command Palette](../../app/README.md#command-palette). The palette works even
when the Console is hidden: it reveals the Console and invokes the **same
creation action** as the menu. Both open a new, numbered tab in the admitted
Session's canonical Environment, never a Task-primary fallback. Without a
presented canonical Session the Command is hidden; if the Session's Environment
association or Console visibility is unavailable or the action is already pending,
it is disabled. Use **Toggle Console** to revisit an eligible shell without
starting a new one.

Terminal supplies interactive content and its title and close policy. It has no
backend or model tool. The [frontend](packages/frontend/README.md) requests the
provider's default interactive shell. It cannot choose the Environment,
executable or working directory, or obtain a process handle. For launch
problems, see the
[Environment terminal contract](../../packages/environment/README.md#interactive-terminals)
and [Git PTY prerequisites and shell behavior](../git/processes.md#interactive-terminals).
To inspect a `run_command` invocation instead, open its read-only
[Command Output](../command_tools/output-presentation.md).

## Terminal policy

- **Switching views:** Hiding the Console, changing tabs or visiting Task Browser
  does not stop the shell or its output. Sessions sharing the Environment can
  revisit the same resource. A newly mounted view gets fresh surface access,
  not a second shell. Restart does not restore terminals.
- **Reading the tab:** `Terminal N` is the fallback title. A usable process title
  can replace it even while hidden. Treat it as untrusted display text, not an
  indication of activity, exit or cleanup.
- **Closing a live tab:** An opening or running shell may have work in progress,
  even at an idle-looking prompt. Decline confirmation to keep it running;
  confirm to remove the tab and request cleanup. A cleanup failure or timeout
  produces a warning, not proof that the process stopped.
- **Automatic removal:** Requires actual shell exit (including nonzero exit)
  **and** successful cleanup. A disconnect, stream EOF or explicit close is not
  exit evidence. A launch failure or disconnection leaves the tab for inspection.
  A proven failure before any terminal request, with cleanup settled successfully,
  needs no dismissal confirmation; uncertain termination does.

The [stock descriptors](../../tools/stock_frontend_descriptors.dart) bind both
creation routes to `newTerminal`. For the policy values and `buildTerminal`
entrypoint, see the [Terminal frontend source](packages/frontend/lib/terminal_frontend.dart);
for tab hosting and forced cleanup, see the [shared Console](../../docs/architecture/plugin-system/presentation.md#shared-console).

## Validation

The [hosted Terminal policy test](packages/frontend/test/desktop/prepared_terminal_host_test.dart)
runs the stock compiled frontend with native resource hosting and a gated fake
Environment provider. It checks which Environment receives the default-shell
request, shared numbering, declined versus accepted close, and hidden title and
exit changes while cleanup is pending. It does not launch a shell. After
[bootstrap with the native test prerequisites](../../docs/development/testing/native.md),
run the hosted file or the complete frontend target from the repository root:

```sh
(cd plugins/terminal/packages/frontend && \
  flutter test --no-pub --concurrency 1 test/desktop/prepared_terminal_host_test.dart)
dart tools/adele.dart test --target terminal_frontend
```

Use the [desktop Console tests](../../app/test/prepared_console_host_test.dart)
for generic admission and cleanup. For real Git PTYs through the palette and
**+** menu, or alongside read-only Command Output, use the
[normal workbench interaction](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
(`adele_plugin_interactions`), not the frontend target.
