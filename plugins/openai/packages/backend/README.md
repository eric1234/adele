# OpenAI Model Provider Backend

`openai_model_provider_backend` is the pure-Dart OpenAI Responses implementation
of public `adele_model_provider`. It runs as a prepared AOT backend through the
shared plugin host, not as linked Flutter application code. `OpenAiModelProvider`
has three request profiles: public API-key Responses; the separately configured,
experimental ChatGPT/Codex route; and official Sign in with ChatGPT (SIWC)
Responses. The experimental route is interoperability support, not the documented
third-party SIWC contract.

Normal stock composition exposes associated inference/catalog pairs for configured
**OpenAI API** and **ChatGPT** records. With no provider records the backend can
start and accept later record changes without advertising a pair. Advertisement
does not read a secret, open a browser or authenticate. The backend owns OpenAI
protocol and authentication; the host authorizes record credential access and owns
OS storage. See [desktop model selection](../../../../app/README.md#model-selection-for-a-session)
for how a Session selects one of these providers. The [direct development routes](#direct-development-routes)
are not desktop defaults.

## Sign in with ChatGPT development command

The [official open-source SIWC flow](https://developers.openai.com/siwc/token-sharing-open-source)
is independent of the experimental provider above. This development command uses
its own in-memory authentication; it does **not** sign in a [configured ChatGPT
record](#configured-siwc-instances). Do not use the experimental login command,
its credential file, API keys, or Codex configuration for this flow.

**Before live use:** A maintainer must establish that ADELE qualifies for this
integration. Public source visibility alone is not an open-source license. No
project license or pre-processing privacy notice is established here. Review the
[SIWC Terms](https://openai.com/policies/sign-in-with-chatgpt-terms/), including
app identity, applicable licensing (and the linked devkit license), privacy and
security obligations, and the no-charge requirement for plan use. The protocol
implementation does not incorporate the OpenAI devkit. Present a legally adequate
privacy notice **before** processing account data; provide necessary disclosures,
consents and controls. The command's prompts are not a privacy policy or an
agreement on anyone's behalf. For a paid or remotely hosted application, consult
OpenAI rather than assuming the OSS preview applies. Use only an eligible account
and workspace, in the user's own local desktop runtime, for that user's request.
Do not pool accounts, bypass limits or run this command from CI, a remote agent,
or a shared service.

### Running the local probe

After meeting those prerequisites, with the pinned SDK, a system browser, and an
available IPv4 loopback port, run from the checkout root:

```sh
dart tools/adele.dart bootstrap
dart run plugins/openai/packages/backend/bin/openai_siwc_development.dart live
```

1. Type `Continue with ChatGPT` to create or reuse the host ID and open OpenAI's
   sign-in and registration screen. Check the ADELE name, workspace and permissions
   in the browser. The command never asks for a password, cookie, code or token.
2. Look for `Identity verified. ChatGPT plan authorization: granted.` A verified
   sign-in can instead say `not granted`; no discovery or inference follows it.
   Only add `--returning` to test a second sign-in with the **same** issued
   client and host in memory; it is unnecessary for investigating a probe failure.
3. Type `Run one probe` only to authorize use of your ChatGPT plan or applicable
   credits. The probe requests the account's `/v1/models`, selects the first
   `visibility: "list"` slug in server order, and sends one fixed text prompt to
   the public `/v1/responses` endpoint with explicit input, `store: false`,
   `stream: true`, and no tools. It sends no repository content. It reports
   `Model discovery and streamed assistant response completed.` and the requested
   and service-reported model (or `not reported`), not generated text. It does
   not retry inference, change model or charge an API-key account on failure.
4. Skip the probe, finish it, or interrupt with Ctrl-C to end the test. For
   each renewable session the command posts the refresh token and its issued
   client ID to the revocation endpoint from OpenAI discovery. Only an empty
   HTTP 200 confirms revocation. A temporary failure gets one retry; if you see
   `Remote revocation not confirmed`, or the process was killed after consent,
   disconnect ADELE in ChatGPT Settings. Review app usage and limits at
   [ChatGPT Settings > Usage](https://chatgpt.com/settings/usage).

For a failed probe, report the `Probe:` lines, the fixed failure classification
and the cleanup outcome. The lines distinguish an HTTP request starting, a
response arriving, an accepted catalog, selection, and stream validation. They
include only bounded evidence such as status, a media-type category, known
field shapes, counts and the selected model after validation. A 200 response,
model selection or partial text is not completed inference. If an inference
200 omits `Content-Type`, `validating_untyped_stream` means the probe will check
the body using the same bounded SSE and completion rules. An explicit non-SSE
media type is still rejected. No verbose or raw
response mode is needed; do not share network traces or browser URLs.

**Revocation is not registration deletion.** A later process remembers the
host, **not** the issued client or account mapping, so another initial sign-in
can create another workspace-bound registration. Prefer one process with
`--returning`; avoid repeated test registrations and review unused connections
in ChatGPT Settings. Local token references are dropped, not securely zeroized.
Do not retain authorization URLs, browser traces, callback data or token responses
as validation artifacts.

### Authenticated model catalog

[`SiwcModelCatalog`](lib/src/siwc_model_catalog.dart) implements ADELE's existing
`ModelCatalogService`. Bind it and `OpenAiModelProvider.siwc` to **one**
[`SiwcAuth`](#renewable-session-ownership) for the selected registration.
Each `listModels()` acquires current plan authorization on demand. Concurrent
inference and discovery can share one rotating exchange; neither consumer
owns the renewal. Closing a catalog settles its calls without signing out,
revoking, or cancelling an inference consumer. Stock startup advertises this pair
for each valid configured ChatGPT record, without opening its authentication owner.

Each call makes a fresh `GET https://api.openai.com/v1/models`. The bearer is
checked after the connection opens, immediately before submission. Only an
eligible **identical credential snapshot** may publish the response: expiry,
sign-out, reauthorization, or a concurrent rotation can invalidate a pending
observation. A subsequent explicit call can use the new revision after rotation;
a new sign-in requires a new binding. There is no catalog cache, polling, redirect,
retry (including on 401), custom endpoint, account-routing header, or API-key fallback.
The operation owns its HTTP client. A 45-second absolute deadline bounds connection
and body together; limits are 4 MiB for the catalog and 16 KiB for an error envelope.

The [SIWC model-list guide](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)
documents `models`, not the API-key `data` envelope. Discovery returns exact visible
`slug`s (`visibility: "list"`) in server order. Missing or null `display_name` stays
null; a supplied label must be nonblank, bounded, and free of control/format
characters. Neither IDs nor labels may reflect the authenticating session's private
values. All rows, including hidden ones, count toward the 1,024-entry limit; the
existing SIWC slug syntax and [public catalog bounds](../../../../packages/model_provider/README.md#model-catalog)
apply. Duplicate visible IDs or malformed data reject the entire observation.
No visible rows is a successful empty observation, not a failed request.
The guide specifies no descriptive field or reasoning-effort schema. Descriptions
are therefore null; Codex fields and other undocumented metadata are ignored.

The [deployment checklist](https://developers.openai.com/api/docs/guides/deployment-checklist#set-up-reasoningeffort)
lists these complete model-specific explicit effort sets. SIWC uses the public
Responses endpoint; its [preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
do not specify a narrower effort set. Hints apply only to **exact IDs actually listed**:

| Visible model | Explicit choices, in inference enum order |
| --- | --- |
| [gpt-6.2-astra](https://developers.openai.com/api/docs/models/gpt-6.2-astra), [gpt-6.2-sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol) | `low`, `medium`, `high`, `xhigh`, `max` (no `none`) |
| [gpt-6.1-terra](https://developers.openai.com/api/docs/models/gpt-6.1-terra), [gpt-6-luna](https://developers.openai.com/api/docs/models/gpt-6-luna) | `none`, `low`, `medium`, `high`, `xhigh`, `max` |

Other IDs have unknown support (`null`), not known-empty choices. These are not
account guarantees, defaults, summaries, or evidence of native reasoning replay.
The [tool proof](#validating-provider-tool-continuation) exercised `medium` on Sol,
not every documented choice. Selection is a consumer concern: the text probe
shares the decoder, while the provider-level proofs use the catalog service itself.

Failures use fixed messages and empty details. Missing/invalid credentials and
missing plan permission are distinct messages under `authentication` (there is
no catalog `permission` code). `unavailable` distinguishes retired/changed access
from temporary service or renewal failures by message. Usage limits map to
`rate_limited`, unsupported routes to `unsupported_discovery`, network/deadline
failures to `transport`, and invalid/oversized catalogs to `malformed_response`.
Other HTTP rejections are `provider_failure`. Only recognized structured SIWC
service codes refine the HTTP status; error prose and bodies are not diagnostics.

### Validating live discovery

After the [local-use prerequisites](#sign-in-with-chatgpt-development-command)
and bootstrap, run this **instead of** `--returning`, `--tool-continuation`, or
the long renewal proof:

```sh
dart run plugins/openai/packages/backend/bin/openai_siwc_development.dart live --catalog --model gpt-6.2-sol
```

Type `Continue with ChatGPT`, grant plan use and renewable access, then type
`Run catalog proof`. The command reports the visible count and each visible model's
projected ID, label and known effort choices (or `unknown`). It sends one short fixed text
invocation through the sibling provider. Success requires completed nonblank
assistant text and a service-reported model (reported separately from the requested
model). Cleanup reports revocation and checks the development state directory.
An explicit unavailable model fails; omitting `--model` prefers Sol if listed,
otherwise the first visible model. Do not retain response text, browser URLs,
raw JSON, credentials, or account identifiers as evidence.

**Live evidence:** With verified identity and plan permission granted, the
maintainer's catalog returned eight visible models. Four had the documented
effort sets above; `gpt-6.1-sol`, `gpt-6-astra`, `gpt-6-sol` and `gpt-5.6-luna`
remained unknown. These are projected hints, not effort choices exercised by
this run. One text invocation using the same authentication owner completed:
both the requested and service-reported model were `gpt-6.2-sol`. Sign-out
confirmed renewable-session revocation; the client registration remained.
The command verified that its development state contained only the host ID and
empty lock file. The separate [renewal proof](#validating-live-renewal) exercised
real rotation; the short catalog proof did not repeat it.

The `active-sample` line reports **UTF-8 byte counts only** for the access,
refresh and ID tokens, registration, verified authentication-continuity metadata,
and scopes/lifetimes. Its estimate adds keys, quotes, escaping and delimiters
for a hypothetical compact JSON object; no bundle is serialized. It models
space-separated scopes, decimal timestamps and omitted nulls. The total excludes
any host record-binding envelope or retained session-cleanup state.

| Active-session sample | UTF-8 bytes |
| --- | ---: |
| Access token | 2,106 |
| Refresh token | 196 |
| ID token | 1,157 |
| Registration metadata | 174 |
| Verified authentication-continuity metadata | 98 |
| Granted scopes and lifetime metadata | 129 |
| Estimated compact JSON overhead | 296 |
| **Estimated active bundle** | **4,156** |

The three tokens alone totaled **3,459 bytes**. The estimated active bundle
exceeded the then-current 2,560-byte protected-value limit by **1,596 bytes**.
The [internal store](../../../../packages/credential_store/README.md) now has
more headroom, but the existing manual slot still limits its whole envelope to
2,560 bytes. This sample establishes neither a maximum token size nor a durable
storage format, and the development client does not persist this bundle there.

### Validating provider tool continuation

After meeting the same local-use and privacy prerequisites, select the tool test
**instead of** the text probe. From the bootstrapped checkout:

```sh
dart run plugins/openai/packages/backend/bin/openai_siwc_development.dart live --tool-continuation --model gpt-6.2-sol
```

Type `Continue with ChatGPT`, complete browser authorization, then type
`Run tool continuation` to authorize the two model invocations. An explicit slug
must be visible in this account. Without `--model`, the test prefers `gpt-6.2-sol`
if visible, otherwise the first visible slug. A rejection never changes the model.
The command declares two local functions but executes only a validated echo
proposal. It derives a receipt from each actual call, appends the completed outputs
and correlated outcomes in order, and requires the final assistant text to return
the receipts. There is no repository input, shell or project tool execution.

Look for `Tool validation:` lines for `proposal` and `continuation`, including
requested and service-reported model IDs. Success ends with `outcome-confirmed`,
the outcome count and counts of native items and encrypted reasoning items sent
back, followed by the revocation result. Zero is a valid observed count, **not**
evidence of encrypted replay. Replaying an item does not prove the service used
its internal reasoning. Report stage/condition and cleanup, not raw responses,
argument values or encrypted data. The original text-only control remains `live`
without flags; neither it nor `--returning` is required for the tool test.

**Live evidence:** The maintainer's tool validation discovered 12 catalog entries
(8 visible). Both invocations requested `gpt-6.2-sol` with `medium` effort and
reported `gpt-6.2-sol`. With two functions declared in `adele`, the first
invocation returned one validated echo proposal. The second returned the exact
receipt from its correlated outcome. Renewable-session revocation was confirmed;
the client registration remained.

The first invocation returned no native items, so the continuation replayed zero
encrypted reasoning items. Encrypted replay and multiple proposals in one response
are covered by deterministic fixtures, not by this live run. The separate live
text-only control completed with an HTTP 200 that omitted `Content-Type`.

### Official Responses profile

[`OpenAiModelProvider.siwc`](lib/openai_model_provider_backend.dart) binds one
authentication lifecycle. Each HTTP attempt acquires authorization from the
[renewable owner](#renewable-session-ownership) and rechecks its exact snapshot
after acquiring the connection, immediately before sending the bearer. This
requires the returned `chatgpt.tokens.use.direct` grant and an unexpired access
token. Only `POST https://api.openai.com/v1/responses` is used. No redirect,
account-routing header, turn-state header, API-key fallback or account selection
is available. The small probe's total body/time caps
do not govern model invocations; the shared [stream lifecycle](#streaming-reliability)
does. Only the development proof adds a whole-test deadline.

The [SIWC preview requirements](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
take precedence over options in the general Responses reference. SIWC uses
`store: false`, `stream: true` and explicit ordered `input`, not
`previous_response_id`. Nonempty ADELE instructions are the first developer
message: [GPT-6.2 places top-level turn instructions after input](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged),
whereas unchanged reusable guidance should keep its place before replayed history.
An explicit output-token cap, provider options or invocation-native continuation
fails before HTTP rather than weakening the request.

Ordinary [functions](https://developers.openai.com/api/docs/guides/function-calling)
are the ordered `tools` of one `{type: "namespace", name: "adele", ...}`
definition. An empty list stays empty. `strict: false` preserves optional schema
fields; `tool_choice: none` disables calls without redefining tools. A completed
call must identify an enabled, declared name in that exact namespace. ADELE sees
the unqualified name, argument object and call ID. Native metadata retains the
namespace and any noncanonical argument JSON spelling for replay. Calls (possibly
several) are proposals, not execution authority. A correlated outcome becomes a
`function_call_output` for its original `call_id`.

Explicit effort, summarized reasoning and encrypted continuation are independent.
The [reasoning guide](https://developers.openai.com/api/docs/guides/reasoning)
documents `medium` for [GPT-6.2 Sol](https://developers.openai.com/api/docs/models/gpt-6.2-sol)
and rules out `none` for both 6.2 Sol and Astra. SIWC sends the exact requested
effort or fails; unknown account/model combinations remain subject to service
rejection. It does **not** request a summary on 6.2 Sol. It uses the shared exact
summary list plus the guide's 6.2 Astra example. Encrypted reasoning is now a
documented stateless default; the existing explicit `reasoning.encrypted_content`
include is still supported. Replay uses the returned native item, not its display
summary or invented content.

A 200 may omit `Content-Type` but a declared non-SSE media type is rejected.
Neither a partial item nor `[DONE]` settles a response. A successful invocation
requires completed-item evidence and an explicit completion; no assistant text
is synthesized for a tool-only response. Untyped non-stream bodies do not earn
an EOF retry. The shared provider otherwise permits at most one transport retry
before publication, never after an observation or output. A 401 never triggers
the experimental credential recovery path.

[SIWC errors](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)
stop the invocation, whether returned as an HTTP rejection, `error`, or
`response.failed`. Structured subscription and signed-context codes distinguish
authentication, permission/policy, usage limits, unavailable routing/usage and
unsupported capabilities. Direct admission `detail` prose is not a code. Failure
evidence uses HTTP status, bounded safe identifiers, known codes/parameters and
fixed messages, not remote bodies. For a usage limit, consult ChatGPT Settings >
Usage; do not retry the same rejection or switch billing.

### Identity, permissions and storage

[`startSiwcAuthorization`](lib/src/siwc_authorization.dart) binds
`http://127.0.0.1:<available-port>/auth/callback` before opening the system
browser. Each attempt has new state, OIDC nonce and PKCE S256 material and a
five-minute deadline. Only the first registration uses `dynamic_agent_client`
and `agent_name_hint=ADELE`. The [code exchange](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)
uses the issued client ID, original verifier and redirect, and public API
resource. `package:oauth2` fixes its grant's client ID **before** authorization
and does not include `resource` in the exchange; SIWC uses a small separate
form exchange rather than rewriting library requests. An explicit `invalid_grant`
can start one fresh browser authorization with the tentative client; a code is
never retried. Bind/launch errors, cancellation, denial and failed verification
cannot replace a previous session. The CLI deliberately omits login hints:
in particular an ID-token hint must never be passed to a desktop opener in argv.

[`verifySiwcSession`](lib/src/siwc_session.dart) fetches current signing keys
through trusted OpenAI discovery for each sign-in. It verifies the ID token's
RS256 signature using `package:jose`, its issuer, issued-client audience, nonce,
subject and validity before exposing a registration. Verify the local clock if
validity checks fail. The account key is issuer and subject; email is only an
optional display hint. Neither identifies the workspace without the issued
client ID. Returning authorization must verify the same registration. The access
token is opaque. Only the **returned** `chatgpt.tokens.use.direct` scope enables
the probe. `earliest_refresh_at`, when supplied, is retained as server metadata;
the [token reference](https://developers.openai.com/siwc/token-sharing-open-source/token-reference)
does not specify units and the command does not schedule refreshes.

In the development command only a random UUIDv4 `urn:uuid:` host identifier and an empty coordination lock
are saved, independently of Task worktrees. The [host-ID guide](https://developers.openai.com/siwc/token-sharing-open-source#a-client-vs-an-agent-host)
prefers a JWK thumbprint, but supports UUIDs without generating another key.
On Linux the file is `${XDG_STATE_HOME:-$HOME/.local/state}/adele/state/development/openai-siwc/host-id`;
on macOS and Windows it is `development/openai-siwc/host-id` under the ADELE
local-state root. Use a private, user-controlled state directory. First creation
uses the same exclusive publication protocol as the configured instance below,
but never reads its identity. On malformed or
inaccessible state, inspect the file and permissions rather than rotating it;
deleting it changes the host identity.

### Renewable session ownership

Create **one** [`SiwcAuth`](lib/src/siwc_auth.dart) for the selected registration
and share its bindings, not its starting token set, with provider consumers.
The registration identifies the host, issued client and verified issuer/subject.
A binding identifies a particular sign-in by a random lifecycle ID in the
protected state. The host's independent credential revision changes without
replacing that sign-in on normal rotation. A binding cannot follow a
new sign-in, even to the same registration. Closing a provider or cancelling an
invocation fences its HTTP work, not another consumer's shared renewal. Each
submitted attempt keeps its own reflection guards through stream settlement.

The [session protocol](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions)
calls for renewal near access expiry, not a specific timestamp or polling
interval. On demand, ADELE renews in the last 10% of the validated lifetime,
capped at five minutes (normally minute 55). `earliest_refresh_at` remains
opaque. One form POST sends the current refresh token, its issued client ID,
the refresh grant type and the public API resource; no `scope` or client secret.
There is no transport retry. Access tokens normally last one hour; the service
renews the refresh token's 30-day lifetime on each successful rotation. Access
expiry comes from this exchange's `expires_in`, conservatively measured from
the start of the request. Neither token is decoded for permissions or expiry.

A valid replacement includes **both new tokens**. Omitted scope retains the
previously verified grant ([OAuth 2.0 sections 5.1 and 6](https://www.rfc-editor.org/rfc/rfc6749#section-6));
an explicit subset takes effect and expansion is rejected. No plan permission
means no inference. An absent ID token retains the verified identity and last
ID-token hint, regardless of that hint's expiry. A supplied ID token must pass
fresh trusted signature verification and [OIDC refresh checks](https://openid.net/specs/openid-connect-core-1_0.html#RefreshTokenResponse):
same issuer, subject, audience and authorized party; valid times, original
authentication time where present, original nonce if returned, and a valid
`at_hash` of the new access token if supplied. Only the complete validated set
can replace the captured lifecycle and revision.

| Refresh outcome | Admission and recovery |
| --- | --- |
| Confirmed unusable refresh token (`invalid_grant`, `invalid_refresh_token`, `token_expired`, `refresh_token_expired`, `refresh_token_invalidated`, `refresh_token_reused`) | Clear the token set. Explicitly sign in to the retained registration. |
| `invalid_client` | Persist invalid registration status, disabling admission. Keep only revocation material; do not dynamically register another client. |
| HTTP 429 or explicit temporary OAuth rejection | Keep credentials. Fail the shared attempt; later demand may retry after a 30-second cooldown. |
| Explicit too-early rejection | Admit only the still-valid bearer and defer the next renewal to expiry. If already expired, fail and cool down. Never infer timing from error prose. |
| Unknown rotation (lost connection, deadline/cancellation, ambiguous gateway response, malformed 200, or replacement verification failure) | Fail closed, including for the old access token. Do not submit that refresh token again. Sign in explicitly. Revoking a last-known token cannot confirm revocation of an undelivered replacement; disconnect ADELE in ChatGPT Settings. |

Refresh waiters share the same success or failure. Explicit reauthorization
blocks new admission and waits for rotation to settle **before** starting the
browser exchange. It uses the retained registration even after sign-out, without
a manufactured session. Failed sign-in does not publish over the current one.
Only an explicit choice to enable plan permission requests `prompt=consent` with
the full scope set: the [current consent guidance](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)
reserves `force_reconsent=true` for integrations with confirmed deployment.

Sign-out fences admission immediately, then drains admitted credential-changing
work. A late validated replacement is settled first; sign-out must reserve the
authoritative latest credentials, not revoke an earlier snapshot.
Sign-in cannot start during cleanup. Distinct refresh tokens from previous
explicit sign-ins are held only for revocation at sign-out, never for inference
or renewal. Unlike a rotated predecessor, such a session may still be renewable.
After eight distinct prior sessions the owner requires sign-out before another
sign-in rather than silently discarding cleanup authority. The
[revocation exchange](https://www.rfc-editor.org/rfc/rfc7009#section-2)
uses trusted discovery, the issued client ID and `token_type_hint=refresh_token`;
temporary failures get at most one retry with backoff. Regardless of the remote
outcome, confirmed local sign-out clears **all** token material and retains the
registration. An unconfirmed revocation also leaves a protected uncertainty flag:
disconnect ADELE in ChatGPT Settings if complete remote cleanup matters. Failure
to confirm the local write is **not** a successful sign-out. Admission stays fenced.
`retire()` releases local authority and transport; it does **not** revoke durable
authentication. The development command explicitly signs out its in-memory owner.

### Protected association and restoration

[`SiwcManagedStore`](lib/src/siwc_store.dart) retains a lease on a live
`adele.credentials` configuration capture. Its explicit `capture()` helper takes
a fresh capture; configured instances instead use their original selection. The
adapter selects one managed slot of the expected record type; an inference
request, model slug, startup record map or token cannot select credentials. The
[host](../../../../docs/architecture/profiles-and-configuration.md#managed-mutation-reservations)
owns physical storage, binding, revision checks, cross-process exclusion and the
durable pending marker. The plugin neither names a native key nor duplicates the
host journal. Composition must close a stale capture, not silently follow a record
edit. An acknowledged **Attach** of unregistered state requires a new, explicit
capture of the intended record. **Establish** requires confirmed missing local
contents. Neither admits a browser or replaces invalid or inaccessible state.

[`SiwcProtectedState`](lib/src/siwc_protected_state.dart) is the current internal
payload, not a configuration or import format. It binds the host, issued client,
issuer and subject to the verified grant, optional email hint, token set, original
acquisition and expiry, opaque refresh metadata and ID-token continuity facts.
Registration without a session, invalid client, reauthorization required and an
active session without plan permission are distinct. A ready envelope does not
authorize inference. All these facts, including bounded prior renewables and
unresolved cleanup evidence, stay inside the protected value. Strict decoding
accepts only a managed payload, not a user-supplied JSON string. It rejects
duplicate, foreign, contradictory or oversized contents. The plugin bounds its
payload to 60 KiB of UTF-8 before host escaping. The host enforces
65,536 UTF-8 bytes for the **entire escaped envelope**, not just the plugin payload;
even a locally encodable candidate can be refused. Nothing is truncated.

Restoration trusts the host-mediated protected association to carry facts the
plugin previously verified. It does not authenticate an arbitrary assertion. It
doesn't contact the issuer, reset token lifetimes, require a retained ID token to
still be current, or match its old `at_hash` to a rotated bearer. Every newly
received assertion still goes through the verifier. Invalid stored state fails
closed, without automatic login, account replacement or billing fallback.

An explicit browser sign-in or a demand-driven renewal first obtains a normal
reservation: only **verified publication of pending state** admits the external
operation. Refresh waiters on one owner share the result. A competing owner may
get `busy`; stale evidence is never a license to submit a refresh token. Only a
fully verified replacement committed under that reservation is eligible. Acquisition
reads again after renewal; a peer's validated rotation within the same lifecycle
is eligible, but a new sign-in requires a new binding. Each HTTP attempt checks
again after opening its connection, and discovery checks again before publishing.
There is no lock throughout inference: a validated request may be admitted just
before another process changes credentials. Already transmitted HTTP cannot be
retracted. Streams retain their attempt snapshot without keyring reads per event.

A conclusively harmless rejection restores ready state with `confirmNoEffect()`.
An uncertain exchange leaves the host's pending marker intact. A failed or lost
commit acknowledgement does not imply rollback: the owner fences itself and never
publishes memory-only credentials, retries that exchange, or revokes a possibly
committed replacement. Explicit reconciliation on an intended capture establishes
the **local** state only. Recovery requires a recovery reservation to expose retained
contents. Reconnect uses fresh browser authorization, never the old refresh token;
it retains the verified mapping if one exists and establishes a new lifecycle.
Interrupted first registration can leave an unknown remote client. Recovery cannot
claim to clean up unknown credentials or declare a prior operation harmless.
Conditional Forget removes the local association only.

`openai_model_provider_backend` tests exercise the shared owner with controlled
signed assertions, clocks, concurrent demand and settlement faults. The
[prepared SIWC fixture](../../../../app/test/core/prepared_siwc_integration_test.dart)
uses the actual AOT backend, managed host transport and loopback OAuth, catalog and
Responses services. It uses deterministic protected storage for write gates and a
separate [disposable Secret Service run](../../../../docs/development/testing.md#credential-storage-checks)
for actual restart persistence. The fixture can explicitly establish synthetic
authentication. The stock backend's [configured controls](#configured-authentication-controls)
use the same protected lifecycle. API-key and experimental routes keep their own lifecycles.

### Validating live renewal

After the [local-use prerequisites](#sign-in-with-chatgpt-development-command)
and bootstrap, use one interactive local terminal outside CI:

```sh
dart run plugins/openai/packages/backend/bin/openai_siwc_development.dart live --renewal --model gpt-6.2-sol
```

Type `Continue with ChatGPT`, grant plan use and renewable access, then type
`Run renewal proof`. Leave the process running until the real renewal window
(normally about 55 minutes; Ctrl-C starts cleanup). It requires a published
replacement, discovers models with the renewed bearer, and sends one small
text invocation through the bound provider. The explicit slug must be visible;
a rejection never selects another model. Success requires completed assistant
text and a service-reported model, followed by confirmed revocation and a
host-ID-only check of the command's development state directory. Report fixed
stage/condition, requested and service-reported model, and cleanup outcome; do
not retain browser URLs, responses or token values.

**Live evidence:** In the maintainer's local run, identity verification succeeded
and plan access was granted. The command reported 3,288 seconds until the renewal
window, then validated and published replacement credentials. Model discovery
with the renewed bearer returned HTTP 200. `OpenAiModelProvider.siwc` completed a
text response; the requested and service-reported model were both `gpt-6.2-sol`.
Sign-out confirmed revocation of the latest renewable session without deleting
the registration. The command verified that its development state directory
contained only the original host ID and the empty lock file.

## Declarative Configuration

The plugin-root [`records.schema.json`](../../records.schema.json) is the
authoritative data-only declaration for `dev.adele.openai.api-key` and
`dev.adele.openai.siwc` in the `providers` collection. Both require a display
name. Only the API-key type supports an optional endpoint and a manual `api-key`
slot. The SIWC type declares only a managed `session` slot. No
secret or credential reference is embedded in the schema. Stock preparation copies
the authored bytes into the installation and references them through the optional
installation-level `recordsSchema`, independently of backend/frontend activation.
The catalog can discover this metadata without starting the backend or loading
credentials.

Stock preparation opts this backend into both record types, manual reads of only
the API-key type's `api-key` slot, and managed access to only the SIWC type's
`session` slot. The generic
[host-authorized credential client](../../../../packages/plugin_backend_support/README.md#credential-reads)
is available to an eligible generation; the backend uses it lazily for configured
provider invocations, never to preload secrets at startup.

The schema itself neither registers a provider nor selects a model. The backend
interprets captured nonsecret records into the routes below. Preparation belongs to the
[toolchain guide](../../../../docs/development/toolchain.md#local-plugin-compilation).
Nonsecret reference persistence and protected local credential bindings belong to
the [host association lifecycle](../../../../docs/architecture/profiles-and-configuration.md#record-association-lifecycle),
not this backend. No record files, credential references, protected envelopes, TOML
API or native keyring access are exposed to the AOT plugin.

## Configured SIWC Instances

[`OpenAiConfiguredSiwc`](lib/src/openai_configured_siwc.dart) composes the official
Responses and catalog services for **one** `providers` record of type
`dev.adele.openai.siwc`. The record label is **ChatGPT**. Its only ordinary field,
required `display-name`, supplies its label and initial filename and must be a
nonblank string without ASCII controls. Its one managed slot is `session`
(**ChatGPT authentication**). The plugin rejects extra fields, including endpoints.
Neither parsing nor construction checks whether a user is signed in. This is an
ordinary configured route: **Global Settings > Providers > Add > ChatGPT** creates
it without signing in. An unassociated record can be renamed or deleted. The
managed-slot declaration does not itself check account status. For a saved
record, expand its details and select **Check status** in the
[OpenAI frontend](../frontend/README.md#configured-chatgpt-authentication) for
local status and deliberate sign-in, recovery, sign-out and removal. The current
native protected storage backend is Linux x64 Secret Service, with no plaintext
fallback.

| Service | Semantic `ProviderId` |
| --- | --- |
| Inference | `dev.adele.openai.siwc.<record-id>` |
| Catalog, associated with that inference provider | `dev.adele.openai.siwc.model-catalog.<record-id>` |

These identities survive renames, credential changes and backend restarts; neither
is an executable context, an account ID or a capability registration. The
configured-provider manager associates and advertises both services on one fresh
opaque route. Only the exact inference registration selects its sibling catalog.

A configured ChatGPT record works with the ordinary [Model Preset](../../../model_configuration/README.md#choosing-a-model-preset).
In **Browse models...**, choose the row for that record, not an API-key account
listing the same model. The preset stores the semantic **inference** provider ID,
the exact model slug and any explicit effort (for example, `gpt-6.2-sol` with
`medium`). It stores neither the catalog binding nor authentication state. A
stock Chat Run uses that preference alongside the selected Agent's instructions;
neither browsing nor selecting the preset signs in.

Replacing the inference/catalog pair leaves the saved preset and Session choice
intact. A new Run can resolve the same provider ID to the replacement. A Run
awaiting tool approval keeps its original binding: if that registration retires,
the continuation fails rather than switching to the replacement.
With the record signed out, a fresh invocation fails with `siwc_authenticationRequired`
before Responses HTTP; it does not try an API key, experimental ChatGPT, another
model, or a lower effort. See the [configured ChatGPT execution check](../../../../docs/development/testing.md#configured-chatgpt-execution).

**Authority and bounds.** The stock entrypoint takes `startupManagedCapture` once
on its generation's credential client. This is an ordinary host-issued capture,
not the separate startup record list or a reverse request during startup. The
manager transfers it to `OpenAiSiwcCapture`, constructs instances from its own
records, then releases the creator's reference after sending ready, while the
command loop can receive a release acknowledgement. Even an empty or wholly
unusable capture is released. API-key startup uses only its separate manual
observation and authority. If the observations disagree on the type of a record
ID, neither kind is advertised for that ID. Each SIWC instance retains its
original configuration and a lease on precisely that capture; an ordinary record
map cannot supply authority.
A valid present record remains selectable in an incomplete capture, but absence
there is not deletion. Neither consumer can recapture or read a startup credential.
The last lease releases the host capture. Sharing allows multiple records in one
of the connection's eight live/pending/draining capture slots, not unlimited
captures across revisions. All stores in the batch share a 16-ticket admission
budget for observations and reservations through release/settlement. Host-wide
per-connection bounds (32 observations, 8 reservations, 16 managed operations)
still apply. Closing a nonfinal store cleans up its own handles, not its siblings';
the managed client's deliberate fencing of a whole capture on uncertain handle
allocation or retirement still affects every owner of that batch.

**Installation identity.** On first demand the backend asks its generation's
`BackendLocalStateService.getLocalStateRoot()` for the local-state root. Under
`<root>/plugins/openai/siwc/`, `host-id` contains only the installation's random
UUIDv4 URN. On first establishment an exclusive create of the permanent empty
`host-id.lock` elects one writer across processes **and** isolates. The writer
flushes `host-id.pending` and renames it into place. Other callers wait a bounded
time for publication; filesystem work runs off the backend message isolate.
Use a private local filesystem with nonsymlinked path components. Invalid,
inaccessible or interrupted state requires inspection, not automatic replacement.
The ID is shared across configured records, is not proof of registration or
account ownership, and does not select the separate development-command identity.
All registration, account and token material stays in protected storage.

**Operation lifetime.** The first admitted inference or catalog request opens one
shared `SiwcAuth` on the exact managed slot. Concurrent callers join that opening.
The resulting binding follows verified rotation, never another sign-in; even a
signed-out selection cannot upgrade itself. Opening errors become fixed provider
terminals or catalog failures. Later explicit demand can retry transient busy,
storage or host-location failures on the *same* authority; there is no background
retry, implicit attachment, browser prompt, account switch or billing fallback.
Per-attempt authorization checks and pre-publication validation stay with the
existing SIWC services. Cancelling an invocation or closing its catalog does not
retire their shared owner. Closing the instance fences new and late work, closes
both transports and retires the owner. It neither signs out nor claims to undo an
already submitted request.

## Configured Authentication Controls

The [typed owning-backend service](../contract/README.md#configured-chatgpt-authentication)
`dev.adele.openai.authentication` runs only on the backend connection's default
configuration context. It is neither a Capability nor the reserved configuration
apply service. It accepts no invocation authority or caller-selected endpoint,
slot, route, client, host or account. The only target is a saved `providers`
record of type `dev.adele.openai.siwc`, slot `session`.

`readStatus` captures the current record, checks its ordinary configuration and
reads its actual managed state. It neither creates an installation identity nor
retains a capture for the result. It does not renew, reserve, reconcile, open a
browser or test inference. A plan grant and a currently eligible bearer are
different facts; expiration does not discard a renewable session. The finite
result can include a bounded email hint from the validated protected registration
only when connected. It has no subject, tier, quota or assertion about remote
eligibility. Interrupted status never reads the retained payload.

`authorize` selects the actual record and evidence on subscription. Initial
sign-in conditionally attaches or establishes unregistered contents **before**
remote registration. Attachment releases obsolete authority, explicitly
recaptures and checks the new unregistered lifecycle. Cancellation does not
detach it. Reconnect uses the selected verified registration. Only `enablePlan`
requests renewed consent; the returned grant can still be identity-only. A
second account requires a separate record, never an implicit switch. No
authorization initiates discovery or inference.

The stream subscription cancels only its authorization attempt. Before browser
or exchange effects the managed reservation can settle no-effect; ambiguous
effects leave it interrupted. Cancellation cannot retract a submitted exchange
or undo an invoked durable write. Read status rather than repeating a lost
request. Explicit reconciliation verifies **local persistence**; it does not
replay OAuth or resolve a pending external operation. Explicit recovery reserves
that exact interruption and performs fresh browser authorization. It never
replays a retained refresh token. An unknown earlier registration or remote
session may still require cleanup through ChatGPT Settings.

Sign-out reserves the selected protected state, attempts revocation, and clears
tokens while retaining the verified registration. Interrupted sign-out requires
explicit recovery authority. The result distinguishes confirmed revocation, no
renewable token, unconfirmed revocation with local clearing, and unconfirmed
local settlement. Disconnect ADELE in ChatGPT Settings if remote cleanup is
unconfirmed. Normal Forget requires sign-out when token cleanup remains.
Exceptional local-only Forget uses the exact host-validated observation of
missing, interrupted or unusable contents. It is never confirmed remote cleanup.
Deletion precedes detachment; the ordinary record remains and is recaptured
after confirmed detachment.

The [control coordinator](lib/src/openai_authentication_controls.dart) admits
one mutation per record, separately from its executable instance. Controls and
same-record apply return busy on conflict; unrelated apply, catalog and inference
never queue behind a browser or revocation. Fresh captures, including the
post-attachment capture, share the host's finite capacity with configured
revisions. Exhaustion never evicts a sibling. Before mutation, all affected
executable instances, including cold and draining instances, permanently stop
admitting credentials. An admitted rotation can settle. Previously submitted
HTTP cannot be retracted. The control uses a separately selected `SiwcAuth`
owner, not a retired instance's authority.

Publication of the associated pair uses the normal configured manager. A new
executable context binds the **committed lifecycle** (or its selected failure),
never a later first sign-in; the semantic ProviderIds do not change. Durable
authentication and runtime publication have independent results. Rejected
publication does not undo credentials or revive old bindings. Use explicit
apply to repair routing, or restart the backend when the publication outcome is
unknown. Normal rotation does not republish. On shutdown, admission and late
publication are fenced, browser attempts are cancelled and owners release their
storage authority without revoking confirmed sessions.

The [saved-record Settings view](../frontend/README.md#configured-chatgpt-authentication)
has exactly the record-scoped `readStatus`, `authorize` and `change` operations.
It cannot edit records or access protected storage directly.
Reading local status neither starts a browser flow nor confirms remote plan
availability. The backend contract alone does not authorize a presentation or
provide an OS sandbox. See the frontend guide for the notice and consent workflow
and for outstanding usage, privacy, branding and release requirements.

## Configured API-Key Instances

[`OpenAiApiKeyConfiguration.fromRecords`](lib/src/openai_configured_provider.dart)
interprets only `providers` records of type `dev.adele.openai.api-key`. It retains
each stable record ID and configured display name. Display names must be nonblank
and contain no ASCII control characters. The Settings schema checks these two
conditions for the name and for any supplied endpoint. The backend independently
rejects invalid values and unknown fields rather than repairing the instance.
An absent `endpoint` uses `https://api.openai.com/v1/responses`. An explicit
endpoint must be an absolute HTTP(S) URI with a valid nonempty host, no user
information or fragment, and HTTP only for loopback destinations. An invalid supplied
endpoint never becomes the default. Rejection leaves healthy siblings and the
independent ChatGPT route eligible; rejected records are not advertised.
The entrypoint reports only the validated record ID and fixed rejection code
(`openai_record_invalid_values` or `openai_record_invalid_configuration`), never the
supplied endpoint, ordinary values or raw exception.

In **Global Settings > Providers**, choose **Add**. If a type choice appears,
select **OpenAI API**. Enter a nonblank **Name**. Leave **API endpoint** blank
for the default Responses endpoint, or enter a custom Responses URL. To return
to the default, clear the custom URL and save the record.
Choose **Create**, expand the saved record and select **Check credential status**
for its **API key** slot.
Use **Set credential** and then **Store credential** to attach the key. Check
the runtime application result; storing the key does not authenticate the account
or select it for a Session.

The Name determines the initial filename: `OpenAI Work` creates
`providers/openai-work.toml` if that filename is available. Editing the Name or
endpoint leaves the file in place. Expand the saved record to see its actual
filename. The plugin derives the inference `ProviderId` as
`dev.adele.openai.api-key.<record-id>` from the stable ID in the host's record
snapshot, independent of filename, display name, endpoint, key, credential
reference or backend generation. See the
[record editing guide](../../../../docs/architecture/profiles-and-configuration.md#creating-and-editing-records).

Provider IDs use the existing public validators. Startup records retain stable
record-ID advertisement order. `OpenAiConfiguredProviders` allocates a fresh opaque,
retireable route with `AdeleConfigurationContextRouter.registerContext` for every
configured revision, including startup revisions. Routes are not derived from record
IDs and are never rebound to new configuration. Separate inference/catalog dispatchers
share one revision's route, all in **one OpenAI AOT backend generation**.
The exact capability binding selects the context; generated model request payloads,
model IDs and provider options cannot select another account. Unknown contexts and
services fail closed. Duplicate record identities fail structural decoding rather
than selecting a winner. An empty record list creates no configured providers.

Advertisement establishes a valid configured route, not local credential presence
or successful OpenAI authentication. `OpenAiConfiguredModelProvider` creates a
single-subscription lazy stream. Every subscription requests exactly
`collection: providers`, `recordType: dev.adele.openai.api-key`, that configuration's
`recordId`, and `slot: api-key`. Startup revisions retain the original
`AdeleCredentialClient.readCredential` path through the generation's
`AdeleHostRequestMultiplexer` and infrastructure grant. Refreshed revisions instead
use an injected reader bound to their fresh `AdeleCredentialCapture`; failure never
falls back to startup authority. No uninvoked sibling is read and no HTTP begins until
the selected credential read succeeds. A logical provider does not retain a decrypted
key for reuse by later invocations.

Each invocation creates and owns a temporary `OpenAiModelProvider` and its HTTP
client, reusing the existing Responses implementation and generated dispatcher.
Output, observations and terminal events pass through that stream; pause/resume and
active-request cancellation propagate to it. Cancellation while a credential read
waits fences provider construction and late HTTP, without claiming to cancel the OS
prompt. Completion/cancellation releases the temporary provider. The entrypoint
handles reverse responses independently of forward dispatch, and closes its host
multiplexer before draining the router on shutdown. Configured requests do not
follow redirects to another endpoint or downgrade to HTTP.

The [configuration lifecycle](../../../../docs/architecture/profiles-and-configuration.md#configured-openai-providers)
supports explicit targeted refresh within that generation. Without refresh, a revision
keeps its immutable configuration and credential scope; a changed record can make later
credential reads fail stale rather than retarget the route. Already-started HTTP may
continue with a delivered key. Forget does not retract network authorization already
in flight, and dropping Dart strings is not a zeroization guarantee.

## Direct development routes

Direct backend callers and gated tests can still activate two inference-only
routes. Neither supplies a configured provider's missing credentials or model:

- `OPENAI_API_KEY` and optional `ADELE_OPENAI_ENDPOINT` configure the direct
  `dev.adele.openai.api-key` provider in the default context.
- The experimental `dev.adele.openai.chatgpt-experimental` provider uses its own
  `chatgpt-experimental` context and credential file, not the official SIWC
  registration. For direct environment startup, `ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE`
  names that file; use an absolute path. Select a public OAuth client with
  `ADELE_OPENAI_CHATGPT_CLIENT_ID` or opt in explicitly with
  `ADELE_OPENAI_CHATGPT_EXPERIMENTAL_CODEX_CLIENT=1`. `ADELE_OPENAI_CHATGPT_INSTANCE_ID`
  defaults to `development-chatgpt`. Optional overrides for this route are
  `ADELE_OPENAI_CHATGPT_OAUTH_ISSUER`, `ADELE_OPENAI_CHATGPT_REDIRECT_URI`
  and `ADELE_OPENAI_CHATGPT_ENDPOINT`.

The standalone [experimental command](bin/openai_chatgpt_development.dart) supports
`login`, `test` and `logout`. After bootstrap, for example, run `dart run
plugins/openai/packages/backend/bin/openai_chatgpt_development.dart login` from
the repository root using a development credential file. The command warns if it
uses the experimental client; it cannot sign in a saved **ChatGPT** record. See
[ADR 0028](../../../../docs/adr/0028-experimental-chatgpt-openai-configured-instance.md)
for the interoperability limits.

Normal desktop preparation supplies **no OpenAI argv**. Normal bootstrap sets
`startupArgumentsOnly: true`, so even empty argv cannot activate these routes
from the process environment. Direct test hosts may explicitly pass `--chatgpt-only`
and a JSON argument with a credential-file reference and public options. With
the flag alone there is no legacy provider; the flag does not suppress separately
delivered configured records. A file reference is not proof of usable credentials.

## Explicit Configured Refresh

[`OpenAiConfiguredProviders`](lib/src/openai_configured_refresh.dart) owns configured
revisions, their association-closed inference/catalog publication groups, and their
route/capture lifetimes. The [entrypoint](bin/openai_model_provider_backend.dart)
handles its control requests asynchronously so reverse host replies and data-plane
traffic continue. Startup adopts its supplied managed capture locally but does not
request a reverse capture or eagerly adopt publication groups: each original pair
is adopted only when first targeted for replacement or
retirement, preserving its original exact registrations without consuming finite
publication handles for every untouched startup record.

Stock preparation declares this control in `backend.appliesRecordTypes` for
both configured record types. [Global Settings](../../../../docs/architecture/profiles-and-configuration.md#applying-confirmed-record-changes)
uses that declaration, not an OpenAI-specific app adapter. The service is **not
advertised** as a Capability or granted to frontends or peer Capability consumers:

| Field | Exact Value |
| --- | --- |
| Service | `dev.adele.openai.configuration` |
| Configuration context | The backend connection's default context, not a configured record route |
| Unary method for `dev.adele.openai.api-key` | `refreshConfiguredProvider` |
| Unary method for `dev.adele.openai.siwc` | `refreshConfiguredSiwcProvider` |
| Payload | Exactly `{"recordId":"work-openai"}`, with the selected portable record ID |

The app validates the exact `InstalledBackendActivation` before dispatch and after
the await. It uses the connection's declared-handler path, not an ordinary service
channel, Provider ID lookup or replacement backend. No host invocation context,
credential, endpoint, scope handle, or additional payload field is accepted. This
plugin-local control adds no framework or production application plugin import; see
the [control boundary](../../../../docs/architecture/contracts-and-capabilities.md#dynamic-capability-publication).

Each eligible refresh captures current nonsecret records and fresh credential
authority together, then prepares only the selected valid record's revision. It
performs no credential read, keyring unlock, model-list request or inference HTTP.
The declared method fixes the expected type. `record_type_mismatch` leaves the
existing pair untouched, including when a wrong-kind method names an absent record
whose old route remains current. Both services use only that revision's captured
authority. API-key changes require a fresh revision even when ordinary values
compare equal; Forget leaves a valid record publishable without a usable key.
Routine SIWC token rotation stays within its selected authentication lifecycle and
does not republish the pair. [Deliberate authentication](#configured-authentication-controls)
uses this same pair publication mechanism. Confirmed record deletion
retires its pair; it does not bypass the host's association deletion guard.
Partial observations that omit the target fail, never treating omission as deletion.
The canonical [lifecycle rules](../../../../docs/architecture/profiles-and-configuration.md#configured-openai-providers)
define publication ordering, preflight failure, uncertainty and admitted-work behavior.

Every unary control result contains exactly `status`, a fixed snake_case `code`, and
Boolean `cleanupPending`, never record values, endpoint, credential/reference, capture
handle, native exception or response body:

| Status | Meaning / Representative Codes |
| --- | --- |
| `applied` | Confirmed `added`, `replaced` or `retired` publication. Not proof of authentication. |
| `noChange` | `already_absent`: complete observation confirms absence and no current revision exists. Equal ordinary values alone never produce this status. |
| `failed` | Rejected request, configuration, capture or preflight, such as `invalid_request`, `invalid_record_id`, `invalid_configuration` or `incomplete_observation`. |
| `unavailable` | Missing grants, shutdown, exhausted refresh admission, unavailable replacement or uncertain publication; no fallback or automatic retry. |

Capture and publication failures use fixed `credential_capture_` and `publication_`
code prefixes; raw host diagnostics never become codes. `publication_outcome_unknown`
requires restart, not a speculative retry.

`cleanupPending` reports outstanding retired-route drain or unconfirmed cleanup,
not whether configuration publication succeeded. It can be true on an `applied`
result while old work finishes; a cleanup failure keeps it true for the generation.
An old revision retains the authority needed by its admitted inference streams and
catalog calls until its exact route drains. Ordinary retirement closes the SIWC
instance without signing out, revoking, or clearing durable authentication. Refresh
does not wait in its queue for old HTTP or paused streams to finish.

Refreshes are serialized with at most **32 outstanding requests**, including the active
one. The host's **8-scope capture bound** counts the one shared managed startup
capture, retained refreshed revisions and pending/draining captures. Only manual
startup authority is separate. The existing [publication bounds](../../../../docs/architecture/contracts-and-capabilities.md#dynamic-capability-publication)
also apply. Exhaustion fails without eviction, startup fallback or forced retirement
of healthy siblings. Each targeted refresh currently retains one batch for its paired
services. With an active SIWC startup scope, only seven slots remain for live or
draining refreshes. If all eight scopes belong to active records, even a later
replacement or deletion cannot first capture fresh authority; restart is required.
Transient exhaustion from draining work may clear when that work settles.
An uncertain publication outcome blocks all further configured
refresh until backend restart; unrelated inference/catalog, legacy and ChatGPT routes
remain available. Restart captures persisted records without preserving live scopes.

## Configured Model Catalogs

Every valid record-backed API-key instance additionally advertises the optional
`dev.adele.model.catalog` Capability, major 1, implemented by
[`OpenAiConfiguredModelCatalog`](lib/src/openai_model_catalog.dart). Legacy
environment-key and experimental ChatGPT routes remain inference-only. A missing
or failed catalog does not remove or select an inference provider.

| Example record ID | Catalog `ProviderId` | Associated Inference `ProviderId` |
| --- | --- | --- |
| `work-openai` | `dev.adele.openai.model-catalog.work-openai` | `dev.adele.openai.api-key.work-openai` |
| `personal-openai` | `dev.adele.openai.model-catalog.personal-openai` | `dev.adele.openai.api-key.personal-openai` |

Catalog identity is deterministically `dev.adele.openai.model-catalog.<record-id>`,
independent of name, endpoint, credential and generation. Its namespace is disjoint
from inference identity. Each catalog declares an `AdeleProviderAssociation` naming
`dev.adele.model.provider`, major 1, and its own exact inference Provider ID. Normal
host activation verifies and retains the exact sibling registrations; matching
text or sharing a context is not association evidence. Both services share their
revision's fresh opaque context in the existing router, with distinct generated
`modelCatalog` and `modelProvider` service identities. Refresh keeps these semantic
Provider IDs but publishes fresh exact registrations and a fresh association.

### Endpoint Policy

Discovery uses only the selected configuration's validated Responses URI. For a
query-free path ending in `/responses`, replace only that terminal segment with
`models`, retaining scheme, authority, port and path prefix:

```text
https://api.openai.com/v1/responses -> https://api.openai.com/v1/models
http://127.0.0.1:8080/work/responses -> http://127.0.0.1:8080/work/models
```

Other paths, trailing slashes, and **any query component, including an empty `?`**,
produce `unsupported_discovery` before credential access or HTTP. Queries can select
API versions/routes or carry routing tokens; neither silently dropping them nor
assuming they apply to another operation is safe. No extra configuration field,
alternate-path probe, public-endpoint fallback, redirect, or HTTP downgrade is used.
The existing endpoint validation still requires HTTPS except for loopback HTTP,
and rejects userinfo, fragments, invalid hosts and invalid ports. An inference-valid
but nonderivable endpoint keeps its inference registration and advertises a catalog
that explicitly reports unsupported discovery.

### Observation And Lifetime

Parameterless `listModels()` reads only the selected record's `providers` /
`dev.adele.openai.api-key` / `<record-id>` / `api-key` credential through the same
revision-bound reader as inference: startup authority for untouched routes, the
captured scope for refreshed routes. Both paths reuse API-key validation; discovery
also requires printable ASCII before using a key as an HTTP header. Advertisement,
metadata discovery and association verification read no credentials. Each operation
reads afresh; no credential or catalog cache, account fallback, automatic retry,
polling or background refresh is introduced.

After credential success, one operation-owned HTTP client issues **GET** with
`Authorization: Bearer <key>` and `Accept: application/json`. A 30-second opening
deadline spans connection acquisition through response headers. A separate absolute
30-second completion deadline bounds the successful body, not a rolling inactivity
timer. At most **4 MiB** of decoded HTTP body bytes are accumulated, enforced before
appending each chunk, regardless of Content-Length. Strict UTF-8 and JSON decoding
require `object: "list"`, a `data` array, and model objects with `object: "model"`
and string `id`. Entry and snapshot constructors enforce the shared identifier,
duplicate, count (1,024), and aggregate text bounds. Any violation rejects the whole
observation; oversized lists are never truncated. HTTP 200 with an empty list is
successful empty discovery.

The [OpenAI models list reference](https://developers.openai.com/api/reference/resources/models/methods/list)
supplies IDs and basic metadata, not friendly display names, descriptions or effort
sets. Rows retain exact IDs in provider order; display name and description are null.
Additional fields (including owner, timestamps and shutdown metadata) are ignored,
not exposed as account information or authority. Reflected API keys or complete
configured/catalog endpoints in IDs reject the result rather than rewriting IDs.
Catalog inclusion **does not prove compatibility with ADELE's Responses-based
text/tool execution**.

Success, failure and backend shutdown fence callbacks, abort requests, force-close
the operation's client and cancel its response subscription, with a one-second
cleanup wait. Shutdown closes catalogs before draining generated dispatchers;
pending credential completions cannot initiate late HTTP. Late connection acquisition
is aborted before authorization headers are submitted. Platform connection acquisition
or cancellation can outlive their wait, but cannot publish data or retry. OS credential
waits are outside HTTP deadlines; backend-generation retirement fences them rather
than claiming to cancel a keyring prompt. Graceful configured-route retirement instead
drains admitted calls. Already transmitted authorization cannot be retracted.

Repeated calls query current server data without restarting ADELE. Provider records
and credential authority belong to the selected immutable revision, not whichever
record now has the same ID. Explicit refresh makes a new catalog available to fresh
resolution; old held bindings fail rather than follow it. Catalog calls admitted
before route retirement can settle on their original dispatcher and captured scope.

### Documented Reasoning Efforts

Only the public `https://api.openai.com/v1/responses` API-key route (default or
explicit) annotates returned IDs with `supportedReasoningEfforts`. The set is
documentation-backed, not reported by `GET /v1/models` or probed by inference.
The public API model cards below enumerate the supported explicit values and
identify the model, its documented aliases and any included default snapshot:

| OpenAI model cards | Explicit `reasoning.effort` values |
| --- | --- |
| [GPT-6 Astra](https://developers.openai.com/api/docs/models/gpt-6-astra), [GPT-6.1 Sol](https://developers.openai.com/api/docs/models/gpt-6.1-sol) | `low`, `medium`, `high`, `xhigh`, `max` |
| [GPT-6.1 Terra](https://developers.openai.com/api/docs/models/gpt-6.1-terra), [GPT-6 Sol](https://developers.openai.com/api/docs/models/gpt-6-sol), [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna), [GPT-5.6 Sol (including `gpt-5.6`)](https://developers.openai.com/api/docs/models/gpt-5.6-sol), [GPT-5.6 Terra](https://developers.openai.com/api/docs/models/gpt-5.6-terra), [GPT-5.6 Luna](https://developers.openai.com/api/docs/models/gpt-5.6-luna) | `none`, `low`, `medium`, `high`, `xhigh`, `max` |
| [GPT-5.5](https://developers.openai.com/api/docs/models/gpt-5.5), [GPT-5.4](https://developers.openai.com/api/docs/models/gpt-5.4), [GPT-5.4 mini](https://developers.openai.com/api/docs/models/gpt-5.4-mini), [GPT-5.4 nano](https://developers.openai.com/api/docs/models/gpt-5.4-nano) | `none`, `low`, `medium`, `high`, `xhigh` |
| [GPT-5.5 Pro](https://developers.openai.com/api/docs/models/gpt-5.5-pro), [GPT-5.4 Pro](https://developers.openai.com/api/docs/models/gpt-5.4-pro) | `medium`, `high`, `xhigh` |
| [GPT-5](https://developers.openai.com/api/docs/models/gpt-5) | `minimal`, `low`, `medium`, `high` |
| [GPT-5 Pro](https://developers.openai.com/api/docs/models/gpt-5-pro) | `high` |

The lookup is exact and deliberately incomplete. Unlisted spellings, including
unlisted snapshots and fine-tunes, remain unknown (`null`), not known-empty.
Custom endpoints always return unknown, even for an identical ID. No row is
added if the selected account does not list it. These hints neither choose a
default nor validate, rewrite or retry [inference requests](#reasoning-effort-requests).

### Safe Failures

Declared `ModelCatalogFailure` messages are fixed and `details` is empty. Failures
never include raw exceptions, endpoints, credentials, headers or response bodies;
non-200 bodies and redirect destinations are not interpreted. Generated transport
retains its opaque handling of unexpected exceptions.

| Outcome | Catalog Code |
| --- | --- |
| Any host credential denial/retrieval failure, invalid delivered API key, or closed catalog | `unavailable` (before HTTP, not a remote authentication rejection) |
| Nonderivable configured endpoint | `unsupported_discovery` (before credential access or HTTP) |
| HTTP 401 or 403 | `authentication` |
| HTTP 429 | `rate_limited` |
| Other non-200 status, including redirects, 404 and 5xx | `provider_failure` |
| Network/TLS/HTTP failure, opening or body deadline | `transport` |
| Invalid UTF-8/JSON/list/model structure, reflected private values, or body/contract limit | `malformed_response` |

These outcomes never consult another account, the environment key, or ChatGPT, and
never mutate inference selection or the generated inference request.

## Credential Failures

Host credential failures become one safe failed model-provider terminal before HTTP,
with fixed messages and no references, envelopes, native errors or secrets. Provider
codes use the `openai_credential_` prefix:

| Host Outcome | Provider Code Suffix | Required Recovery / Meaning |
| --- | --- | --- |
| `notAuthorized` | `not_authorized` | The exact record/slot access is not authorized. |
| `notConfigured` | `not_configured` | Attach the record's API key in Global Settings and check the runtime apply outcome. |
| `missingLocally` | `missing_locally` | The referenced key is absent on this machine; recover through Settings. |
| `storageUnavailable` | `storage_unavailable` | OS storage or strict authority validation is unavailable. |
| `invalidCredentialBinding` | `invalid_binding` | The stored protected binding is invalid; no repair is attempted. |
| `reconciliationRequired` | `reconciliation_required` | Explicit Settings reconciliation is required. |
| `staleConfiguration` | `stale_configuration` | Explicitly refresh or restart to capture current record/credential state; old bindings are not repaired. |
| `generationUnavailable` | `generation_unavailable` | The generation cannot use its credential grant. |
| `captureCapacity` | `capture_capacity` | The credential capture limit has been reached. |
| `credentialAccessFailed` | `access_failed` | Credential access could not be completed. |

`notAuthorized` maps to the existing `ModelProviderFailureKind.permission`; the
other credential outcomes map to `unavailable`, not `authentication`. These are
pre-HTTP failures, not remote OpenAI authentication responses. An incompatible
delivered API-key value also uses `unavailable`, with `openai_credential_invalid_api_key`;
unexpected wrapper failures use `openai_configured_invocation_failed` without raw
exception text. No failure automatically retries, reconciles storage, consults the
environment key or switches to another record/ChatGPT. Existing OpenAI HTTP failures
remain separate outcomes after a request actually reaches the endpoint.

## Streaming Reliability

Each logical `ModelProviderService.invoke` uses a separate HTTP-attempt lifecycle
inside this provider. Production defaults are a **30-second response-opening
deadline**, a **five-minute rolling SSE inactivity deadline**, a **200 ms transport
retry delay**, and a **one-second cleanup wait**. Constructor-injected durations
support deterministic local tests; these are not generalized provider settings.

The opening deadline spans connection acquisition (`postUrl`), request submission,
and response-header waiting, independently of SSE consumption. Once headers arrive,
every received byte resets inactivity before UTF-8, line, or SSE decoding. Comments,
`keepalive`, metadata, and partial records therefore keep slow reasoning alive.
There is no total-inference deadline. Downstream pause propagates to the response
subscription and suspends the SSE timer; resume starts a fresh idle interval.
Non-success HTTP bodies retain their existing size bound and additionally have a
30-second capture deadline; body failure cannot turn a known HTTP rejection into a
transport retry.

At most **one transport retry** is allowed, and only before any semantic event has
been published. Eligible interruptions are socket/HTTP transport exceptions,
timeouts (including SSE inactivity), and EOF at a complete SSE-record boundary
without a semantic terminal. Malformed JSON/SSE, incomplete SSE records, invalid
UTF-8, unsupported events/items, explicit provider error terminals, TLS handshake
errors (which may indicate certificate/configuration problems), and unrecognized
exceptions are nonretryable. HTTP statuses do not trigger transport retries.
The existing ChatGPT 401 authorization recovery remains independently at most
once. Together these permit **at most three Responses HTTP attempts**, without
resetting either allowance. Redirects are disabled for all profiles, including
ChatGPT without affinity, so redirects cannot escape the endpoint or attempt bound.

**Any observation or completed output is a publication barrier**, including text
deltas, native reasoning, and tool proposals. A subsequent interruption preserves
that evidence, emits one failed terminal, and never retries. Ignored metadata and
keepalives are not publication. There is no output buffering/rollback, model
fallback, tool execution, or orchestration retry. A retry reuses the already encoded
request and captured endpoint, model, configuration and authentication lifecycle
(SIWC reacquires the current revision); only the experimental ChatGPT
explicit 401 path may recover that same authentication instance. It neither creates
another model invocation/Run nor reloads context or repeats earlier tool effects.
Configured API-key invocations retain one credential read and one temporary client
through their internal attempts, releasing the client at completion/cancellation.

Each abandoned attempt is fenced before cleanup or replacement. Request abort and
subscription cancellation are initiated, and cleanup is awaited up to its bound;
late cleanup errors are contained. Cancellation/provider disposal fences delayed
retries. No attempt force-closes a client shared with unrelated invocations.
**Residual limitation:** Dart exposes no per-request cancellation handle while
`postUrl` is acquiring a connection (including DNS). The invocation's wait is
bounded, but that underlying acquisition can remain pending; a late request is
aborted before headers/body submission. Likewise, a platform cancellation future
may outlive the cleanup wait, but has no publication or retry authority. Credential
store/OS-prompt and ChatGPT authorization/refresh waits are outside these inference
transport deadlines; this is not bounded application shutdown or Run cancellation.

Failures retain the existing semantic kinds and OpenAI-owned codes:

| Provider Code | Meaning |
| --- | --- |
| `sse_inactivity` | No received SSE transport bytes before the rolling deadline. |
| `response_open_timeout` | HTTP response opening exceeded its deadline. |
| `stream_transport` | A response-stream exception, distinct from inactivity. |
| `missing_terminal` | Premature EOF without semantic settlement; retains `malformedResponse`. |
| `invalid_utf8`, `unterminated_sse_event`, other strict parser codes | Nonretryable malformed/unsupported protocol. |
| `invalid_response_headers` | Ambiguous diagnostic headers; nonretryable, with response cleanup. |
| `network_error`, `http_transport`, `tls_error`, `transport_error` | Classified opening failure; TLS and unknown errors are not retried. |

Failure `providerDetails` adds fixed `transportStage`, classified `cause`,
`httpAttemptCount`, `transportRetryCount`, and `outputPublished`, with an optional
numeric `osErrorCode` for socket failures. Existing safe HTTP/authentication details
remain. Diagnostic strings are capped at 4,096 UTF-16 code units after full-secret
redaction; semantic/native output is not truncated. Raw exception messages/stacks,
credentials, request/native payloads and affinity tokens are not diagnostic fields.
The host's existing model-invocation
activity and Session Evaluator evidence retain these details without a new schema.
Failed-Run presentation may show safe classification/message/code from that Run's
last failed model invocation, explicitly labeled as such rather than claiming
unproven causality through the remote strategy failure.

## Function Tool Schemas

Both API-key and experimental ChatGPT request profiles send provider-neutral
function tools with explicit `strict: false` and their `argumentsSchema` unchanged.
The [OpenAI strict-mode guide](https://platform.openai.com/docs/guides/function-calling#strict-mode)
documents that Responses attempts strict normalization when `strict` is omitted,
including making every property required. Opting out preserves omission-sensitive
optional fields; the backend does not make them required or replace absence with
`null`. Tool argument validation remains authoritative in the tool implementation,
not in provider schema rewriting or model adherence to the schema.

## Reasoning Effort Requests

Both API-key and experimental ChatGPT profiles lower explicit
`ModelProviderRequest.reasoningEffort` through the same Responses request path to
`reasoning.effort`, using the exact strings `none`, `minimal`, `low`, `medium`,
`high`, `xhigh`, and `max`. Null omits the effort key and leaves the provider's
model-dependent default intact; it is not an alias for explicit `none`.
Effort is independent of the exact-model summary policy below: an explicit value
combines with `summary: 'auto'` only for that existing set, and otherwise sends
an effort-only reasoning object. Null with an unlisted model omits `reasoning`
entirely, not an empty object.

The current public [Responses create reference](https://developers.openai.com/api/reference/resources/responses/methods/create)
and [reasoning guide](https://developers.openai.com/api/docs/guides/reasoning#reasoning-effort)
document these wire values and model-dependent support/defaults. Inference does
not consult the catalog, infer support from prefixes or use the summary set to
validate effort. It forwards an explicit choice unchanged, including `none`, and lets
the selected endpoint reject unsupported combinations. HTTP 400 retains the
existing failed `invalidRequest` terminal; no downgrade, option removal, model
substitution, or retry follows that rejection. Nonempty `providerOptions` remain
unsupported, and the ChatGPT profile still rejects an explicit output-token cap.

### Experimental ChatGPT: Requests And Catalog Evidence

ChatGPT effort support is based on first-party interoperability evidence, not an
assumption that the public API documents the subscription endpoint. At Codex
commit `7f01a84effccef40d4726c3ca12e6c839ec98d7a`,
[`Reasoning` and `ResponsesApiRequest`](https://github.com/openai/codex/blob/7f01a84effccef40d4726c3ca12e6c839ec98d7a/codex-rs/codex-api/src/common.rs)
carry optional effort alongside summary;
[`ReasoningEffort`](https://github.com/openai/codex/blob/7f01a84effccef40d4726c3ca12e6c839ec98d7a/codex-rs/protocol/src/openai_models.rs)
serializes all seven exact strings. The shared
[`build_reasoning`, `build_responses_request`, and `stream_responses_api`](https://github.com/openai/codex/blob/7f01a84effccef40d4726c3ca12e6c839ec98d7a/codex-rs/core/src/client.rs)
path carries effort into classic HTTP Responses with ChatGPT authentication, and
the [client tests](https://github.com/openai/codex/blob/7f01a84effccef40d4726c3ca12e6c839ec98d7a/codex-rs/core/tests/suite/client.rs)
cover the ChatGPT HTTP route (`chatgpt_auth_sends_correct_request`) and explicit
`max` serialization (`includes_configured_max_effort_in_request`). This supports
using ADELE's existing shared lowering rather than rejecting all explicit effort
for ChatGPT. It does not establish every account/model/effort combination, a stable
third-party contract, or live-provider acceptance. ADELE does not copy Codex's
default selection, effort normalization, Responses Lite, or workflow policies.

**The experimental development provider advertises inference, not a catalog.**
The [backend entrypoint](bin/openai_model_provider_backend.dart) registers no
associated Model Catalog for this context. A preset can still name a model and
leave effort unset or specify it manually. Absence of a catalog means unknown
support, not an empty model list or a reason to query a different account.

**What Codex observes.** At `openai/codex` revision `9c5ebee9dfdbb07591ec22679a3650f15d1eb49c`
(2026-11-23), the [default ChatGPT base](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/model-provider-info/src/lib.rs)
and [models client](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/codex-api/src/endpoint/models.rs)
give `GET https://chatgpt.com/backend-api/codex/models?client_version=...`.
The [bearer profile](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/model-provider/src/bearer_auth_provider.rs)
carries the access token, bound `ChatGPT-Account-ID` and conditional
`X-OpenAI-Fedramp`. The response is `models[]`, not the API-key `data[].id` list.
Each [model descriptor](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/protocol/src/openai_models.rs)
has an exact `slug`, visibility, `supported_reasoning_levels` (effort/description
pairs) and a separate optional `default_reasoning_level`. The default is not the
set of supported values. For example, the [bundled catalog](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/models-manager/models.json)
lists `low` as the default for `gpt-6-astra` and `ultra` among its choices;
[Codex resolves `ultra` locally](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/protocol/src/openai_models/reasoning_effort.rs).
It is not an ADELE wire effort. Codex's [catalog manager](https://github.com/openai/codex/blob/9c5ebee9dfdbb07591ec22679a3650f15d1eb49c/codex-rs/models-manager/src/manager.rs)
can use bundled fallback or a versioned, identity-scoped cache with ETag refresh.
Neither the bundle nor a picker result proves current account entitlement or
acceptance by ADELE's classic Responses route.

**The documented third-party route is different.** OpenAI's ChatGPT plan preview
for open-source, locally hosted apps requires [registration and consent](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)
with a host ID, an issued user/workspace-bound client ID and the granted
`chatgpt.tokens.use.direct` scope. Its [models and inference guide](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference)
uses the selected account's plan access token at `https://api.openai.com/v1/models`,
shows `visibility: "list"`, `display_name` and `slug`, and refreshes choices on
account switch. It specifies public `/v1/responses`, **not** ChatGPT `backend-api`.
This neither documents per-model effort sets for that preview nor authorizes
using ADELE's existing Codex-profile credentials there.

ADELE's [credential owner](lib/src/openai_chatgpt_auth.dart) loads an instance's
account-bound authorization and can rotate tokens under a credential-revision
check. A custom Responses URL does not specify a catalog URL. Inference auth is
not a grant to probe a sibling URL, follow a redirect, switch to the public
route, or import Codex's cache. Discovery would need an authorized catalog route,
bounded reads and timeouts, and a check before returning results that the live
provider and account still match after logout, relogin or retirement. This source
evidence is not a live ADELE catalog observation or validation of an effort.

## Reasoning Summary Requests

The backend requests provider-supplied reasoning summaries with
`reasoning: {'summary': 'auto'}` only for its narrow exact-model support set in
`lib/openai_model_provider_backend.dart`:

- `gpt-6-astra`
- `gpt-5.6-sol`
- `gpt-5.6-terra`
- `gpt-5.6-luna`
- `gpt-5.5`
- `gpt-5.4`

This guard applies to both existing request profiles. Other IDs, including
unlisted aliases or snapshots, retain the prior request policy without the
`reasoning.summary` field. It is not a prefix rule, a complete model catalog, an
assertion that every model supports summaries, or an effort-support allowlist.
Summary opt-in changes neither reasoning effort nor context policy. There is no
automatic retry that removes the option after a provider error.

The request choice is based on OpenAI's current
[reasoning-summary guide](https://developers.openai.com/api/docs/guides/reasoning#reasoning-summaries)
and [Responses create reference](https://developers.openai.com/api/reference/resources/responses/methods/create).
The guide documents explicit opt-in, model-dependent support, and `auto` selecting
the most detailed supported summarizer. First-party
[Codex source at commit `7f01a84effccef40d4726c3ca12e6c839ec98d7a`](https://github.com/openai/codex/tree/7f01a84effccef40d4726c3ca12e6c839ec98d7a),
including its model catalog and classic Responses lowering, supplies additional
evidence for the experimental ChatGPT route. These external references are not
ADELE live-call results or a guarantee that an account/model will return nonempty
summary text. No E3 live-provider validation is claimed.

Existing `store: false`, `stream: true`, `parallel_tool_calls: true`, and
`include: ['reasoning.encrypted_content']` remain in place. Parallel tool calls
permit multiple proposals in one response, not concurrent ADELE tool execution.

## Response Metadata Compatibility

Both profiles explicitly accept `response.metadata` as nonterminal sideband, not
as model output, a tool proposal, or a replay item. Informational response fields,
reported-model/routing headers, account-verification recommendations
(`openai_verification_recommendation`), and opaque moderation/presentation data
(`openai_chatgpt_moderation_metadata`) are discarded without forwarding their
contents to model context, Run history, UI diagnostics, or logs. They do not change
authentication, the requested model, or affinity. Terminal metadata still comes
from the explicit terminal; completed output items remain authoritative.

This decision follows first-party Codex's
[Responses parser](https://github.com/openai/codex/blob/cfc11bfab31c6885ec8213ece435fc3347eda7a4/codex-rs/codex-api/src/sse/responses.rs)
and its consumers. Verification is advisory account-access guidance, not an
authorization grant; moderation metadata is presentation sideband, not a substitute
for refusal, failure, or incomplete settlement. SSE turn state comes from the HTTP
header, unlike Codex's WebSocket metadata-header capture.

Safety-buffering status is also nonauthoritative. An absent, null, or false
top-level `safety_buffering` marker is inactive and does not interrupt processing.
Active notifications are recognized as either a top-level `safety_buffering`
object on any supported event or a `response.metadata` event whose `metadata`
object has `type == 'safety_buffering'`. Both forms require `use_cases` and
`reasons` arrays containing only strings (including empty arrays), and accept an
absent, null, or string `retry_model`. Additional informational fields are allowed
but never interpreted or forwarded. The
[Codex structure](https://github.com/openai/codex/blob/cfc11bfab31c6885ec8213ece435fc3347eda7a4/codex-rs/codex-api/src/common.rs)
and parser separate these notifications from the underlying response event:
text deltas, completed items, and explicit terminals still process normally.

ADELE discards valid notification payloads without creating output, proposals,
replay items, or artificial terminals, and without changing affinity, account
routing, authentication, or model selection. Codex uses them for waiting-status UI
and optionally confirmed retry on another model, not client-side output/tool
buffering. ADELE currently offers neither a dedicated waiting-status interface nor
optional model-retry controls, and never automatically retries or switches models
because of this metadata.

Malformed active payloads fail with fixed `invalid_safety_metadata` diagnostics.
Unlike Codex's permissive parsing, ADELE validates both locations independently:
an inactive or valid top-level marker cannot hide malformed typed safety metadata.
Other `metadata.type` variants are rejected as `unsupported_response_metadata`;
non-null, non-object metadata is rejected as `invalid_response_metadata`.
Diagnostics never include notification payload values. Untyped informational keys
are not interpreted; this is not a guarantee of support for future metadata
directives or other unknown events.

Strict authoritative-event/item validation, hosted-tool rejection, streaming
observations and explicit terminals remain in place. Metadata itself never requests
a retry or model switch; transport recovery follows the publication rules above.

## Session Routing, Run State, And Cache Usage

For the experimental ChatGPT profile, a supplied `ModelProviderRequest.affinity`
maps its opaque live-Session routing ID to the literal `session-id` HTTP header.
The same Session keeps that ID across Runs, but each Run starts with null provider
turn state. Different live Sessions use different IDs; neither identity nor state
is persisted. A standalone single-Run caller can allocate its own routing ID.
The backend captures the first usable `x-codex-turn-state` header from a successful
HTTP response before consuming SSE, including an attempt that later needs a
pre-publication transport retry. Subsequent attempts replay that first usable token
unchanged; an unusable first header does not prevent a later usable capture. It
returns that token only through
`ModelProviderTerminal.affinityState`, including on incomplete, refused, failed,
and malformed/transport stream terminals when available. Later requests replay
the first token unchanged within that Run; later response headers do not rotate
it. The next Run retains the Session routing ID but must not send the preceding
Run's token. Cancellation without a terminal does not publish state.

The caller owns this ephemeral state for one live Run and exact provider/model
binding. There is no backend affinity table or durable state. The private envelope
is bound to the supplied scope, requested model, configured auth instance, and
endpoint. Unsupported or incompatible envelopes fail explicitly before HTTP.
Affinity-bearing requests do not follow redirects to another route.
Account or FedRAMP routing changes clear the old token before sending, including
the existing pre-output 401 recovery path; ordinary same-account token refresh
preserves it. IDs and tokens are bounded safe header values. Affinity tokens and
account routing stay out of usage, native replay metadata, history, and ordinary
diagnostics; failure text and diagnostic IDs redact known affinity values.

Null affinity, the API-key profile and SIWC add no affinity headers. This policy changes
neither request bodies nor ordered replay: `nativeState` remains null,
`providerOptions` remain unsupported, and no `prompt_cache_key`,
`previous_response_id` or retention setting is introduced. Neither response IDs
nor retries authorize remote conversation resumption.
Affinity is a locality hint, not an assertion of cache residency or a cache hit.
The interoperability basis is pinned Codex
[ChatGPT session routing and turn lifetime](https://github.com/openai/codex/blob/ade17c62b0caf6fb1354eb7f3bc25853f44656ab/codex-rs/core/src/client.rs),
[HTTP first-value capture](https://github.com/openai/codex/blob/ade17c62b0caf6fb1354eb7f3bc25853f44656ab/codex-rs/codex-api/src/sse/responses.rs),
and [same-turn HTTP regression](https://github.com/openai/codex/blob/ade17c62b0caf6fb1354eb7f3bc25853f44656ab/codex-rs/core/tests/suite/turn_state.rs).

Both profiles preserve reported `usage.input_tokens_details.cached_tokens` and
`cache_write_tokens` as nullable read/write counts. A reported zero remains zero;
missing, null, or invalid counters remain unreported rather than fabricated zero.
The [public prompt-caching guide](https://developers.openai.com/api/docs/guides/prompt-caching#monitor-cache-performance)
and [Responses reference](https://developers.openai.com/api/reference/resources/responses/methods/create)
document these fields. Public API automatic caching does not establish identical
ChatGPT routing or billing: [Codex pricing](https://developers.openai.com/codex/pricing#token-rates)
explicitly distinguishes subscription credit billing from API-key pricing.

## Replay And Presentation

The pure-Dart sibling [Contract](../contract/README.md), `openai_contract`, owns
identities and payload schema only, with no algorithms. Its shared raw constants
`openAiResponsesItemKind = 'openai.responses.item.v1'` and
`openAiResponsesItemVersion = 1` are unchanged. This backend imports them rather than
duplicating the native-envelope identity. Provider-native reasoning and compaction
items remain opaque to common model/orchestration consumers. Supported native
items, including encrypted content, retain their exact data and order for replay;
presentation does not sanitize, truncate, replace, or otherwise rewrite them.

`lib/src/openai_native_presentation.dart` owns
`projectOpenAiReasoningSummary(ModelProviderNativeEnvelope)`, including raw Responses
classification and processing bounds. `lib/openai_model_provider_backend.dart`
attaches the safe result while preserving exact native metadata. It accepts nonblank
`summary_text` parts of reasoning items and emits generated
`ModelProviderNativePresentation(kind, compactText, data)` with safe kind
`openai.responses.reasoning-summary.v1`, version 1, from Contract's
`openAiReasoningSummaryPresentationKind` and
`openAiReasoningSummaryPresentationVersion` constants. This identity is distinct
from the raw item kind. Safe `data` contains only `summaryParts` and `truncated`.
Unknown kinds/versions, other native item types, malformed summaries, and empty
summaries produce `nativePresentation: null`. Input validation is bounded to 1,024
parts and 262,144 aggregate UTF-16 code units before expensive text processing;
oversized input also yields no presentation without changing replay. Within that
budget all parts are validated, including suffixes later discarded by display
bounds. No encrypted content is decoded or hidden chain of thought exposed.

Full display text retains at most 32,768 Unicode code points across 128 trimmed,
nonblank parts. `truncated` reports full-text loss, not merely compact shortening.
Compact text uses the first retained part and is capped at 160 code points,
including an ellipsis when compact or full text is truncated. These algorithms
belong here, not in Contract or app activation. Generic Chat escapes compact
display controls and reapplies its compact cap after escaping; the OpenAI frontend
separately escapes full display text.

`ModelProviderOutput.nativePresentation` is required but nullable. Semantic
optionality is represented by `null`, not by omitting the generated key; the
existing coherent-schema convention remains unchanged. Text/tool outputs and
native items without a supported safe summary carry null. The generic app adapter
maps the DTO to immutable orchestration `ModelNativePresentation` with the same
fields on optional `ModelNativeOutput.presentation`; it does not interpret OpenAI.

Raw `nativeMetadata` stays exact and is the only native replay source. Safe
presentation is never replayed, and no canonical history or persistence change is
introduced. The backend and full Run retain native/encrypted evidence independently
of presentation activation. Only the safe presentation data enters the
[OpenAI frontend's activity views](../frontend/README.md#safe-presentation-boundary). Raw native envelopes,
compatibility metadata, encrypted content, and execution/approval authority do
not cross that presentation bridge. The frontend depends on neither this backend
implementation nor model readiness. Generic Chat and Inspection never parse OpenAI.
Missing or failed rich presentation does not remove safe Chat activity.
Malformed/unsupported summary input yields no presentation, while factory/EVC
failures remain presentation-local. Neither changes Run settlement or replay
validity; backend request/replay errors retain their existing explicit failure
semantics.

## Validation Scope

[`stock_openai_activation_test.dart`](test/stock_openai_activation_test.dart) checks actual
`dev.adele.openai` activation without configuration records. With `--chatgpt-only`,
either a configured client ID or explicit experimental Codex-client opt-in advertises
`dev.adele.openai.chatgpt-experimental` in `chatgpt-experimental`, ignoring the
inherited API key and OAuth options. Calling `modelProvider` in `default` fails
with `configuration_context_unavailable`; the advertised binding instead reports
an authentication failure (`missing_credentials`) when the file is absent.

Legacy environment startup covers ChatGPT alone, `dev.adele.openai.api-key`
alone in `default`, and explicit resolution of each when both are present.
Closing activation removes the registrations and invalidates held bindings
without closing the shared host. These checks exercise inference routes, not
record-backed catalogs or live authentication. See the
[focused commands](../../../../docs/development/testing.md#stock-openai-activation-checks).

[`openai_configured_refresh_test.dart`](test/openai_configured_refresh_test.dart)
owns controller lifecycle checks. The
[host-backed provider suite](../frontend/test/desktop/openai_record_provider_integration_test.dart)
in `openai_frontend` checks how explicit refresh and Global Settings account edits
change the stock backend's inference and catalog routes. The test uses real TOML
records, host credential authorization, deterministic protected storage and
loopback HTTP. It needs the desktop host under Flutter test, not OpenAI's presentation EVC.

[`openai_model_catalog_test.dart`](test/openai_model_catalog_test.dart) covers finite HTTP decoding, exact IDs and
bounds, documented public-route efforts versus unknowns, safe failures, endpoint
derivation, no fallback, fresh reads and cleanup using controlled HTTP/credential
fixtures. The configured startup/AOT suites also
assert the complete inference/catalog exposure sets and explicit associations.
The host-backed provider suite invokes the prepared catalogs through an
independently compiled public Capability consumer, alongside Responses inference.
The [generic consumer and authority tests](../../../../app/test/core/backend_capability_integration_test.dart)
remain in `adele_desktop`.
The [Model Browser interaction](../../../../docs/development/testing.md#model-browser-interaction)
separately checks how the stock Model Configuration editor uses those catalogs
and carries the selected account, model and effort into a Run.

After bootstrap, run these from the repository root. `openai_frontend` uses
Flutter for its hosted and presentation tests; the other targets use plain Dart.

```sh
dart tools/adele.dart test --target openai_model_provider_backend
dart tools/adele.dart test --target openai_frontend
dart tools/adele.dart test --target openai_contract
dart tools/adele.dart test --target adele_model_provider
```

`test/openai_streaming_reliability_test.dart` uses controlled HTTP objects, explicit
gates, and short deadlines for inactivity, opening waits, retry/publication bounds,
pause/resume, late completion, cleanup faults, concurrent invocations, authentication
recovery, affinity, and safe diagnostics. The [Chat/OpenAI retry interaction](../../../../app/plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart)
in `adele_plugin_interactions` exercises the stock AOT implementations against
loopback Responses SSE. A premature EOF retries the same continuation request,
not the approved worktree read or the orchestration turn. See [focused commands and prerequisites](../../../../docs/development/testing.md#focused-durable-chat-checks).
The desktop `test/session_execution_test.dart` covers failed-Run presentation
from public activity, including Run/Session isolation and remote failure conversion.

OpenAI Contract tests cover stable identities, not
algorithms. `test/openai_configured_provider_test.dart` owns record interpretation,
endpoint validation, safe credential failures and per-invocation resource lifecycle.
Configured-record startup and real AOT routing belong to
`test/openai_record_startup_test.dart` and
`test/openai_configuration_context_integration_test.dart`. The
[desktop startup suite](../../../../app/test/core/openai_record_startup_integration_test.dart)
keeps stock advertisements paired with generic startup projection and observer
credential checks, plus Settings retry, overlapping saves, dismissal and exit. See
[configured-provider checks](../../../../docs/development/testing.md#configured-openai-provider-checks)
for ownership, lifecycle/failure coverage and commands; these are not live OpenAI or
real Secret Service tests.

The [Git/OpenAI startup interaction](../../../../app/plugin_interactions_test/startup/git_openai_startup_interaction_test.dart)
in `adele_plugin_interactions` starts both stock backends in the shared host.
With no provider records OpenAI stays active without advertising a model. An
invalid record is not a backend startup failure; neither a missing model nor a
failed OpenAI backend prevents Git Task creation. Stopping OpenAI preserves the exact
Git binding, existing Session authority and ability to create another Task.
This tests startup independence, not inference or OAuth. See the [focused command and prerequisites](../../../../docs/development/testing.md#focused-normal-git-task-and-startup-checks).

Backend tests in `test/openai_native_presentation_test.dart` and
`test/openai_model_provider_backend_test.dart` cover raw classification,
projection, processing bounds, preservation, all seven explicit effort values and
null across both profiles and summary/non-summary models, exact request bodies and
auth headers, rejected options, HTTP 400 without retries, guarded summary lowering,
ordered native/encrypted replay, safe projection, malformed/unsupported/empty
summaries, and compact/full display bounds. The F3g cases in the
[normal product workbench interaction](../../../../docs/development/testing.md#focused-normal-product-workbench-checks)
pair installed OpenAI with Chat against loopback Responses. They compare
serialized request prefixes through separate patch and command approvals,
including ordered native reasoning and tool results, and inspect the restored
activity without displaying private reasoning or encrypted content.

Backend affinity tests use local fake HTTP/OAuth endpoints to check first-token
retention, scope/model/endpoint/account isolation, auth recovery, cancellation and
failure settlement, redaction, unchanged bodies/replay, and nullable cache usage
across both profiles and semantic settlements. They do not assert real cache hits.
Metadata fixtures cover both profiles before/between/after output, inactive and
valid active safety-buffering forms, explicit terminals and premature EOF,
malformed safety and unknown typed payloads, and unchanged strict output validation
and replay. The workbench F3g cases inject safety-buffering metadata and check
that it does not enter requests or retained activity. The configured API-key
workbench fixture checks that experimental account and turn-state headers are
absent; their behavior on the experimental route belongs to direct backend tests.

Local fake endpoints and temporary fake credentials require no live account or
API key. Existing opt-in live smokes remain separate and do not establish summary
support. Generated transport and app adapter tests cover safe-payload mapping,
the required nullable key, and raw-only replay. Hidden chain-of-thought and
encrypted reasoning are never user-presented. Reasoning deltas and compaction UI
remain deferred. Normal Session model selection belongs to
[Model Configuration](../../../model_configuration/README.md#choosing-a-model-preset),
not to OpenAI's activity presentation.
