# ADELE Documentation

Role: Canonical documentation map and maintenance policy.

Use this guide to place a document, decide whether a change needs prose, or
resolve an apparent conflict between sources. For ordinary repository work,
start with [AGENTS.md](../AGENTS.md).

## Authority

Document role determines how to read a claim, not just its directory or filename.

| Role / home | Authority |
| --- | --- |
| Current implementation: source and tests | Authoritative for what exists and behaves today. Local READMEs must describe their current component accurately, but source/tests win when those descriptions are stale. |
| [Architecture](architecture/overview.md) | Accepted cross-system architecture: ownership, semantic boundaries, lifecycle, authority, dependency direction, identities, and invariants future implementation must preserve. |
| [ADRs](adr/README.md) | Why durable decisions were made, with their historical context. Not the canonical description of current architecture; later decisions explicitly supersede or amend earlier records rather than rewrite history. |
| [Product](product/README.md) | Intended product/user experience, which may deliberately be ahead of implementation. Implementation progress alone is not a reason to change product direction. |
| [Direction](direction/README.md) | Reviewed technical/design hypotheses useful enough to guide future work, but explicitly open to change under implementation pressure. |
| [Development](development/README.md) | Current repository working procedure: toolchain, build/bootstrap/generation, testing, local workflows, and desktop evaluation. Must track operational reality. |
| [Research](research/README.md) | Dated/versioned, non-normative investigation and evidence. Informs architecture but does not define it. |
| [Experiments](experiments/README.md) | Retained empirical spikes/proofs worth preserving because reproducing a result may be useful or expensive. Evidence, not specifications or phase logs. |
| Local application/package/plugin READMEs | Maps of local ownership and non-ownership, important entrypoints and invariants, dependencies/boundaries, focused validation, and links to global architecture. They do not redefine global architecture. |

Architecture may contain accepted constraints that are only partially implemented
or not implemented yet. Absence from source does not automatically make an
architecture statement obsolete. Investigate apparent contradictions between
source and accepted architecture: distinguish an implementation gap or regression,
a stale description, and a decision needing review. Do not silently assume that
one category always wins.

> Architecture means ADELE has accepted the constraint/shape.
>
> Direction means this is ADELE's best reviewed current hypothesis, but
> implementation may legitimately change it without an architectural reversal.

## Reading path

Use progressive disclosure: give readers enough information to decide their
next step, not a chain of required reading. `AGENTS.md` holds universal working
constraints and routes by task. A reader who knows the owner can go straight to
source/tests. A reader who needs context should be able to choose a focused
document, directory, symbol, or test from a brief summary of what it answers.

| Question | Read |
| --- | --- |
| What does ADELE currently implement? | The owner's source and tests; use the [source map](architecture/overview.md#source-map) if the owner is unclear |
| Who owns a concept / what boundary must be preserved? | [Architecture overview](architecture/overview.md) |
| Who owns Project, Task, Environment, Session, and Run semantics? | [Product model](architecture/product-model.md) |
| How do plugins participate, compose, and retain live bindings? | [Plugin system](architecture/plugin-system.md) |
| What must Run/model/tool/policy/approval execution preserve? | [Execution model](architecture/execution-model.md) |
| Why was a design decision made? | [ADRs](adr/README.md) |
| What UX are we aiming for? | [Product](product/README.md) |
| What future technical shape are we considering? | [Direction](direction/README.md) |
| What evidence informed a design? | [Research](research/README.md) / [experiments](experiments/README.md) |
| How do I build/test/generate/run the checkout? | [Development](development/README.md) |
| How do I configure a provider and choose a model for Chat? | [Save an OpenAI API or ChatGPT provider](../plugins/openai/README.md), then [create a Model Preset](../plugins/model_configuration/README.md#choosing-a-model-preset) for the [desktop Session](../app/README.md#model-selection-for-a-session) |
| How does one package/plugin work locally? | Its source and tests; its README for local ownership and workflows |

## Placement and updates

An implementation PR needs no Markdown changes if it leaves maintained claims,
accepted boundaries, intended behavior, useful procedures and navigation intact.
The amount of prose edited is not a measure of implementation completeness.

| Need to document | Home | Create/update when |
| --- | --- | --- |
| Cross-system ownership/lifecycle/invariants implementation must respect | `architecture/` | An accepted architectural boundary/model changes or is newly established. |
| Intended end-user/product behavior | `product/` | Intended product behavior or UX changes. |
| Reviewed future technical design that remains a hypothesis | `direction/` | Intended future technical direction changes, including changes justified by implementation pressure. |
| Rationale for a durable architectural choice | `adr/` | A durable decision warrants a record, or explicit supersession/amendment is needed. |
| External/source investigation and evidence | `research/` | A worthwhile investigation produces evidence; prefer a dated follow-up/addendum for material new evidence, not routine implementation maintenance. |
| Current build/test/tooling/developer workflow | `development/` | Actual repository working procedures change. |
| Results of a retained technical spike/proof | `experiments/` | Empirical results merit retention; rarely as routine implementation maintenance. |
| Local component ownership/API map | Local `README.md` | Local ownership, contracts, or workflows change. |
| One implementation detail obvious from source | Usually no documentation | Keep the explanation with source if needed. |
| A record that a phase/PR happened | Git/PR history, not maintained docs | Do not create a maintained phase-summary document. |

Implementation progress alone changes neither product intent nor technical
direction. Keep explicit claims about today's behavior accurate; remove a
feature-status inventory if a link to the owner answers the question. Do not
weaken an accepted constraint or delete an intention just because it is not yet implemented.

## Maintenance rules

- **One canonical home.** A semantic fact has one primary explanatory home in
  documentation. Other docs link rather than restate it. The
  [product model](architecture/product-model.md) owns shared product-domain
  semantics; Chat and other local docs should explain how they participate rather
  than redefine Session.
- **Stable source anchors.** Prefer package/directory and library paths,
  class/type and method/function names, or extension-point/capability identities.
  Avoid source line numbers. References help navigation; they do not replace an
  explanation of the cross-system concept.
- **Prose must earn its place.** Keep what helps a future reader decide or act:
  ownership across files, accepted invariants, rationale, security warnings,
  operational prerequisites or evidence costly to reproduce. Point to source
  and tests for exact fields, schemas, APIs, algorithms and limits when they
  answer the question directly. An implementation is not a substitute for the
  constraint it must preserve.
- **Correct before adding.** Ask what changed *for the reader of this document*.
  If the answer is "nothing", leave it alone. Otherwise replace stale guidance
  rather than appending another explanation. A short routing summary can appear
  at multiple entrypoints; the full explanation should not.
- **History in its proper home.** Use ADRs for decision rationale and
  research/experiments for retained evidence. Put implementation chronology,
  routine change summaries and detailed validation reports in the PR and Git history.

Avoid phase-completion logs, PR summaries copied into architecture, current test
counts, transient artifact/provider/plugin counts unless the number itself is an
invariant, duplicated descriptions with competing canonical homes, and broad
"Deferred" inventories repeated across documents.

### Reviewing a change

In ordinary review, ask whether changed prose is needed for this document's role
and adds something source and tests do not. Is it in the canonical home? Has
obsolete material been removed? Can the reader still take the shortest useful
path? Question unexplained growth as you would unnecessary complexity in code.

### Size as a review signal

Aim for roughly 1,000–1,500 tokens in `AGENTS.md`, 1,500–3,000 in common workflow
guides, 1,000–3,000 in the architecture overview and local component maps, and
2,000–5,000 in focused secondary documents. These are review heuristics, not
minimums or hard limits. Cut duplication before splitting; keep a longer
document if the task needs it. Historical records and evidence do not need the
same budgets.

## Role headers

Global docs should make their role obvious near the top with a short `Status`,
`Role`, or `Status and purpose` section. Where useful, state implementation status
separately from architectural authority. For example:

```text
Role: Canonical architecture
Implementation status: Partial
```

```text
Role: Reviewed technical direction
```

```text
Role: Non-normative research
```

These are semantic cues, not machine-readable frontmatter or a rigid status
taxonomy. Preserve section-level qualifications; one header cannot make every
detail accepted or implemented. Do not retrofit the existing corpus wholesale.
