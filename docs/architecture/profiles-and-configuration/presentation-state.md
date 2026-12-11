# Remembered Presentation State

Role: Canonical architecture for independent windows and Session presentation preferences.

## Independent live windows

Sharing a Project or Session does not share a window's live layout. Profiles can
influence which extensions participate; each open window owns its selected tabs,
pane arrangement, splitter positions and scroll state. Remembered local properties
seed future windows. Changing one may update that default, but must not rearrange
another open window. If one window remembers a splitter position while another
remembers a tab, neither may write a stale layout snapshot over the other's
change. Writes to the *same* remembered property may use last-writer-wins.

An extension's semantic identity does not change when it moves. Its remembered
state may stay dormant while the extension is unavailable and be used again when
it returns. Normal presentation actions do not implicitly save shared Profile
configuration. The accepted model does not prescribe a general workbench store,
layout key or garbage collection scheme.

## Session presentation preferences

The implemented service remembers one **Boolean for a canonical Session, semantic
owner namespace and local key**. The consumer owns the meaning and default. A
missing value is not `false`; neither reading nor subscribing writes a default.
The host validates the captured Session without resolving a strategy or
materializing its Environment. This is application-managed presentation state,
not an ordinary TOML setting, Session field, plugin strategy state, execution
evidence or public plugin storage API.

The [Project database](../product-model/project-storage.md) supplies the backing:
durable Project reopen preserves committed choices; an explicitly volatile Project
uses its lifecycle-owned temporary database, removed on close. Storage failure
propagates rather than choosing a default or switching stores. A detachable
observer sees matching committed changes in this lifecycle, not an initial event
or an unchanged write. Closing the lifecycle fences access and drops subscriptions.
Restoring a Boolean restores neither a window nor its selection.

For the consumer of this service, see [remembered singleton Main Content](../plugin-system/main-content.md#remembered-visibility):
a fresh attachment consults the choice; an explicit visibility change does not
rearrange other live attachments. To change the preference boundary itself, start
with [`SessionPresentationPreferences`](../../../app/lib/core/session_presentation_preferences.dart),
the [semantic key](../../../app/lib/core/presentation_preference_key.dart) and the
[isolation, durable reopen and volatile lifetime tests](../../../app/test/core/session_presentation_preferences_test.dart).
