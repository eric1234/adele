# Plugin Runtime

`plugin_runtime` is the internal pure-Dart package the host uses to discover
prepared installations, connect to backend generations and register what they
advertise. The [desktop](../../app/README.md#runtime-and-activation) decides
which components to start, supplies services and hosts frontend code. The
[shared host executable](../plugin_backend_host/README.md) loads AOT backends
in separate isolate groups. This package [depends on public contracts](pubspec.yaml),
not the desktop, builder, Flutter or concrete plugins.

[The runtime library](lib/plugin_runtime.dart) is for host implementations.
Plugins must use public contracts: [backend support](../plugin_backend_support/README.md)
for bootstrap and host calls, and [UI bridges](../ui/README.md) for interpreted
frontends. See [dependency direction](../../docs/architecture/dependency-rules.md#dependency-direction).

## Prepared catalog

[`PreparedPluginCatalog.discover`](lib/src/prepared_plugin_catalog.dart) reads
`adele_plugin.installation.json` in immediate child installation directories,
not the builder's [source manifest](../../plugins/workspace_demo/adele_plugin.yaml).
It returns parsed declarations, confined file locations and issues in a
deterministic order. It does not retain executable bytes, decode EVC, load AOT
or watch the filesystem. Backend and frontend startup use the **same catalog**.

The parser and prepared types share one library. On the writing side,
[`publishStockPluginInstallation`](../../tools/backend_artifacts.dart) assembles
the stock manifest from component metadata and copies the authored schema
assets. The [publication tests](../../test/tools/stock_installation_publication_test.dart)
discover its output. Compiling a component alone does not publish an installation.

| What changes? | Declaration and validation |
| --- | --- |
| Identity or component layout | `PreparedPluginInstallation` holds `PluginMetadata`, an optional backend artifact and an optional `PreparedFrontendComponent`. Either, both or neither component may be present. The [catalog tests](test/prepared_plugin_catalog_test.dart) cover envelopes, path confinement and duplicate identities. |
| Scalar settings or record types | `_settingsSchema` and `_recordsSchema` parse `PreparedSettingsSchema` and `PreparedRecordsSchema`: definitions owned by the installation, not user values. Compare the [policy setting](../../plugins/conservative_tool_policy/settings.schema.json) and [OpenAI record types and slots](../../plugins/openai/records.schema.json) with the [settings schema tests](test/prepared_settings_schema_test.dart) and [record schema tests](test/prepared_records_schema_test.dart). The public [Settings package](../settings/README.md) owns their value semantics. |
| Expected backend participation | The assembler names the conservative authorization policy (conditional on its own boolean setting) and Model Configuration's unconditional Run model preference source. `PreparedPluginInstallation` retains expected extension IDs, not registrations. Check `PreparedPluginCatalogIssue` as well: an invalid declaration or failed backend is not an opt-out. See the [expectation tests](test/prepared_plugin_catalog_test.dart) and [host participation rules](../../docs/architecture/plugin-layout.md#expected-authorization-participation). |
| Backend consumption or apply control | `backendConsumedCapabilities` requests exact ID/major pairs, not a provider or an activation dependency; the [compiled consumer fixture's manifest](../../app/test/core/backend_capability_integration_test.dart) shows `consumesCapabilities` in use. For records, the [stock assembler's OpenAI declarations](../../tools/backend_artifacts.dart) request exact owned types, manual and managed slots separately, and host-only apply handlers. See `PreparedBackendCredentialSlots`, `PreparedRecordApplyHandler` and the [record opt-in tests](test/prepared_records_schema_test.dart). Consuming records grants neither credential access nor provider registration. |

An unconfigured, missing or empty root is valid; other root I/O failures
propagate. A bad envelope excludes the installation. A readable duplicate
`PluginId` excludes **all** conflicting installations, even if one later fails
validation. A bad component or declaration schema is rejected as a unit; healthy
siblings remain unless they depend on the rejected declaration. Aggregating
`catalog.settings` or `catalog.records` can still report cross-installation
conflicts. See [prepared snapshot boundaries](../../docs/architecture/plugin-layout.md#prepared-installation-snapshot).

### Change a frontend descriptor

1. In the [catalog parser](lib/src/prepared_plugin_catalog.dart), follow
   `_presentation` and `PreparedPresentationDescriptor` for a `role`, or
   `_extension` and `PreparedFrontendExtension` for a behavioral `kind`.
   Use the concrete type for constructor validation and `toJson()`. The
   [stock descriptor maps](../../tools/stock_frontend_descriptors.dart) show
   both sides: Source Editor's `PreparedMainContentPresentation` declares its
   Open action; `PreparedMainContentActionCommandExtension` references it
   without adding another operation or grant.
2. Check parse, round-trip and rejection cases in the [catalog tests](test/prepared_plugin_catalog_test.dart).
   For a saved credential presentation, use the [record schema tests](test/prepared_records_schema_test.dart):
   its descriptor must match a managed slot in the same installation.
3. Change the [frontend bootstrap](../../app/lib/frontend/application_frontend_bootstrap.dart)
   if admission or binding changes. For the Source example, the app, not the
   parser, checks the Command's exact sibling action before registration. The
   [frontend activation tests](../../app/test/prepared_frontend_activation_test.dart)
   cover that join and missing entrypoints. Parsing a descriptor neither
   executes it nor promises the view will render.

## Backend connection

[`PluginBackendHost` and `PluginBackendConnection`](lib/src/backend_connection.dart)
are the application-side interface to one shared child process and one plugin
generation, respectively. The host correlates requests and streams, reports
stderr diagnostics and observes process exit. Closing a connection requests
shutdown of that generation, fails its outstanding requests and reserves its
plugin ID until stop finishes. A shared-host exit instead affects **all** its
connections; malformed framed stdout causes the runtime to kill and reap the
child. For a framing failure, start with the [codec](lib/src/backend_host_protocol.dart)
and [frame tests](test/backend_host_protocol_test.dart); for pending calls or
shutdown, use the [connection tests](test/backend_host_connection_test.dart)
and [real isolate termination tests](../plugin_backend_host/test/plugin_termination_test.dart).

### Startup arguments

`PluginBackendHost.startPlugin` takes opaque argv and separately snapshots
resolved scalar settings and projected nonsecret records before callbacks or
awaits. The [application](../../app/README.md#normal-backend-startup), not the
transport, resolves those values for the exact installation. A startup managed
capture is separate: the issuer runs only after the exact connection's
credential service has been installed. Ordinary records are not that capture;
see [startup and live captures](../../docs/architecture/contracts-and-capabilities/credential-access.md#startup-and-live-captures).

## Ready registrations

A ready connection carries Capability and extension advertisements, possibly
none. [`PluginBackendActivation.registerAdvertised`](lib/src/extension_runtime.dart)
owns both registration phases. It uses the existing registries; a
`RemoteExtensionAdapter` supplied by the host validates point-specific metadata
and builds the proxy. On failure the composite activation revokes generation
infrastructure, rolls back only what this attempt acquired and closes the
connection. Rollback does not hide intermediate registry changes.

Standalone Capability or extension rollback and `retire()` leave the
connection and its infrastructure intact; `close()` revokes infrastructure
and stops the connection. Composite `retire()` blocks new use of both sets of
registrations and revokes infrastructure before awaiting cleanup; `close()`
also attempts connection shutdown even if retirement failed. Use `ownsProvider`
or `extensionOrigin` to check a captured registration's owner, not its semantic
ID. Termination retires owned registrations, never a same-ID replacement. The
[activation tests](test/extension_runtime_test.dart) distinguish these lifetimes.

### Capability groups

[`PluginCapabilityActivation`](lib/src/capability_runtime.dart) binds a
provider association to an exact sibling registration in the same publication,
not to an ID to resolve again. It can adopt matching original ready bindings
as a group or publish a new group on the same connection. Replacement checks
the candidates before retiring the old group. Success returns fresh bindings;
failure after retirement cannot resurrect the old ones. Retiring an old group
cannot affect its replacement, the connection or other registrations. See the [group and
association tests](test/capability_runtime_test.dart) and [publication lifecycle](../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#publishing-and-retiring-provider-groups).

**Registration retirement is not route retirement.** `connection.channelFor`
captures a connection, `ConfigurationContextId` and service. One generation can
serve several configured instances. Retiring a binding prevents new use of
that binding, not every call through a previously extracted channel. The
backend's [`AdeleConfigurationContextRouter`](../contract/lib/adele_contract.dart)
separately stops admission to the route and drains admitted work on its original
dispatcher. See the [route retirement tests](../contract/test/configuration_context_router_test.dart).

## Own-backend requests

[`OwningBackendChannel`](lib/src/owning_backend_channel.dart) lets a frontend
call allowlisted services on its **own** captured backend generation and
configuration route. The application supplies owner and presentation checks;
the channel revalidates at dispatch and settlement, including delivery on a
stream opened on listen. No peer lookup, fallback to a new generation or grant
to call back into the host. See [owning-backend admission](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#own-backend-frontend-requests)
and the [owning-channel tests](test/extension_runtime_test.dart).

## Operation-scoped host calls

In the reverse direction, a configured route is not host authority.
[`openHostInvocation`](lib/src/backend_connection.dart) grants an explicit
service allowlist on one connection. [`RemoteExtensionContext.invoke` and
`invokeStream`](lib/src/extension_runtime.dart) tie it to one operation and
the exact registration. Streaming starts on listen; settlement, cancellation
or retirement revokes the grant, including pending reverse calls and streams.
For a contextual unary Capability call, `bindHostInvocation` binds **one
attempt** to an existing configured channel and revokes the invocation on
terminal response receipt, before a later frame can call back. See the
[connection tests](test/backend_host_connection_test.dart) and [operation authority](../../docs/architecture/contracts-and-capabilities/operation-authority.md).

The caller owns the service dispatchers. When a dispatcher queues work, a
check at transport admission is too early: recheck the captured grant at service
entry before using it. The [Environment invocation adapter](../../app/lib/core/environment_capability_invocation.dart)
shows where the host validates the selection and closes its dispatcher.

## Generation infrastructure

`startPlugin(createInfrastructureServices: ...)` installs a separate service
allowlist on the actual connection, empty unless the caller supplies services.
It lasts beyond any one operation. An invocation token cannot be used for
infrastructure or vice versa. Startup failure, composite activation rollback
or retirement, stop and termination revoke infrastructure synchronously before
asynchronous cleanup. A replacement needs its own grant.

**Validate at service entry.** A dispatcher may have queued a call while the
grant was still live. Capture `connection.validateInfrastructureContext` in
the service and use `onInfrastructureRevoked` for generation-local cleanup.
Runtime settles pending host calls and streams without waiting for arbitrary
service code; the caller still owns the dispatchers and their cleanup.
Revocation does not undo admitted effects. The [queued-entry and revocation
tests](test/extension_runtime_test.dart) exercise this boundary; [infrastructure
access](../../docs/architecture/contracts-and-capabilities/infrastructure-access.md#service-specific-grants)
identifies the host that grants each service.
