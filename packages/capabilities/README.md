# ADELE Capabilities

[`adele_capabilities`](lib/adele_capabilities.dart) is the experimental public,
pure-Dart API for registering and selecting callable Action and Service
providers. Use `CapabilityRegistry` if you own an in-memory set of providers.
A hosted backend consuming or publishing Capabilities uses the [backend
facades](../plugin_backend_support/README.md) to work with the host's registry;
creating a local registry does not discover other plugins.

For generic typed contributions without callable-provider semantics, use the
[Plugin API's extension registry](../plugin_api/README.md#extension-registry).
This package depends on that public package, not Flutter or the internal host.
It does not implement Event delivery, configured service routing, Profile
preferences, or authorization. See [provider selection and associations](../../docs/architecture/contracts-and-capabilities/provider-routing.md)
for how the host uses its results.

## Register and select a provider

A `CapabilityKey` names a [Capability ID](lib/src/capability_id.dart) and an
exact positive major. Within that key, `ProviderId` identifies one provider,
not its plugin or a particular registration. A plugin can expose several
providers. Register a `ProviderDescriptor` with an available `CapabilityEndpoint`
whose `serviceId` matches the descriptor. Keep the `CapabilityRegistration`
returned by `register`: it owns that occurrence and supplies its exact `binding`
without another lookup.

| Need | Registry API |
| --- | --- |
| Show choices | `providersFor(key)` returns an immutable snapshot of available descriptors, not callable bindings. `changes` signals that consumers should rediscover; it does not replay history. |
| Choose a provider | `resolve(key)` selects by descending rank, then lexical Provider ID. With `providerId:` it must select that ID or fail; it never substitutes a sibling. |
| Open a specific configured provider | `resolveExact(key, id)` distinguishes a missing registration from an unavailable endpoint. It does not apply ordering. |
| Preflight a replacement | `validateRegistration(..., replacing: ...)` exempts collisions only with the exact current occurrences supplied, including ones with unavailable endpoints. It reserves nothing. The owner must still retire and register. |

## Use and retire an exact binding

Keep the `ProviderBinding`, not just the extracted endpoint. `endpointAs<T>()`
checks liveness, availability and type. Validate at invocation and relevant
asynchronous settlement boundaries: closing the registration does not dispose
an endpoint or revoke an already extracted channel. A same-ID replacement
never revives the binding. Use `isSameRegistration` or registration `owns` to
compare occurrences across resolution wrappers, not to test liveness.

Use `onRetire` to fence an idle resource synchronously when its binding goes
stale. Detach when no longer needed; subscribing after retirement fails. This
signal is not endpoint health monitoring. `CapabilityRegistrationGroup` lets an
owner `retire(binding)` without touching a foreign or replacement registration.
Closing the group fences all its live members before notifying observers in
reverse registration order; a throwing observer cannot leave a sibling live.

For selection, preflight and retirement changes, read
[`capability_registry.dart`](lib/src/capability_registry.dart) alongside the
[registry tests](test/capability_registry_test.dart). [Resolution and registration
errors](lib/src/capability_error.dart) distinguish failures a caller can handle.
