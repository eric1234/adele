# Agent tooling direction

Role: Reviewed technical direction for the stock development agent, not a fixed tool catalog or public API.

Use this guide to decide which operations the model should call and what an
execution should expose to a person or to the next model turn. For *when*
several operations may run or wake a Run, see [asynchronous execution](asynchronous-execution.md).
For *who* might contribute them, see [stock plugin topology](stock-plugin-topology.md).

## When to promote an operation

Command execution is the general-purpose escape hatch. With the right programs
in its Environment, an agent can search source, script a transformation, inspect
an unfamiliar SCM, run a build or download a dependency without ADELE knowing
each workflow in advance. A dedicated tool need not make something *possible*
that a command cannot do. It should make an important operation *better*.

Consider finding a declaration. A model could construct a command for the local
shell, quote a pattern and path for its dialect, and parse the output. A search
tool can instead distinguish the pattern from the scope, return paths and line
numbers, and say whether its results cover the scope. The host can authorize a
source read and show navigable matches rather than infer intent from terminal
text. The same operation makes sense in a remote Environment with neither a
local checkout nor the model's preferred search executable.

Promote frequent work, or work where precision, determinism, permission,
portability or inspectability pays for the interface. Count the costs on both
sides: a schema, policy, presentation and tests to maintain, but also tool
definitions consuming model context and more near-equivalent choices per turn.
One bounded file read with an optional range earns its place more readily than
separate whole-file, head, tail and range tools. Leave uncommon operations to
commands or optional plugins until a real workflow justifies promotion.

## Stock tool layers

These layers describe which operations are worth promoting, not implementation
stages or kernel responsibilities:

- **General execution.** `run_command` projects Environment process execution.
  Prefer direct argv for a program: `git` with `["diff", "--", "some file.dart"]`
  needs no shell quoting. A pipeline genuinely needs shell syntax. It belongs
  in the explicit shell form of the **same tool**, with verbatim text for the
  captured Environment's advertised interpreter and dialect. Do not infer a
  shell from punctuation in arguments or substitute a host shell if the
  Environment lacks one. See [Command Tools](../../plugins/command_tools/README.md#execution-forms)
  for the two forms, relative working directory and timeout.
- **Structured source work.** Directory listings, path discovery, content
  search, ranged reads and localized edits cover common inspection and change
  without forcing the model to program a shell. Distinguish finding a *path*
  from finding text *in a file*, and a bounded snippet from an observed file
  revision. See [Search Tools](../../plugins/search_tools/README.md) and
  [Filesystem Tools](../../plugins/filesystem_tools/README.md) for actual names,
  bounds, coverage and mutation grammar. Move/copy, directory creation and
  unusual metadata changes need not each become stock tools.
- **Specialized integrations.** Language intelligence, SCM-aware review, web or
  browser access, structured test diagnostics, external/MCP tools, child
  Sessions and plugin-owned document editing are candidates, not a next-tier
  checklist. Choose tools around their domain rather than expose every internal
  service to the model.

The tool is a projection, not the substrate. A source reader and a source
editor can both consume authorized Environment file services without one
calling the other's model tool. An external tool can be contributed without
becoming an ADELE Capability. Neither a path nor an Environment ID supplied by
the model grants access. Use the [tool materialization boundary](../architecture/execution-model/tools-and-authorization.md#identity-and-materialization)
and the [Session's Environment association](../architecture/product-model.md#session-and-environment-authority),
not assumptions about Git, containers or host-local paths.

### Mutating observed source

Express a localized change as a patch against the content the caller actually
observed. If a one-line read of `lib/retry.dart` yielded revision R, the
precondition for changing that line is **the file is still at R**, not merely
that the line can still be found. A change elsewhere in the file can invalidate
the reasoning behind the edit. The tool owns the patch language; the provider
enforces the conditional replacement using the **original opaque revision**
(like HTTP `If-Match`). On conflict, reread and reassess the edit, not just its
token. [Saving a source document](../product/development-workflow/review-and-source.md#save-and-handle-outside-edits)
has the same stale-observation problem.

Create has a different precondition: the target must be absent. Delete needs
the observed revision. Whole-file replacement might be useful for generated
content, but it too should name the revision it replaces; an ambiguous
create-or-overwrite `write_file` loses that distinction. Prefer coordination
that rejects stale writes between ADELE callers and refuses *detected* outside
changes. A local filesystem cannot portably promise an atomic compare-and-swap
against every unrelated writer. Revision representation and coordination are
provider choices; neither a permanent model patch grammar nor a multi-file
transaction follows from this design. See the [Environment file contract](../../packages/environment/README.md#files-and-authority).

### Authorizing the effect

A tool's declared effect class, its description of *this invocation's* targets,
the host's policy/approval decision and actual isolation answer different
questions. A patch can describe a mutation of one known file. Both direct argv
and shell commands are uncertain process execution: even a build script can
spawn processes, read credentials, use the network or change external state.
Command classification can help explain a request; it cannot prove its complete
effects. An Environment-relative working directory is not an OS sandbox, and
approval does not waive a revision check. See [tools and authorization](../architecture/execution-model/tools-and-authorization.md)
for per-invocation decisions, and [Git process supervision](../../plugins/git/processes.md)
for what a local provider can actually confine.

## Observing a foreground command

**Model-synchronous does not mean invisible until exit.** After authorization,
a build can run for minutes before the model gets its correlated tool result.
During those minutes the user should see the build start, inspect its status
and follow its output. A started tool execution admits progress before one
[terminal outcome](../architecture/execution-model/tools-and-authorization.md#execution-outcomes-and-uncertainty).
A test runner exiting with code 1 is a process result, not by itself a failure
to execute the tool. Conversely, a known exit code doesn't prove all output
was captured.

Treat a command as one inspectable occurrence: its originating Session, Run
and ToolInvocation identify the command, Environment, program/argv or script,
working directory, timing, progress and eventual termination. Two identical
commands are two occurrences. Command-specific records do not require a second,
kernel-wide execution-attempt identity. Keep projections of each occurrence
separate:

| Consumer | What it needs from the same build |
| --- | --- |
| Chat | A compact, grouped activity such as “Running tests”, updated in place rather than appending a message for each chunk. |
| Inspection | On demand, the command, status, elapsed time and a bounded recent **rendered** view, then the reported exit or failure. |
| Expanded Console | A read-only view of the original invocation's retained/live output. Opening it never reruns the command. |
| Model | A bounded result with termination, relevant output and truncation information; a reference can support [recovering an omitted diagnostic](../../plugins/command_tools/retained-output-search.md). |

These consumers need different budgets. A build can emit tens of megabytes
without requiring the whole transcript in RAM, the Run journal or model context.
Observe chunks as they arrive, including partial lines; retain their observed
order and stdout/stderr provenance where available. Two pipes do not establish
a total order of the child's writes. Incremental retention permits replay and
bounded live readers, even if the model sees only a small preview. A preview
limit is not a retention policy. [Transcript capture](../../plugins/command_tools/capture.md)
and [Command Output](../../plugins/command_tools/output-presentation.md) describe
the stock implementation, not a required storage layout for other tools.

Specialize results as well as views. For a read, Inspection can lead to source;
for a change, to a Diff; for a search, to navigable hits; for an external tool,
to its plugin's own presentation. Rich host results may include structured
facts, references or truncation metadata without putting all of them in the
model reply. If no rich presenter is available, retain the basic activity facts
without disrupting execution. See [stock activity UX](../product/development-workflow/activity-and-console.md#activity-in-chat)
and [semantic presentation roles](../architecture/plugin-system/presentation.md#activity-inspection),
not a fixed right or bottom panel API.

## Command output and interactive shells

An agent command belongs to a Run in a Session and *executes against* an
Environment. Its read-only output does not become an Environment terminal
because it opens in the Console. A user-created interactive shell belongs to the
Environment: Sessions sharing that Environment can revisit the same shell; a
Session in another Environment sees its own resources. Neither a model tool nor
a parent Terminal tab is necessary to present command output. The host's [shared
Console](../architecture/plugin-system/presentation.md#shared-console) composes
independent contributions; [Terminal](../../plugins/terminal/README.md) supplies
interactive shells, not the panel. Closing an output view does not stop capture.

Both kinds of content benefit from a terminal emulator, such as an xterm-family
renderer. A progress meter might write `10%\r50%\r100%` without a newline;
cursor movement, erasure and color state may depend on an earlier chunk. The
visible tail is **parser state**, not the last N strings with ANSI styling
applied. A read-only view can maintain bounded terminal state or replay retained
output; the best tradeoff between memory and reconstruction time need not be
fixed for every view. Rendering control sequences requires no input channel to
the process.

### Pipes or a PTY?

A pseudo-terminal (PTY) changes what the *child* does. It may flush progress
sooner, use color and choose terminal-aware formatting. That can make long agent
commands substantially easier for a person to follow. It can also start a
pager, prompt for input, merge stdout and stderr, or repaint a progress meter
that would have been one clean diagnostic in CI. Pipes give cleaner automation
semantics and separate streams; their output can still use terminal rendering.

Aim to support both modes. Experiment with PTY-backed **agent** execution on
real workloads before choosing a default; the usefulness of a PTY for a
user's shell does not settle that question. For the current distinction
between foreground command pipes and an interactive PTY, see [Environment
processes](../../packages/environment/README.md#direct-foreground-execution) and
the [Git process guide](../../plugins/git/processes.md).

## Plans, progress and user input

Choose the owner before adding a workflow tool. A **Task** is the user's durable
unit of development work. A **Plan** is substantive plugin-owned content: a
Requirements workflow might refine a request, a Plan workflow produce a Markdown
plan from it, and a Code workflow implement it. That calls for tools suited to
the Plan document and Draft Request, not a universal `update_plan` or core
`Artifact`. **Session work items** are mutable operational state: “reproduce
failure” may be complete, “fix resolver” underway and “add regression test” not
started. A replaceable TODO/Progress plugin could expose structured updates;
the exact operations are open. Even if it tracks estimates or weights, a
precise-looking completion percentage would mislead. Sessions in one Task need
not share a TODO list. See [Session Progress and Plan](../product/development-workflow/activity-and-console.md#session-progress-and-plan).

When progress depends on a person, model the dependency as an explicit **Run
interruption**, not a blocking Environment `ask_user()` RPC. The model interface
may look tool-like, but the Session should expose a resolvable request and the
Run should wait. A choice, free-form answer, confirmation or notice that an
external action finished is not automatically a tool approval. [Approval and
resume](../architecture/execution-model/tools-and-authorization.md#run-interruptions)
already have specific authority semantics. General elicitation's schema,
lifetime, simultaneous requests, cancellation and relationship to ordinary
strategy-owned input remain open.
