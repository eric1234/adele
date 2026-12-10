# Terminal

Role: Local stock plugin map

Terminal is a frontend-only stock console contribution, prepared as interpreted
EVC under `dev.adele.plugin.terminal`. Its
[`terminal_frontend`](packages/frontend/README.md) package depends on Flutter and
public UI APIs, not the app, a concrete Environment provider, or a PTY library in
production. The [build-side descriptors](../../tools/stock_frontend_descriptors.dart)
register `dev.adele.plugin.terminal.console` with the `New Terminal` creation action
and terminal content entrypoint, plus the stable semantic Command
`dev.adele.plugin.terminal.new-terminal` under registration
`dev.adele.plugin.terminal.command.new-terminal`. There is no Terminal backend or
model tool.

The host owns the shared tab strip, creation menu, selection, visibility,
confirmation, and forced cleanup. Terminal supplies independent content and its
policy, not a replacement console panel or nested tab system. The
[console architecture](../../docs/architecture/plugin-system/presentation.md#shared-console)
and [public UI contract](../../packages/ui/README.md#shared-console) define that
boundary; the [app map](../../app/README.md#session-console) locates native hosting.

## Terminal policy

The Command Palette and Console `+` menu invoke the same exact creation action
and `newTerminal` operation, sharing numbering, policy, and resource ownership.
The Command is hidden without a presented canonical Session, disabled when its
canonical Environment association is unavailable or that exact action is pending,
and otherwise enabled even when the console is collapsed. Invocation reveals the
console before admission and selects the created terminal through normal Console
behavior. Retiring the Console contribution also retires its dependent Command;
retiring only the Command leaves the `+` action usable. The descriptor grants no
new Session/Environment access and carries no independent label or entrypoint.

`newTerminal` asks the host to create a default interactive shell in the admitted
Session's canonical Environment association, never a Task-primary fallback. The
host captures that scope; the frontend cannot choose an Environment, executable,
working directory, or process handle. Shell selection and normal interactive
startup belong to the [Environment contract](../../packages/environment/README.md#interactive-terminals)
and [Git provider](../git/processes.md#interactive-terminals), not Terminal.

The action supplies a fallback label, conservative live-close message, title-follow
policy, and actual-exit removal policy. Native hosting copies validated values out
of that short-lived EVC operation. They survive hidden/unmounted views without
retaining evaluator callbacks. Each later `buildTerminal` gets fresh revocable
surface access to the same runtime-owned resource.

- Fallback titles are `Terminal N`. A usable normalized process title replaces
  the fallback, including while hidden. Title text is untrusted display metadata,
  not identity, shell activity, completion, or cleanup evidence. Host chrome shows
  lifecycle status separately from that title.
- Opening and live shells require confirmation because activity is unknown; an
  idle-looking screen is not proof that closing is harmless.
- Automatic removal requires actual shell exit **and** settled successful cleanup.
  Nonzero exit is still exit. EOF, disconnect, explicit closure, and title changes
  are not substitutes for that evidence.
- Launch failures and disconnections remain visible rather than auto-removing.
  A proven failure before any terminal request needs no close confirmation;
  uncertain termination or cleanup failure receives conservative dismissal advice.
- User-confirmed close requests resource cleanup. Failure or bounded cleanup
  timeout removes the tab with a safe warning, not a claim of successful process
  termination. Host close and contribution retirement force cleanup without a
  plugin veto or a mounted view.

Hiding the console, changing tabs, or visiting Task Browser does not stop output,
title observation, or resource lifetime. Task Browser exposes no console panel,
toggle, or creation actions. Sessions sharing the Environment can revisit the same
resources with fresh view access. Restart restores neither terminals nor console
state.

## Validation

The [hosted Terminal policy suite](packages/frontend/test/desktop/prepared_terminal_host_test.dart)
installs the stock Terminal EVC with a gated fake Environment provider. It checks
that the Command and Console action share numbering and request the default shell
in the Session's canonical Environment. Declining close preserves write access;
accepting releases the owner once. A hidden tab follows title changes and remains
until exit cleanup succeeds. No shell or Git PTY runs in this fixture.

After bootstrap, run the hosted file or the complete frontend target from the
repository root:

```sh
(cd plugins/terminal/packages/frontend && \
  flutter test --no-pub --concurrency 1 test/desktop/prepared_terminal_host_test.dart)
dart tools/adele.dart test --target terminal_frontend
```

[Command Output](../command_tools/README.md) is a read-only projection, not a
Terminal child. The [Console residency interaction](../../app/plugin_interactions_test/console/prepared_console_residency_interaction_test.dart)
checks that the stock Terminal stays live when resident Command readers lose
their Session presentation or exact backend. Use the [normal product workbench](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart)
for real Git PTYs alongside foreground Command capture (T3b) and for the stock
palette/`+` path through Session navigation and shutdown (T2). Generic host
admission and cleanup remain in the [desktop Console tests](../../app/test/prepared_console_host_test.dart).
