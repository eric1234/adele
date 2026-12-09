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
- Keep each fact in its authoritative home. Extend existing configuration and registries. Update prose only if its role calls for a change; correct the canonical explanation and link to it rather than duplicating it. Local maps do not redefine global architecture. Do not maintain phase histories or update product/direction just because implementation advanced.

## Generation and validation

For generated contracts or transport, edit the declarations/configuration, not the output. See [`contract_codegen.yaml`](contract_codegen.yaml) and the [generator](packages/contract_codegen/README.md). Native contract `.g.dart` siblings are ignored local artifacts: keep their `part` declarations and add an exact ignore entry for each new configured output.

From the root, `dart tools/adele.dart bootstrap` resolves dependencies and materializes parts for IDEs and direct Dart/Flutter use. Maintained analysis, test, and build/run commands regenerate before compiling consumers. `generate --check` verifies local content without writing; `clean-contracts` removes contract outputs (including marked orphans), not SDK caches.

Select checks for the behavior changed. `dart tools/adele.dart test-plan --json` lists maintained targets before bootstrap; `dart tools/adele.dart test --target NAME` runs the selected owner. For new packages, plugins, or composition wiring, verify workspace membership, maintained analysis/test discovery, and integration; a passing direct package test does not establish CI coverage. Format changed Dart files and run `git diff --check`. For prose alone, verify claims, links, and fragments, not unchanged runtime behavior.
