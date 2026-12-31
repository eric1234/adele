# AGENTS.md stock plugin

To give the model project guidance, put a file named **`AGENTS.md` at the root
of the Session's Environment**. This stock plugin reads that one relative path,
not the application's working directory or a guessed Project checkout. It does
not search parent, nested or home directories, read alternate names or expand
imports. No configuration or Agent selection is needed.

## What reaches the model

Each new inference reads the file afresh, including the next model call after a
tool result or an approval wait. An edit can change that next call, never a
snapshot already taken. There is no cache or watcher. This differs from the
[selected Agent's instructions](../agent_configuration/README.md#instructions-during-a-run),
which are captured once per Run.

- **Nonblank file:** the plugin contributes two instructions in order. The first
  (`semantics`) tells the model: "The following AGENTS.md from the Session
  Environment root is refreshed before each model call. No separate read is
  needed for guidance. Explicit user instructions and direct user requests
  take precedence over this guidance." The second
  (`AGENTS.md`) carries the exact text, including whitespace and line endings,
  with the observed Environment revision. The file is not parsed or wrapped;
  the revision is metadata, not prompt text.
- **Missing or blank file:** a declared Environment `not_found`, empty text or
  whitespace-only text contributes nothing, not even the precedence instruction.
- **Other failures:** the source is required while active. A denied read, stale
  authority or unavailable service prevents that inference; none is treated as
  an absent file. There is no host-local filesystem fallback.

[`agentsMdInstructions`](lib/agents_md_plugin.dart) owns the two instructions;
the [semantic tests](test/agents_md_instructions_test.dart) pin exact text,
order and revisions. `AgentsMdPlugin.activate` is the in-process test entrypoint.
From the repository root, `dart tools/adele.dart test --target agents_md_plugin`
checks this package. For the installed source and its authorized read, see the
[backend and its validation](packages/backend/README.md#validation). For how
independent sources compose without implying precedence by sort order, see
[inference preparation](../../docs/architecture/execution-model/inference.md#inference-preparation).
