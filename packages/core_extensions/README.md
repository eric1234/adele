# adele_core_extensions

Experimental public, pure-Dart extension points for core-owned concepts without
another natural public domain owner. Use the [main library](lib/adele_core_extensions.dart)
for Commands, Window Session Context, Project selectors and Project backing;
import [remote Command transport](lib/remote_command.dart) separately.

Use `adele_plugin_api` for generic registration and binding liveness, and
`adele_product` for canonical product values. Strategies, model tools and
Environment operations belong to their respective public packages. A plugin
that owns an extensible concept can publish its own API; this package is not a
shared-type or host-implementation library.

## Commands

**Contribute an operation.** Register a [`CommandContribution`](lib/commands.dart)
at `commandContributions` with an `ExtensionId` for the registration and a
`CommandId` for the operation. Supply a short single-line label, a cheap,
synchronous, side-effect-free availability check and an `invoke` callback.
Return `hidden` when irrelevant, `disabled` when relevant but unavailable, or
`enabled`. If owner state can change while the Command is displayed, supply a
broadcast `availabilityChanges` stream: a signal asks the consumer to reevaluate,
not to accept a new state. Membership changes come from the registry instead.

**Invoke through `CommandResolver`, not the contribution callback.** Discovery
includes hidden and disabled Commands but omits duplicate IDs; explicit resolution
distinguishes missing from ambiguous. Keep the `ResolvedCommand`: it captures one
exact registration, not a reusable lookup by ID. Its availability getter reports
`disabled` on errors. `invoke()` checks the binding, uniqueness and enabled state
at dispatch; an old Command cannot invoke a same-ID replacement. The resolver
does not cancel an admitted callback on retirement or redirect its completion.
The callback can still fail. See the [registration
and resolver tests](test/commands_test.dart) and [Command admission rules](../../docs/architecture/plugin-system/commands.md#resolution-and-admission).

A Command needs no UI contribution and receives no generic context. For prepared
frontends, including Session-aware operations and Commands delegating to a sibling
presentation action, use [Commands and input](../../docs/architecture/plugin-system/commands.md#what-a-command-captures)
and the [application's activation map](../../app/README.md#prepared-frontend-activation).

### Remote Commands

To expose a **context-free backend** operation, implement
[`RemoteCommandService.invoke(String routeId)`](lib/remote_command.dart) and
install its generated dispatcher under `remoteCommandServiceId` on the configured
route. Publish one `AdeleExtensionExposure` at `dev.adele.extension.commands` per
Command, with its registration ID, service ID, configuration context and exactly
three metadata strings: `commandId`, `label`, `routeId`.

The [host adapter](../../app/lib/core/remote_command_host.dart) validates that
metadata and registers an ordinary Command. Availability is local liveness, not a
backend query: omit a Command that should not be offered in this generation.
Invocation sends only the opaque backend-local route, not a Session, Command ID
or host-service grant. The [backend fixture](../../app/test/core/fixtures/remote_command_probe.dart)
shows dispatch; the [contract tests](test/remote_command_test.dart) cover the unary call.

## Window Session Context

Read [`WindowSessionContext.snapshot`](lib/window_session_context.dart) when
attaching: `observe(listener)` delivers subsequent committed selection changes
synchronously, with no initial replay. Retain the idempotent detach callback.
Each snapshot contains the canonical `Session?` and a selection revision. Capture
the snapshot you mean to use **before** awaiting; it remains an immutable fact,
not authority to execute or access storage. Once the window ends access,
`isActive` is false and new reads/subscriptions throw `StateError`. The package
has no publisher or headless default selection. See [window context architecture](../../docs/architecture/plugin-system/presentation.md#window-session-context)
and [host observation tests](../../app/test/core/window_session_context_test.dart).

## Project Selection

Register a [`ProjectSelectorContribution`](lib/adele_core_extensions.dart) at
`projectSelectorContributions`. Its display name is a label, not an identity or
priority. Its `selectProject` callback returns a source URI, not a Project;
return null only for cancellation and propagate failures. Its `projectProviderId`
explicitly names the provider that understands this source. Zero or several
selectors are valid; there is no implicit default.

The host retains the exact selector **and** provider through picking and backing
preparation, never substituting a replacement. A prepared selector requires the
provider registration of its own installation's ready backend, not merely a
matching ID. See the [selection and cancellation examples](test/project_selector_contribution_test.dart)
and [selector ownership](../../docs/architecture/plugin-system/presentation.md#project-selector-ownership).

## Project Provider

Advertise `projectProviderCapability` (`dev.adele.project.provider`, major 1)
and serve [`ProjectProviderService.prepareSource`](lib/project_provider.dart).
Return the selected URI unchanged and a portable, source-relative database path
in `ProjectBacking`. The provider chooses placement; the host validates and opens
backing and publishes the Project. The descriptor grants neither a database
handle nor filesystem authority. A selector URI need not be local, but today's
durable host supports only [confined local backing](../../docs/architecture/product-model/project-storage.md#provider-selected-backing-and-confinement).

Compare the stock Local Directory [picker](../../plugins/local_directory_project/packages/frontend/lib/local_directory_project_frontend.dart)
with its [backend provider](../../plugins/local_directory_project/packages/backend/lib/local_directory_project_backend.dart):
`.adele/data.db` is that provider's choice, not a universal path. The [provider
contract tests](test/project_provider_test.dart) cover transport; the [opening
tests](../../app/test/project_opening_test.dart) cover host admission.
