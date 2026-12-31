# Command Tools

Use `run_command` to run a foreground process in the current Session's
Environment. Use `search_command_output` to recover text from a retained
invocation without running it again. Command Tools owns the arguments, capture
of decoded stdout/stderr, search, and read-only presentations. The Environment
provider runs the process; the host captures the binding and admits execution.

Both tools report `null` filesystem scope. `run_command` targets the Environment
for process execution, even when a working directory is specified.
`search_command_output` targets a retained transcript for `resourceInspection`,
not a workspace file.

| Task | Start here |
| --- | --- |
| Call a program or submit a shell script | [Execution forms](#execution-forms) |
| Change how output is appended or retained | [Transcript capture and storage](capture.md) |
| Read an invocation or follow new chunks | [Passive reads and watching](capture.md#passive-reads-and-watching) |
| Diagnose a timeout, missing output or lost write acknowledgement | [Read the outcome](#read-the-outcome), then [capture failure and settlement](capture.md#failure-and-settlement) |
| Recover omitted lines, assess coverage or troubleshoot a stale cursor | [Search retained command output](retained-output-search.md), [coverage](retained-output-search.md#coverage) or [continuation](retained-output-search.md#continuation) |
| Inspect live output, open an expanded tab or diagnose cold replay | [Command output presentation](output-presentation.md) or [replay and history](output-presentation.md#replay-and-history) |
| Choose a test for a change | [Focused validation](#focused-validation) |

## Execution forms

**Direct:** pass the executable and its arguments separately. For example, to
check a diff from the Environment root:

```json
{"program":"git","arguments":["diff","--check"],"workingDirectory":"","timeoutSeconds":30}
```

Each argument is one literal, ordered string, including spaces, `|` or `$`.
Command Tools never splits a command line, expands variables, or infers shell
syntax from those strings. If a [file operation](../filesystem_tools/README.md)
or [file search](../search_tools/README.md) already does the job, prefer that
narrower tool.

**Shell:** check the interpreter and dialect in the materialized tool
description. For example, use a pipeline to count tracked Dart files:

```json
{"shellCommand":"git ls-files -- '*.dart' | wc -l","timeoutSeconds":30}
```

Choose exactly one form. With `shellCommand`, omit `program` and `arguments`
(even `[]`). The script, including its whitespace and quoting, reaches the
provider verbatim; no script options are added. The **captured Environment**
selects the interpreter and dialect, not the model or the host OS. An explicit
`shell_unavailable` at discovery leaves a direct-only tool; unexpected
discovery errors fail materialization. If the selected profile changes later,
the materialized tool cannot refresh it, substitute another shell, or retry
the script. Obtain a fresh description and reassess the script for that dialect.
For provider selection and native cleanup see [Git processes](../git/processes.md#noninteractive-shell-commands).

Both forms run in an Environment-relative `workingDirectory` (omitted or empty
means the root). For a long build or test, choose a supported foreground
`timeoutSeconds`. Do not detach a process or redirect it to a temporary log
merely to evade the timeout or ordinary capture. The [tool declaration and
validator](lib/command_tools_plugin.dart) own the exact fields, defaults and
bounds. The schema is an ordinary object so model providers need not support a
root-level union; semantic validation enforces the exclusive choice.

Changing form does not change the tool identity or its **uncertain
`processExecution`** effect: a program or script may do more than its text
suggests. Neither form takes an Environment selector, shell profile ID,
arbitrary environment overrides or a generic process handle. Materialization,
validation and effect description never run the process. Only admitted
execution gets the [operation-scoped grant](../../docs/architecture/contracts-and-capabilities/operation-authority.md#remote-model-tools);
[policy composition and approval](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition)
belong to the host, not the command parser.

## Read the outcome

Check termination and exit code **before** reporting that a build or test
passed. A nonzero exit or `timedOut` can be a successfully settled tool
invocation with complete capture. For shell commands the exit code is the
interpreter's, not a verdict on every pipeline stage. Conversely, even a known
zero exit does not prove output was completely retained.

To shorten only the model reply, set `previewTailLines` (for example, `5` for
the last five lines of each stream or `0` for status only) or `previewHeadLines`
for the first lines. Setting either defaults the other to zero. This leaves live
output and capture intact, unlike piping the command through `tail`. Without
either count, complete zero exits get a smaller preview than diagnostics.
Shortened previews report how many UTF-16 code units of observed output were
omitted per stream, in the gap or in the status for a head-only or tail-only view.
Check capture status and use the returned
Run/invocation reference to [search the committed output](retained-output-search.md),
not another `run_command`. For a stalled pipe or timeout during delivery, see
the [foreground contract](../../packages/environment/README.md#direct-foreground-execution)
and [Git provider supervision](../git/processes.md#direct-foreground-execution).
For an unacknowledged append or seal, use the [capture recovery guide](capture.md#failure-and-settlement).

## Implementation entrypoints

The [backend adapter](packages/backend/lib/command_tools_backend.dart) uses the
[root semantic registration](lib/command_tools_plugin.dart) rather than
defining another tool schema. The [stock backend entrypoint](packages/backend/bin/command_tools_backend.dart)
binds transcript storage and exposes separate command and search contributions.
Command materialization uses the shell profile when available. Search requires
retained storage but no Environment service. See the [desktop host map](../../app/README.md#orchestration-hosting)
for composition and the [public model-tool guide](../../packages/model_tool/README.md#remote-materialization)
for the remote boundary.

**Embedding the native plugin is different.** Supply a `CommandTranscriptStore`
to `CommandToolsPlugin`: without it a command can be described but execution
fails before launch. Native `activate` contributes Run Command, direct-only by
default; opt into shell discovery with `enableShell: true` and register retained
search separately with `activateSearch`. These fixture/embedding choices are
not the stock backend's defaults.

## Focused validation

| What changed? | Where to check |
| --- | --- |
| Argument forms, profile drift, preview, timeout or process settlement | [Root semantic tests](test/command_tools_plugin_test.dart); [process outcome validator](lib/src/process_outcome.dart). The capture and search guides link their own writer/reader and coverage tests. |
| Prepared backend routing or operation authority | [Backend adapter](packages/backend/test/command_tools_backend_test.dart), [entrypoint transport](packages/backend/test/command_tools_entrypoint_test.dart) and [AOT host integration](packages/backend/test/remote_command_host_integration_test.dart). For generic host binding checks use [desktop model-tool tests](../../app/test/core/remote_model_tool_host_test.dart). |
| Compact/rich presentation or expanded Console | [Frontend tests](packages/frontend/test/) distinguish compiled evaluator behavior from [hosted native projection and replay](packages/frontend/test/desktop/prepared_command_output_host_test.dart). The [generic Inspection fixture](../../app/test/tool_inspection_frontend_eval_test.dart) tests host presentation. |
| Stock plugins working together | [Command capture and Evaluator export](../../app/plugin_interactions_test/execution/command_output_capture_integration_test.dart), [Console residency with Terminal](../../app/plugin_interactions_test/console/prepared_console_residency_interaction_test.dart) and the [product workbench](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart). |

Use the [development testing guide](../../docs/development/testing.md) for
preparation and targeted runs, such as `dart tools/adele.dart test --target command_tools_plugin`
from the repository root. Only use the separate [opt-in live
validation case](../../docs/development/testing/live-providers.md#full-stack-api-key-tests)
when the question is whether a real model issues a direct validation command
after a patch; no provider account is needed for ordinary semantic tests.
