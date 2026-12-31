# Configured instances and provider selection

Role: Canonical architecture for how saved definitions become Session preferences or changes to a running provider.

A record is a durable definition. Its owning plugin interprets it: a provider
record can describe a logical account or endpoint, while a Model Preset names a
provider to use. Neither is an executable binding. One active plugin generation
can expose several configured instances without another installation or process
per account ([ADR 0017](../../adr/0017-one-plugin-runtime-may-expose-multiple-configured-capability-instances.md)).
Its `configurationContext` identifies live configured state *within that
generation*. Several services can share it. It is not the record ID, a provider
preference or permission to use host services.

**Availability** asks which instances may participate here. **Preference** asks
which compatible, available instance the host should choose. Making an account
available need not prefer it; preferring it cannot make it available. Profiles
may influence both in the accepted design, but today's [provider resolution](../contracts-and-capabilities/provider-routing.md#selecting-a-provider)
is not Profile-aware. Providers do not declare themselves globally primary. A
registration advertises a callable route, not credential presence, successful
authentication or compatibility with a particular model.

## Model Presets

Model Configuration owns the [preset definition](../../../plugins/model_configuration/records.schema.json)
and the Session's choice of preset. They are edited separately:

- **In Global Settings**, a preset names one configured inference `ProviderId`,
  its exact provider-local model ID and optional reasoning effort. Omission
  leaves the provider default alone; `none` is an explicit request. The preset's
  stable record ID is independent of all three values and its display name.
  Installation declares the collection; it does not seed, select, reserve or
  recreate user-deleted presets. Saving a preset does not create its target or
  select it for a Session. The pair can be authored without credentials, a live
  provider or a [Model Catalog](../contracts-and-capabilities/provider-routing.md#model-catalog).
  Catalog results aid authoring; they are not a condition of saving a valid reference.
- **In the Session**, [choosing a Model Preset](../../../plugins/model_configuration/README.md#choosing-a-model-preset)
  stores only the preset ID or null, with a revision, in the
  plugin's Session-associated Project storage. An untouched Session has no
  preference. Selecting an ID requires observing that exact definition; a
  partial list can establish presence but not absence. Explicit clearing needs
  a current revision, not a readable catalog. Deletion itself leaves stored IDs
  intact. A separate [resolution request](../plugin-system/persistence.md#session-selections)
  can reconcile a null or missing choice against configured presets, without
  checking provider availability or model readiness. An unreadable choice is
  unknown, not null. After an unconfirmed write, read the selection again rather
  than replaying the write. See the [selection owner](../../../plugins/model_configuration/packages/backend/lib/src/model_preset_selection_backend.dart)
  and its [conditional update tests](../../../plugins/model_configuration/packages/backend/test/model_preset_selection_test.dart).

For each new Run, [Model Configuration](../../../plugins/model_configuration/packages/backend/lib/src/model_preset_run_preference_backend.dart)
reads the Session choice. A confirmed null leaves the normal desktop without a
selected model. For a stored ID, the plugin must find the definition in a fresh,
authorized observation of **presets**, not of the provider's models. A confirmed
missing definition, an ID omitted from an incomplete observation, or a failed
read stops preparation; none clears the choice or selects a substitute. The
plugin returns authored values, not an endpoint. The [execution host](../execution-model/inference.md#run-model-preferences)
alone resolves and retains the exact binding, model and effort for the Run,
including continuations after approval. Editing, deleting or switching a preset
changes future capture, not an active Run. A retired binding fails on a new
call rather than following a same-ID replacement. See the [desktop Run cases](../../../plugins/model_configuration/packages/frontend/test/desktop/model_preset_run_cases.dart).

## Applying confirmed record changes

Saving a record and applying it to a running backend have **separate outcomes**.
For a type with a declared apply handler, [Global Settings](../../../app/lib/ui/settings/record_collection_panel.dart)
requests apply for that record only after confirmed Create, Save, Delete, or
manual credential Attach, Replace, Establish Local or Forget. Drafts, Check,
Reconcile, Reload, scalar Save/Reset, direct store calls and external edits do
not request apply. Neither do failed, conflicted or uncertain writes. A
successful credential reconciliation establishes local state, not runtime state.

The [apply coordinator](../../../app/lib/core/record_apply_coordinator.dart)
targets the private handler declared for that owned, consumed record type on
the exact prepared installation's captured live backend. It checks that owner
before dispatch and before accepting the reply. Only the stable record ID is
sent; the backend reads and interprets **current** configuration, not a copy of
the draft or the bytes from the triggering save. No handler means persistence
only. If the owner is unavailable, the app does not start it, substitute another
installation or redirect the request to a new generation. For the private
control route, see [configured routing](../contracts-and-capabilities/publication-and-routing.md#configured-routes).

| Runtime outcome after a confirmed write | Consequence |
| --- | --- |
| Acknowledged preflight rejection | The attempt did not replace the old registrations. Retry requests runtime application only; it never repeats the file or credential mutation. |
| Confirmed application or no change | Report the result even after record deletion. Pending or unconfirmed old-route cleanup is separate from new publication and is not a reason to apply again. |
| Unknown publication, or no trustworthy acknowledgement | Fence further applies to that exact backend generation until restart, including applies for other records it owns. A deadline ends the wait, not backend work. Neither timeout nor a late reply proves rollback or makes Retry safe. |

Runtime failure never undoes confirmed persistence. Apply does not authenticate
an account, select a Session model or retarget a Run. The [coordinator tests](../../../app/test/core/record_apply_coordinator_test.dart)
cover rejected, superseded and lost acknowledgements and isolation from other
backends.

## Configured OpenAI providers

OpenAI illustrates the distinction between a saved account and a live route.
Its backend can publish a valid OpenAI API or ChatGPT record as an associated
inference/catalog pair in one generation without reading a credential, signing
in or discovering models. No secret or credential reference is advertised. The
API-key revision reads its manual slot on demand, using its original startup
reader or its refreshed scope, not falling back between them. A ChatGPT revision
selects from the managed capture's **own** records, even at startup, and shares
one authentication lifecycle between its two services. Startup, apply, catalog
and inference never implicitly sign in,
establish a missing association or switch accounts or billing routes.

A [targeted refresh](../../../plugins/openai/packages/backend/lib/src/openai_configured_refresh.dart)
captures current records and corresponding credential authority together. It
prepares only the selected record's pair on a fresh generation-local route.
Provider IDs can stay the same; the route, registrations and association do not.
Even if ordinary values are unchanged, credential authority may have changed.
A missing key does not delete an otherwise valid record. Only a **complete**
observation can establish absence and retire a missing record's pair. An omitted
target in an incomplete observation, a type mismatch or failed validation is not
permission to retire it. Healthy siblings are not refreshed or evicted.

Before retirement, a rejected candidate leaves the old registration in place;
its credentials may still be stale. After retirement, replacement
failure means unavailable, not resurrection. If publication is uncertain,
OpenAI fences further refresh until restart and retires routes that may have
participated; unrelated routes remain usable. Retired routes keep the
dependencies needed by already-admitted work until it drains, including work
on a candidate whose publication was not acknowledged. Retaining a credential
scope preserves its lifetime, not its freshness or authorization. See the
[publication and retirement rules](../contracts-and-capabilities/publication-and-routing.md#replacement-failures)
and [OpenAI refresh tests](../../../plugins/openai/packages/backend/test/openai_configured_refresh_test.dart).

Deliberate ChatGPT account changes use [OpenAI's authentication controls](../../../plugins/openai/packages/backend/README.md#configured-authentication-controls),
not record apply. Before a change can take effect, all affected local revisions,
even uninitialized or draining ones, must stop admitting credential use. This
cannot retract HTTP already submitted. Routine verified rotation stays within
the selected lifecycle; a deliberate change needs fresh publication. Protected
credential settlement and publication can fail independently: a lost publication
reply neither undoes a settled credential change nor authorizes repeating sign-in.
