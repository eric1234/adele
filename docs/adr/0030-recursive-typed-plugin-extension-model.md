# ADR 0030: Recursive typed plugin extension model

## Status

Accepted; generic registration/liveness, typed model tools, executable stock Chat, instruction-only inference-context composition, and B1 Project selectors implemented, broader composition deferred

## Context

ADELE's implemented capability registry already proves one-to-many runtime provider discovery for typed callable functionality, but the long-term product needs broader composition. Plugins need to contribute UI, commands, settings, tools, inference material, policy input, and other typed behavior. Plugins also need to define more-specific extension ecosystems that other plugins can participate in without requiring ADELE core to understand every concept.

A runtime dependency graph in which enabling one plugin automatically enables specific complementary implementations would make composition brittle. For example, a Diff viewer should be able to display files even when no editor provider is active, then gain file-display affordances when a compatible editor appears. A Chat strategy should remain a valid registration even if no tools are installed or no active UI consumes it.

Likewise, arbitrary mutable callbacks such as `beforeInference(request)` would make ordering, conflicts, provenance, failure handling, and stable execution boundaries difficult to reason about.

## Decision

ADELE adopts a recursive typed extension model.

1. An **Extension Point** is the broad architectural concept: a typed place where active plugins may register participation. The owner may be core or another plugin.
2. A plugin may define public extension APIs for concepts it owns. Other plugins may depend on those API definitions without depending on a particular implementation plugin being active.
3. Runtime composition should prefer discovery of compatible interfaces over activation dependency chains. Zero, one, or many compatible registrations may be valid depending on the extension contract.
4. Existing Actions and Services are callable extension semantics. The implemented capability-provider model remains the basis for one-to-many callable provider resolution.
5. ADELE owns contextual default-provider selection where an extension point represents interchangeable providers. A provider cannot make itself globally primary. Callers may expose explicit alternatives.
6. Extension discovery is live for future composition. New or removed registrations may change future affordances/operations, but already-resolved operations retain exact generation-bound bindings and do not silently migrate.
7. **Events** remain read-only notifications of facts that occurred. Event consumers cannot change whether the event occurred, and subscriber failure normally does not retroactively fail the producer. Events do not imply durable replay/history.
8. Operation-modifying participation uses structured typed composition rather than arbitrary mutation of opaque host objects. Core inference preparation will use structured buckets whose conflict/merge rules are domain-specific.
9. Ordering is contract-specific. Where contributor-selected placement is needed, numeric priority plus deterministic tie-breaking is preferred to direct `before X` / `after Y` coupling; it is not universal. Instruction-context sources have no numeric priority: lexicographic extension identity ordering preserves local order, not semantic authority.
10. Failure semantics belong to each extension contract. Decorative UI, selected providers, mandatory policy contributors, and Event subscribers need not share one failure rule.
11. Plugin-facing UI extension points should describe semantic roles rather than current physical placement. The host may change or make workbench placement configurable without changing the semantic extension identity.
12. ADELE core owns application Command registration, Command Palette/search, keybinding resolution, and user overrides. Plugins register Commands and suggested bindings; UI affordances should normally invoke the same domain/Command behavior rather than define UI-only functionality.
13. UI is presentation/controller over domain behavior. A plugin rendering an action does not become the semantic owner of the underlying operation merely because it displays the control.

The detailed direction is recorded in `docs/architecture/plugin-system.md`.

## Implementation status

Only part of this model is currently implemented:

- generated typed contract transport is implemented for the maintained supported shapes;
- active one-to-many capability registration/resolution and exact generation bindings are implemented;
- generic typed extension registration/discovery, activation-scoped retirement, exact `ExtensionBinding` liveness, and `StaleExtensionBinding` are implemented;
- B1 adds tiny pure-Dart `adele_core_extensions`, importing only `adele_plugin_api`, with `ProjectSelectorContribution` containing only `String displayName` and `Future<Uri?> Function() selectProject`; the typed `projectSelectorContributions` point is `dev.adele.extension.project-selectors`;
- Project selectors permit zero, one, or multiple independent contributions, presented in registry registration order without priorities, defaults, categories, applicability, or a chooser framework; `null` is cancellation, while selector/lifecycle failure is an inline app error with no fallback or change to the presented Project;
- stock Local Directory Project Selector uses the existing in-process activation convention on the same `AdeleRuntime` registry, not a capability/default-provider route; for the current implementation see [Local Directory Project selection](../../plugins/local_directory_project/README.md#selection);
- public contextual model-tool contributions and internal materialization/provider-neutral agent execution semantics are implemented;
- remote model-tool contributions use generated public `adele_model_tool` transport and an app host adapter over the same registry; Search, Filesystem Tools, and Command Tools run as installed AOT backends reusing their pure-Dart semantics, while Chat and Local Directory Project Selector remain in process;
- public `adele_orchestration` provides `OrchestrationStrategyContribution(strategyId, materialize)`, semantic-ID resolution over the existing registry, `OrchestrationStrategyHostContext(session, host)`, and `OrchestrationExecution(start/resolveApproval)`; missing/ambiguous IDs fail explicitly;
- its narrow `OrchestrationExecutionHost` accepts `StrategyInferenceMaterial`, returns semantic model turns with opaque `StrategyToolSnapshot` handles, processes proposals through host-owned policy/execution, and resolves approvals to semantic continuation; minimal semantic DTOs are shared with the kernel, not duplicated or placed in another public package;
- headless stock `chat_strategy_plugin` activates in process like the stock tool plugins, using semantic ID `dev.adele.strategy.chat` and separate plugin/extension identities; it owns Chat history/configuration and private sequencing without importing `agent_kernel`;
- application Session-routed Run creation resolves and materializes one exact contribution; host operations, approval resume, and asynchronous settlement validate the retained binding, so stale active Runs fail without migration while later Runs may freshly resolve replacements under the same Session strategy ID;
- `InferenceContextComposer` captures instruction-only `inferenceContextSources` over the same `ExtensionRegistry` into immutable `InferenceContextSnapshot` with typed groups, unchanged semantic input, and source results; orchestration's `renderInferenceInstructions` lowers at the current app adapter to the unchanged provider instructions string;
- each new inference discovers sources; exact-binding capture aborts on required failure or omits an optional source with original diagnostics, distinct from successful empty output; there is no same-capture fallback, and safely captured data survives retirement without changing executable binding rules;
- source freshness is source-owned without a generic refresh API; normal prepared startup and explicit self-hosting load `agents_md_backend` through remote extension adapters on the existing registry, without a static app activation. Each snapshot rereads root `AGENTS.md` through the captured Session's authorized Environment read service; Chat activates no source and remains AGENTS-unaware;
- ready backend extension advertisements become exact-generation host proxies in the existing registry, with coherent capability/extension rollback and retirement. Model-tool `hostServices` metadata requests supported dependencies, not grants or Profiles; host-captured Session authority is supplied only for an operation. [ADR 0032](0032-remote-backend-extensions-use-operation-scoped-host-services.md) records the operation-scoped host-service decision and its implemented subset;
- the AGENTS.md source treats `not_found` and blank files as successful empty output and other read/service/authority errors as required failure; exact nonblank text and its Environment revision form one material, separate from stable plugin-owned explicit-user-precedence semantics, without changing generic composition or assigning AGENTS.md ownership of Skills, roles, or maps;
- nested/scoped AGENTS.md, aliases/overrides, global/home files, imports, AGENTS.md caching, other context sources, profile-aware preference, Chat UI/persistence, child Sessions, token budgets, and compaction remain deferred;
- plugin-defined extension APIs, production UI composition, Commands/keybindings, generic Event subscription, broader Reference/Observation material, and provider-aware projection/cache planning remain future work.

The execution facade does not expose kernel model ports/streams/collectors, tool catalogs, policy gates, `AgentRun`, or journal objects. The host accepts only unused proposals from its exact completed model turn and only the current host-supplied approval resolution for its retained invocation. This ADR accepts the broader architectural direction without claiming deferred mechanisms are implemented or live-service validation of Chat.

`adele_core_extensions` is narrowly for core-owned extension contracts with no
natural existing public domain package, not a catch-all. Generic registry
mechanics stay in `adele_plugin_api`; values in `adele_product`; strategies/context
in `adele_orchestration`; tools in `adele_model_tool`; Environment providers in
`adele_environment`; and plugin-defined ecosystems with their public API owners.
Product stays unchanged and independent. See `docs/architecture/dependency-rules.md`
for package boundaries and ADR 0031 for B1's app-owned URI-to-Project lifecycle
and window state.

B1 uses the same runtime registry as other stock contributions and adds no
production UI/Command framework. Its conditional Flutter-only picker import
preserves the real plain-Dart self-hosting CLI graph: registration makes no OS
call, and headless default picker invocation explicitly throws `UnsupportedError`.
See `docs/architecture/overview.md` for native integration and validation status.

## Consequences

- Plugins can cooperate through shared typed interfaces without creating activation chains to specific implementations.
- A plugin may expose several independent extension roles and may itself host further plugin-defined extension points.
- The stock installation can provide a coherent default experience while ADELE still permits technically valid but weak compositions.
- Capability routing remains a specialized callable part of a broader extension architecture rather than being stretched into a universal registry for UI, events, and composition.
- Future implementation should introduce the smallest extension mechanism required by each concrete vertical instead of building a speculative universal framework in advance.
- Existing ADR 0005 Action/Service/Event semantics and ADRs 0006/0021 multiple-provider capability resolution remain valid and are not superseded by this decision.
- ADR 0012 remains valid as a deferral of a **concrete plugin-facing UI API**; this ADR establishes UI composition direction without selecting that API.
