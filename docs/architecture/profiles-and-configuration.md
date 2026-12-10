# Profiles and Configuration

Role: Canonical architecture for Profile composition and configuration ownership.

A Profile expresses choices about what participates in a context. It does not
install code, own all of a user's settings, or grant a plugin authority. ADELE
already resolves ordinary global settings, edits named records and runs configured
providers **without Profiles**. The ordered Profile model below is accepted design,
not a description of current desktop startup.

## Choose the task

| To change or investigate... | Start here |
| --- | --- |
| A Profile stack or plugin participation | [Profiles and ordered stacks](#profiles-and-ordered-stacks) and [plugin activation](#plugin-activation); for today's activation path see the [backend](../../app/lib/core/application_plugin_bootstrap.dart) or [frontend bootstrap](../../app/lib/frontend/application_frontend_bootstrap.dart). |
| An ordinary setting, its editor, provenance or restart requirement | [Settings and startup values](profiles-and-configuration/settings.md); [scalar declarations and resolution](../../packages/settings/lib/) |
| A new record type or custom form | [Record declarations](profiles-and-configuration/records.md#record-metadata), [field editors](profiles-and-configuration/records.md#record-field-editors) or [form behavior](profiles-and-configuration/records.md#record-form-behavior); [prepared schema tests](../../packages/plugin_runtime/test/prepared_records_schema_test.dart) |
| A stale Settings view, failed save or external edit | [Record views and conflicts](profiles-and-configuration/persistence.md#record-views-and-conflicts) or [conditional file writes](profiles-and-configuration/persistence.md#conditional-file-writes) |
| Which model a Session will use | [Model Presets](profiles-and-configuration/configured-instances.md#model-presets); for an already executing Run see [model preference capture](execution-model/inference.md#run-model-preferences). |
| A confirmed provider-record edit or publication failure | [Record application](profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes) or the [configured OpenAI example](profiles-and-configuration/configured-instances.md#configured-openai-providers) |
| Attaching a secret, checking a saved slot or diagnosing a stale capture | [Association lifecycle](profiles-and-configuration/credentials.md#record-association-lifecycle), [saved slot controls](profiles-and-configuration/credentials.md#record-credential-management) or [capture freshness](profiles-and-configuration/credentials.md#backend-credential-delivery); for *who may call* see [backend credential access](contracts-and-capabilities/credential-access.md). |
| Reserving an external credential mutation or recovering a pending one | [Managed credential reservations and recovery](profiles-and-configuration/managed-credentials.md#managed-mutation-reservations) |
| Remembering a presentation choice without changing other windows | [Presentation state](profiles-and-configuration/presentation-state.md); for pane visibility see [Main Content](plugin-system/main-content.md#remembered-visibility). |

## Profiles and ordered stacks

A **Profile** is a named, sparse composition layer. It records an opinion only
where it has one: for example, enable a plugin, override a setting, make a work
account available, or prefer that account. A window or context activates **zero
or more distinct Profiles in order**. Profiles are flat: they do not include,
inherit from or activate other Profiles. Each may appear only once in the stack;
there is no arbitrary small architectural maximum. Later Profiles take precedence
*where the domain uses ordinary precedence*. A future shortcut for a common stack
would have to expand to an explicit list, not create inheritance.

The **active stack** belongs to the live window. The **remembered stack** is a
local default for future windows of that Project, not repository-shared policy.
For example, two windows can start with `Developer + Work`. Switching one to
`Developer + Personal` normally changes it immediately and remembers that choice
for the next window. It must not change the other open window. Storage keys,
Profile management UX and an optional switch without remembering are not settled
by this model. See [ADR 0029](../adr/0029-ordered-profile-composition-and-configuration-direction.md)
for the decision and rationale.

## Plugin activation

Installation and version selection belong to preparation and the toolchain, not
to Profiles. Participation is contextual. Each Profile's activation entry is
**unspecified, enabled or disabled**. Unspecified contributes nothing; a later
explicit choice can override an earlier one subject to host validation and policy.
Disabling participation removes normal contributions in that context, including
commands, capabilities, UI and contributed Settings surfaces. It neither uninstalls
the plugin nor deletes its dormant configuration. Host management may still show
the installation, and re-enabling can use the saved configuration.

Plugins cannot silently activate complementary implementations. They discover
contributions through public contracts; when participation is missing, the owning
contract determines the outcome. Today the host [attempts valid prepared components](plugin-layout.md#live-activation-and-registrations)
under a fixed startup policy. A prepared declaration can be usable in Global
Settings even if executable code is absent or fails. Neither that independence nor
successful startup is an implementation of Profile-aware activation.

## Ordinary configuration resolution

In the accepted model a setting can resolve through **eligible** layers: a host
or plugin default, a user/all-Profiles override, the ordered active Profiles,
Project, then a narrower subject where declared. A Task, Environment, Session,
resource or Run is not automatically an override scope. Absence means continue
resolving; where null is legal, explicit null is a value. Scalars normally take
the highest-precedence explicit value. Replacement is the conservative default
for compounds, not deep merge. A different merge must have setting-specific
semantics; the effective result should identify contributing layers. Reset removes
the override at the edited layer so later changes below it can flow through.

**Implemented today:** declared scalar default plus optional global override, not
the whole cascade. **Application boundary:** saving a value and changing execution
are separate operations. Startup settings require restart, whereas changing a
Session's saved Model Preset can affect its next Run capture. A setting or domain
must define when changes take effect: editing in another window cannot silently
retarget an in-flight operation. Stability does not revive a retired binding.

## Shared context, distinct composition

Several domains may consult the same Profile, Project or Session. Each answers a
different question; none inherits another domain's resolution rule or authority.

| Domain | What the context can decide (and what it cannot) |
| --- | --- |
| Ordinary settings and identified records | Resolve a declared value, or look up a durable definition by identity. A record is not a giant scalar override or an executable registration. |
| Configured instances and provider choice | A plugin normally has one runtime in an activation context, not one per account. The host may filter which logical accounts/endpoints are available and separately prefer among compatible providers. Preference does not make an unavailable instance usable. |
| Runtime configuration routing | A generation can expose several configured instances. Its `configurationContext` routes live requests; it is not durable record identity, a credential, or invocation authority. See [configured routes](contracts-and-capabilities/publication-and-routing.md#configured-routes). |
| Security, credentials and authorization | A nonsecret credential reference names an association; it grants no access. An ordinary setting can condition a policy's expected participation at startup, not contribute an Allow decision. A more specific scope cannot weaken constraints by precedence. See [authorization composition](execution-model/tools-and-authorization.md#authorization-composition). |
| Extension and inference composition | Applicability and order belong to the extension contract; assembling inference input belongs to [execution](execution-model/inference.md). Neither is a settings cascade. |
| Workbench and presentation | Windows may share domain data without sharing live arrangement. Moving a splitter does not write Profile configuration. |
| Product, plugin state and runtime resources | [Product identities and lifecycles](product-model.md) and [plugin-owned schemas](plugin-system/persistence.md) have their own owners. Preferring an Environment provider does not establish or destroy an Environment. Active executions, processes, terminals and transient connections are resources, not Profiles or named endpoints. |
