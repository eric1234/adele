# Running processes in a Git Worktree Environment

Choose by the I/O the caller needs: [direct argv](#direct-foreground-execution)
for streamed text, a [shell profile](#noninteractive-shell-commands) for shell
syntax, [buffered execution](#buffered-binary-processes) for complete bytes,
[observed system programs](#observed-system-programs) for streamed bytes, or
a [terminal](#interactive-terminals) for an interactive program. These run in
the selected live Worktree Environment on Linux x64. Permission to use one does
not grant another; see the [public Environment contract](../../packages/environment/README.md#use-the-narrow-grant)
for caller authority. Git owns native process lifetime, not Command policy or
Terminal presentation.

## Direct foreground execution

Pass the executable and ordered arguments separately. Operators in an argument
are literal; the provider does not parse a command line. Listening starts the
invocation and stdin is closed. Use `''` for the Environment root, which for a
nested Project source is the matching subdirectory of the linked checkout.
Unlike text-file access, the [cwd resolver](packages/backend/lib/src/worktree_environment.dart)
allows a directory symlink if its resolved target stays in that root. This
confines the **starting directory**, not the executable or what it can access.
Rechecking the path is not atomic with spawn.

For noninteractive commands, the [launch helpers](packages/backend/lib/src/foreground_process.dart)
check executable access and require util-linux `setsid` at `/usr/bin/setsid` or
`/bin/setsid`, not an arbitrary launcher from `PATH`. Starting `setsid` does
not prove its later `exec` succeeded: 126/127 can mean a handoff failure **or**
a real child exit code. The [process supervisor](packages/backend/lib/src/process_supervisor.dart)
targets the owned process group on leader exit,
timeout, stream cancellation or shutdown. Even a late native start remains
owned, but a detached descendant can escape. Cleanup does not roll back effects.

**If output stalls:** stdout and stderr are separate UTF-8 streams of partial
text. Malformed bytes are replaced; control characters and line endings are not
normalized. Per-pipe order is preserved, not a total order between OS writes.
Pausing the consumer pauses both pipe subscriptions. Already-admitted text is
bounded across both pipes per invocation. This is a queue limit, not a cap on
the transcript or total memory. Resume delivery before diagnosing a hung writer.

Require explicit completion, not just leader exit: both pipes must reach EOF and
queued text must be delivered. The wall-clock execution timeout ends at leader
exit. Subsequent idle and cumulative drain limits count time an unfinished pipe
can actually be read, not time spent waiting for downstream credit. An escaped
pipe holder, failed read, overflow or blocked delivery at timeout can leave
output incomplete. Inspect the failure's termination, exit code if known and
per-pipe truncation flags; do not treat received text as a complete result.
Cancellation and shutdown do not require the observer to resume.

## Child environment

User-command children receive an allowlist, not a copy of the backend environment.
It retains `PATH`, home/user variables, `SHELL`, locale, time zone, temporary
directories and selected XDG paths. `PWD` is the canonical cwd; `TERM` is `dumb`
for pipes and `xterm-256color` for PTYs. Inherited `ADELE_*`, `OPENAI_API_KEY`,
`GIT_*` and `SSH_AUTH_SOCK` are omitted to avoid accidental credential disclosure
and Git redirection. There is no per-request environment override. This is
hygiene, not a sandbox: same-user files, credential helpers, other processes and
the network can remain accessible. [Git placement](packages/backend/lib/src/git_process_environment.dart)
instead inherits the host environment minus selected Git routing variables.

## Observed system programs

For the [streamed byte contract](../../packages/environment/README.md#streamed-system-program-bytes),
Git checks `/usr/bin` then `/usr/local/bin` for a direct native installation,
never `PATH`, Project files, scripts or symlinks. The [probe](packages/backend/lib/src/system_program.dart)
runs from `/`. Both probe and payload receive only `LC_ALL=C`.

The payload defaults to the canonical Environment root. Full provider callers
can instead name a direct workspace, home or filesystem-root directory. Git
rejects symlinks and checks exclusions even in the hidden home prefix. Explicit
selections require `statx`; directory identity checks are best effort, not atomic
with launch. Ordinary command grants still use confined working directories.

The 30-second deadline includes the fresh probe, pauses and final validation.
[Stop](packages/backend/lib/src/system_program_stream.dart)
uses TERM then KILL if needed; ordinary group cleanup after exit is not stop evidence.

## Search discovery

`describeSearch` is a provider observation, not a user command. [Discovery](packages/backend/lib/src/search_discovery.dart)
uses the same installation rules for `rg`. The [process supervisor](packages/backend/lib/src/process_supervisor.dart)
launches ripgrep directly through `setsid` with provider-built arguments and only
`LC_ALL=C` in the environment. The [bounded probe](packages/backend/test/search_discovery_test.dart)
checks enumeration, exclusion and JSON flags with `--version` from `/`.
`discoverFiles`, `discoverScopedFiles`, `searchContent` and `searchExternalContent`
repeat it against the exact live binding and reject a stale profile. The 30-second deadline covers
revalidation through result settlement. No search operation needs the PTY helper.

Ripgrep includes hidden files but excludes `.git` in any case and does not
follow links. It owns `.gitignore`, `.ignore` and `.rgignore` precedence. The
[pathname matcher](packages/backend/lib/src/search_files.dart) narrows its NUL-delimited
output. Content search uses ripgrep's standard case-sensitive, line-oriented
regex engine and native binary detection. The [JSON reader](packages/backend/lib/src/search_content.dart)
keeps one snippet per matching line and, on request, nearby nonmatching lines
from the same traversal. Invalid UTF-8 in display text is replaced;
unrepresentable paths, diagnostics and events over 2 MiB fail the call. This is
not a file-size limit. Searches retain the first eligible hits in traversal
order up to the requested limit, stop on the next eligible hit and sort the
retained results. The snippet budget never displaces hits.

Git inspects the literal target before choosing the traversal and ignore root:

- Workspace discovery and content search walk from the Environment root, even
  for a narrower scope. Ancestor rules can exclude the scope itself.
- [External discovery and content search](../../packages/environment/README.md#scoped-searches)
  start directly in a home or absolute directory, even inside a checkout.
  `~/pkg/lib` uses local and nested rules, not rules from `~/pkg`. `~/` and `/`
  explicitly select the backend's captured home and filesystem root.
- For one external file, content search walks its direct parent. `~/pkg/lib/a.dart`
  starts in `~/pkg/lib` and excludes every sibling. The parent's ignores and
  native binary detection still apply. An ignored file can yield no matches;
  ripgrep still compiles the regex.

Git inspects sibling names and builds anchored, escaped negative globs along a
workspace scope or beside an external file. Content search always uses
`-e <pattern> -- .`: explicit file arguments or positive globs could override
ignores or change binary handling. Unrepresentable filters or more than 2,048
exclusions or 64 KiB of generated arguments fail rather than widening the search.
Search chooses its own traversal root independently of ordinary command access.
Returned paths include the directory prefix relative to the requested origin
exactly once, never an expanded home prefix.

Git rejects symlink components, `.git` scopes and out-of-scope results. It
rechecks the direct scope even on an empty result and checks retained files
and the extra hit as direct regular files without reading their contents.
Path and metadata checks are not atomic with spawn or traversal: concurrent
replacement can escape detection, and a directory change can invalidate a walk.

Git worktrees provide independent working copies, [not OS isolation](../../docs/architecture/product-model.md#environment).
Scope limits matching. Ripgrep may open ignore metadata outside the scope even
with `--no-ignore-parent`.
Native diagnostics or timeouts fail the operation. `includeIgnored` disables
ignore processing, not Git metadata exclusion.

## Noninteractive shell commands

1. Use `describeShell` on the intended Environment. Git resolves its generation's
   snapshotted `SHELL` as **one executable**, not a command line. Relative paths
   and relative `PATH` entries resolve from the Environment root, not the requested
   command cwd. Only an absent `SHELL` selects `/bin/sh`.
2. Check the reported dialect before constructing shell syntax. The
   [shell resolver](packages/backend/lib/src/shell_process.dart) recognizes native
   x64 sh/dash, Bash, Zsh and Korn shell variants; a supported target invoked
   as `sh` keeps sh mode. An empty preference, script wrapper, unknown interpreter
   or missing executable loader fails with `shell_unavailable`, without substitution.
3. Pass `expectedProfileId` and verbatim command text to `runShellCommand`.
   Git revalidates the selection before passing the text as one `-c` argument.
   On `shell_profile_changed`, describe again and reassess the command for that
   interpreter. The ID binds observable executable metadata, Environment and
   generation; it is not authorization or an atomic check against replacement.

This is a fresh non-login shell on foreground pipes, not a PTY or persistent
shell state. Discovery does not run startup code. Execution suppresses ordinary
user startup hooks where supported, but system startup code such as Zsh's global
`zshenv` can run.

## Buffered binary processes

Use `runBufferedProcess` for a single literal argv invocation requiring exact
stdin followed by EOF, separate byte-exact stdout and stderr, and the actual
exit code (including nonzero). Both pipes are drained concurrently. The
[binary contract](../../packages/environment/lib/adele_environment.dart) defines
canonical Base64 and independent byte limits; [buffered execution](packages/backend/lib/src/buffered_process.dart)
enforces them without spooling. Input refusal, incomplete I/O, timeout or overflow
fails the whole call, even if the leader exits zero. There is no partial result.

Distinguish **queue wait** from **execution time**. The supervisor tracks each
admitted execution independently. Ordinary unary requests are serialized on the
generated Environment service; a terminal control can queue behind a buffered
call. The buffered deadline starts on supervisor admission and
includes setup, spawn, input and output settlement, even after leader exit. The
[Worktree provider](packages/backend/lib/src/git_worktree_environment_provider.dart)
also checks the live checkout marker and path before and after the supervisor.
`git_checkout_changed` prevents publishing a result for a replaced checkout or a
nearer repository marker, not effects of a command that already ran. It is not
a check of Task baseline or index state.

Provider shutdown bypasses the request queue. If native start or cleanup is
still pending after the bounded wait, the caller can receive `cleanupIncomplete`
in failure details. The supervisor keeps ownership of that work; abrupt backend
death can interrupt cleanup. A lost result is not permission to replay a write.

## Interactive terminals

**If terminal creation alone fails, check preparation first.** Git needs the
[prepared PTY helper](../../docs/development/toolchain/native-dependencies.md#git-pty-preparation)
on Linux x64 with pidfd support, readable `/proc` and working `devpts`. An
omitted or unavailable helper disables terminal creation only. The
[native helper](packages/backend/native/git_pty_helper.c), not the shared Dart
host, establishes the controlling terminal and reaps the child.

Listening to `openTerminal` creates a resource. Choose `explicitProgram` for
literal program/argv and a confined cwd. Choose `defaultShell` for interactive
`SHELL` at the Environment root: one path or executable name, with `-i` and no
other arguments. Only an absent preference selects `/bin/sh`; an unusable one
fails. This path does **not** use a noninteractive profile. The selected shell's
interactive startup files may run.

Wait for `opened` before sending input or resizing. The [terminal supervisor](packages/backend/lib/src/terminal_resources.dart)
binds the opaque handle to one Environment and generation, not a PID. The
[host owner](../../docs/architecture/product-model/environment-lifecycle.md#interactive-terminal-resources)
retains the output subscription and emulator across view changes. Showing a
hidden view uses that retained resource, not a new PTY subscription. Cancelling
the subscription abandons and closes the terminal; a new `openTerminal` cannot
reattach to it. A retained finished screen grants no input authority.

The PTY merges stdout and stderr as ordered terminal text. A paused consumer
stops supervisor reads, but the [helper adapter](packages/backend/lib/src/pty/pty_session.dart)
must still drain its shared control/output pipe. Excess unread bytes fail the
terminal rather than silently dropping text. Close does not wait for output
credit; deadlines bound control and cleanup, not the interactive program's life.
Distinguish **child exit** (real status, possibly nonzero), **explicit close**,
and **disconnect or infrastructure failure** (not exit evidence).

Graceful close targets the shell and its ordinary foreground job, which can
belong to a separate process group. Detached jobs and abrupt helper/host loss
are not guaranteed clean. A late start is still owned. Startup and cleanup count
toward the per-Environment and generation limits; unconfirmed native cleanup of
an opened terminal fails close and retains the slot. Repeating close cannot
target a recycled process or turn missing cleanup evidence into success.

## Focused validation

Use the [testing guide](../../docs/development/testing.md#direct-local-iteration)
for prerequisites, direct test selection and maintained targets. Choose the
boundary that failed:

| Symptom | Start here |
| --- | --- |
| Wrong cwd, shell profile, missing text or incomplete drain | [Worktree provider tests](packages/backend/test/git_worktree_environment_provider_test.dart); [AOT shared-host tests](packages/backend/test/backend_host_integration_test.dart) for generated transport. Only the terminal checks use the PTY helper. |
| Stock search without a PTY helper, including after restart | [Prepared self-development integration](packages/desktop_tests/test/prepared_search_integration_test.dart) in `git_desktop_tests`. Set `ADELE_REQUIRE_RIPGREP=1` to require the real system search case locally. |
| Partial binary input/output or late process start | [Process supervisor tests](packages/backend/test/buffered_process_test.dart); [prepared Git integration](packages/desktop_tests/test/prepared_git_buffered_process_integration_test.dart) for exact bytes through a separate caller. |
| Wrong terminal resource, blocked close or failed cleanup | [Terminal supervisor tests](packages/backend/test/terminal_resources_test.dart) for handles and admission; [native PTY host tests](packages/backend/test/pty_host_test.dart) for real job control, overflow and helper loss. |
| Authority or host retention rather than provider execution | Host [buffered grant and retirement](../../app/test/prepared_environment_buffered_process_integration_test.dart) or [terminal integration](../../app/test/environment_terminal_integration_test.dart) tests. |
| Stock Command or Terminal interaction | [Remote Command/Git tests](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart) for profile drift and process cleanup. The [workbench suite](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart) runs the [console cases](../../app/plugin_interactions_test/workbench/command_console_workbench_cases.dart): S2b uses foreground pipes; T2 and T3b use real PTYs. |
