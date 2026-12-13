# Running processes in a Git Worktree Environment

Choose by the I/O the caller needs: [direct argv](#direct-foreground-execution)
for streamed text, a [shell profile](#noninteractive-shell-commands) for shell
syntax, [buffered execution](#buffered-binary-processes) for complete bytes, or
a [terminal](#interactive-terminals) for an interactive program. All four run in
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

For direct, shell and buffered commands, the [foreground supervisor's launch helpers](packages/backend/lib/src/foreground_process.dart)
check executable access and require util-linux `setsid` at `/usr/bin/setsid` or
`/bin/setsid`, not an arbitrary launcher from `PATH`. Starting `setsid` does
not prove its later `exec` succeeded: 126/127 can mean a handoff failure **or**
a real child exit code. Cleanup targets the owned process group on leader exit,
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

## Search discovery

`describeSearch` is a provider observation, not a user command. On Linux x64 it
checks for a direct native `rg` installation in `/usr/bin` then `/usr/local/bin`,
never the inherited `PATH`. [Discovery](packages/backend/lib/src/search_discovery.dart)
excludes Project paths, symlinks and script wrappers. The stock launcher supplies
the [prepared helper](../../docs/development/toolchain/native-dependencies.md#git-pty-preparation)
path and SHA-256 through host startup arguments. Search probes and terminal
creation check those bytes on use. Neither operation selects a Project copy.
The [bounded probe](packages/backend/test/search_discovery_test.dart)
checks enumeration, exclusion and JSON search flags with `--version` from `/` in a
clean environment. `discoverFiles` and `searchContent` repeat it against the exact
live binding and reject a stale profile. The 30-second deadline covers
revalidation through result settlement.

Ripgrep walks from the Environment root, including hidden files but excluding
`.git`. It owns `.gitignore`, `.ignore` and `.rgignore` precedence. The
[pathname matcher](packages/backend/lib/src/search_files.dart) narrows its NUL-delimited
output. Content search uses ripgrep's standard case-sensitive, line-oriented
regex engine and native binary detection. The [JSON reader](packages/backend/lib/src/search_content.dart)
keeps one snippet per matching line. Invalid UTF-8 in display text is replaced;
unrepresentable paths, diagnostics and events over 2 MiB fail the call. This is
not a file-size limit. Both operations stop on hit 101 and sort the retained hits.

For an explicit content scope the helper excludes immediate siblings along the
path with anchored, escaped negative globs. It never passes a file argument or
positive glob that could override ignores or change binary handling. Unrepresentable
filters or more than 2,048 exclusions or 64 KiB of generated arguments fail rather
than widening the search. These bounds do not limit the selected subtree.

`--no-ignore-parent` alone can still **open** ancestor rules. A separate mode of
the [prepared Git helper](packages/backend/native/search_launch.h) requires Linux
Landlock file-read restrictions (headers at build time and kernel support at
runtime). Normal discovery first checks ignore sources without following links,
including a directory pass even through ignored subtrees. Unsafe entries such as
links, FIFOs or local rules over 1 MiB fail closed. `includeIgnored` disables
ignore processing and skips that pass. Even a scoped search can therefore inspect
directories and ignore metadata outside its scope. Before matching, a second
Landlock layer limits scoped file reads to the selected file or subtree and
applicable ancestor rules. Both layers allow the trusted executable and system
loader trees (`/lib`, `/usr/lib`). The provider rejects symlink components and
`.git` scopes and rechecks the scope at settlement, even without matches. This
is not a general sandbox or an atomic snapshot against concurrent replacement.
Neither ripgrep nor Landlock is needed for opening a Project or other operations.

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
canonical Base64 and independent byte limits; the [buffered supervisor](packages/backend/lib/src/buffered_process.dart)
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
omitted or unavailable helper also disables search, not other Worktree operations. The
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
| Wrong cwd, shell profile, missing text or incomplete drain | [Worktree provider tests](packages/backend/test/git_worktree_environment_provider_test.dart); [AOT shared-host tests](packages/backend/test/backend_host_integration_test.dart) for generated transport. Neither requires a PTY helper. |
| Stock search availability, restart or helper lifetime | [Prepared self-development integration](packages/desktop_tests/test/prepared_search_integration_test.dart) in `git_desktop_tests`. Set `ADELE_REQUIRE_RIPGREP=1` to require the real system search case locally. |
| Partial binary input/output or late process start | [Buffered supervisor tests](packages/backend/test/buffered_process_test.dart); [prepared Git integration](packages/desktop_tests/test/prepared_git_buffered_process_integration_test.dart) for exact bytes through a separate caller. |
| Wrong terminal resource, blocked close or failed cleanup | [Terminal supervisor tests](packages/backend/test/terminal_resources_test.dart) for handles and admission; [native PTY host tests](packages/backend/test/pty_host_test.dart) for real job control, overflow and helper loss. |
| Authority or host retention rather than provider execution | Host [buffered grant and retirement](../../app/test/prepared_environment_buffered_process_integration_test.dart) or [terminal integration](../../app/test/environment_terminal_integration_test.dart) tests. |
| Stock Command or Terminal interaction | [Remote Command/Git tests](../../app/plugin_interactions_test/execution/remote_model_tool_interaction_test.dart) for profile drift and process cleanup. The [workbench suite](../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart) runs the [console cases](../../app/plugin_interactions_test/workbench/command_console_workbench_cases.dart): S2b uses foreground pipes; T2 and T3b use real PTYs. |
