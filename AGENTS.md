# ADELE Agent Guidance

ADELE is an experimental desktop environment for building and running agent systems. Start here and follow the route your change needs. If the owner is clear, go directly to the relevant source and tests; there is no required sequence of introductory documents.

## Find the owner

| Task | Start with |
| --- | --- |
| Change desktop composition or host behavior | [`app/lib/`](app/lib/) and [`app/test/`](app/test/); use the [application map](app/README.md) for ownership. Real interactions between independent plugins have [separate tests](app/plugin_interactions_test/). |
| Change a public contract, internal host package, or stock plugin | The owner's source and tests under [`packages/`](packages/) or [`plugins/`](plugins/). For transport, provider selection or host authority, [choose the access mechanism](docs/architecture/contracts-and-capabilities.md#choose-the-mechanism); use the owner's README for local workflows. |
| Establish or change a boundary | [Architecture overview and source map](docs/architecture/overview.md) for the relevant model; [dependency rules](docs/architecture/dependency-rules.md) before changing dependencies or ownership. |
| Set up the checkout, generate code, or build | [Toolchain and bootstrap](docs/development/toolchain.md); [`tools/adele.dart`](tools/adele.dart) is the maintained command entrypoint. |
| Choose validation | [Testing and validation](docs/development/testing.md) for routine commands and routes to CI, hosted tests, native/manual checks, and paid live tests. |
| Maintain documentation or resolve conflicting claims | [Documentation map and maintenance policy](docs/README.md) for authority, placement, and when to link to source instead of adding prose. |

## Working constraints

- Inspect the current checkout, neighboring implementation, and any architecture that governs the change. Current evidence takes precedence over old plans or inferred structure. Source/tests establish what works today; architecture defines accepted boundaries and invariants, even ahead of implementation. Investigate contradictions rather than silently discarding either.
- Make the smallest coherent change that satisfies the request. Use existing owners, extension points, lifecycle mechanisms, and conventions. Do not broaden the task to add general infrastructure or resolve deferred design questions. Record worthwhile follow-ups separately.
- Preserve explicit boundaries and failure semantics: no silent fallback, substitution, or cross-layer access for convenience. Plugins use deliberately public APIs; they must not depend on application code or internal host implementations such as `agent_kernel` in production.
- ADELE is unreleased. Prefer one current internal design; do not add decoders, migrations, adapters, or version negotiation just to preserve old internal interfaces or development data. Preserve current behavior and validation, security and authorization boundaries, operational state revisions, and external protocol requirements.
- Extend existing configuration and registries. An implementation PR can have no Markdown changes. If a claim, boundary, procedure or route changes, correct its canonical home rather than adding a second account. Implementation progress alone does not change product or technical direction.

## Generation and validation

Run the smallest local checks that cover the changed behavior and important risks, including affected boundaries and consumers. Leave routine repository-wide coverage to CI. Format changed Dart files and run `git diff --check`. For prose alone, verify claims, links, and fragments, not unchanged runtime behavior.

**Planning agents:** In task handoffs to later sessions or subagents, state the behavior to demonstrate, risks to cover, and any results already obtained. Explain how to choose focused checks or give a few targeted commands. Do not copy a blanket checklist into each task or ask agents to repeat equivalent checks.

Discover analysis owners with `dart tools/adele.dart analyze --list` and test targets with `dart tools/adele.dart test --list`. Both work before bootstrap and accept `--filter <substring>` to narrow results by target name or repository-relative path. Use `--target` with an exact name. Repeat `--target` in one `analyze` or `test` command to share preparation across related targets. Tests focused on files or cases require exactly one target. For new packages, plugins, or composition wiring, verify workspace membership, maintained analysis/test discovery, and integration.

In a fresh checkout or worktree, run `dart tools/adele.dart resolve-workspace` from the root before maintained `analyze`, `test`, `build` or `run`. They prepare contracts themselves; skip a separate `generate`. Choose `dart tools/adele.dart bootstrap` instead for IDE or direct Dart/Flutter use. With dependencies and generated parts current, [iterate in the owning package](docs/development/testing.md#direct-local-iteration).

For generated contracts or transport, edit the declarations/configuration, not the output. See [`contract_codegen.yaml`](contract_codegen.yaml) and the [generator](packages/contract_codegen/README.md). Native contract `.g.dart` siblings are ignored local artifacts: keep their `part` declarations and add an exact ignore entry for each new configured output. `generate --check` verifies local content without writing; `clean-contracts` removes contract outputs (including marked orphans), not SDK caches.
