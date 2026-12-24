# OpenAI Model Provider Backend

This pure-Dart AOT backend turns saved **OpenAI API** and **ChatGPT** records
into callable Responses and model-catalog services. It owns OpenAI protocol,
not the credential store, Session model selection, tool execution or UI.

| Task | Start here |
| --- | --- |
| Set up an account in Settings | [Save a provider](../../README.md) or [manage a saved ChatGPT account](../frontend/README.md#manage-a-saved-chatgpt-account) |
| Diagnose a missing provider or stale credential | [Saved records and credentials](#saved-records-and-credentials) |
| Apply a record edit or diagnose retirement | [Explicit configured refresh](#explicit-configured-refresh) |
| Investigate sign-in, renewal or an uncertain change | [Configured authentication controls](#configured-authentication-controls) |
| Change discovery, inference or native replay | [Catalogs](#configured-model-catalogs) · [request lowering](#responses-requests) · [streaming and retry](#streaming-and-retry) · [replay and presentation](#replay-and-presentation) |
| Validate a change | [Deterministic tests](#validation-scope); separately, [interactive SIWC development procedure](siwc-development.md) and [retained live observations](../../../../docs/experiments/openai-siwc-live-proofs.md) |

## Temporary API-key cache control

Only for a separately authorized paid comparison, not a smoke test. Follow
[local key precautions](../../../../docs/development/testing/live-providers.md#before-enabling-a-test).
Bootstrap at the repository root **before** introducing `OPENAI_API_KEY` in a
disposable local process environment. Leave every test gate unset. From this
backend directory, in a private interactive terminal outside CI:

```sh
ADELE_OPENAI_API_CACHE_CONTROL=1 dart run bin/openai_api_key_cache_comparison.dart live
```

Type `Run two billable API requests` only to authorize up to two official
Responses submissions. The control never signs in, discovers models, retries,
or reads a saved provider. Ctrl-C stops further work, not charges already incurred.
Discard the credential-bearing environment afterwards.

The [delayed SIWC pair](siwc-development.md) and this independent API pair use
the same synthetic input, low effort and 15-second pause. Only the API control
sets `max_output_tokens: 256` per request, including reasoning. At Standard
short-context Astra rates, 6,000 input tokens entirely at default write rates
and 512 output tokens total $0.08048. Input is checked **after** submission;
this estimate is not a spending cap. Compare reported counters separately from
best-effort diagnostics. Different accounts, routing, model availability, timing
and the API-only cap prevent attributing a difference to authentication alone.

## Saved records and credentials

Start at [`runOpenAiBackend`](bin/openai_model_provider_backend.dart). Only saved
records activate stock provider routes: startup arguments are rejected and legacy
environment variables cannot activate inference. An empty set starts a healthy
backend with no pair. Advertising a valid pair needs no secret read, local host
identity, sign-in or network access.

The [record schema](../../records.schema.json) declares the two types. [Stock
preparation](../../../../tools/backend_artifacts.dart) declares the backend's
consumption, slot grants and record-apply handlers; the [frontend descriptor](../../../../tools/stock_frontend_descriptors.dart)
declares the saved managed-slot presentation. Neither a schema nor an ordinary
record snapshot grants credential access. The backend validates [record fields](lib/src/openai_record_fields.dart)
independently: an invalid record is rejected, not repaired or allowed to suppress
a valid sibling.

- **OpenAI API:** [configured inference](lib/src/openai_configured_provider.dart)
  reads that exact record's manual `api-key` slot on subscription. The default
  Responses URL is `https://api.openai.com/v1/responses` **only if omitted**.
  An override must be absolute HTTPS (HTTP only on loopback), with a valid host
  and port, no user information or fragment; see [endpoint validation](lib/src/openai_endpoint.dart).
  Requests do not follow redirects. Each invocation owns its temporary provider
  and client; subsequent invocations do not reuse its decrypted key.
- **ChatGPT:** [configured SIWC](lib/src/openai_configured_siwc.dart) selects
  the record from its managed capture's **own** records and uses only its
  `session` slot. An endpoint field is invalid. Official Sign in with ChatGPT
  (SIWC) uses the fixed public Responses endpoint, not an API-key override or
  a Codex endpoint. The two services share one lazily opened authentication owner.

Each record has stable semantic inference and catalog IDs across renames,
credential changes and restarts. They name services, not credentials. The exact
registrations and their association select an immutable revision on one opaque
backend-local route. A new revision gets a new route. A model ID, option or
matching provider name cannot redirect a call. Registering or authenticating a
provider does not [select a model for a Session](../../../model_configuration/README.md#choosing-a-model-preset).

**A credential failure before HTTP is not an OpenAI rejection.** For a manual
key, distinguish no association (set the key) from a reference with no local
value (check the saved slot on this machine). Locked/unavailable storage or
an invalid binding is not evidence of absence. Reconcile an unconfirmed write
in Settings; for stale configuration, apply the current record or restart,
not retry the old binding. Startup and refreshed readers never fall back to
one another. Cancellation fences a late key read before HTTP; it cannot cancel
an OS prompt, recall a delivered key or undo a submitted request. See the
[host credential boundary](../../../../docs/architecture/contracts-and-capabilities/credential-access.md)
and [pre-network failure tests](test/openai_configured_provider_test.dart).

## Explicit configured refresh

[Settings applies a confirmed change](../../../../docs/architecture/profiles-and-configuration/configured-instances.md#applying-confirmed-record-changes)
to **one record**. The declared handler in [`OpenAiConfiguredProviders`](lib/src/openai_configured_refresh.dart)
captures its current configuration and credential authority together. It prepares
fresh inference and catalog services before replacing the old pair. Pairs advertised
at readiness are adopted only when first targeted, preserving their exact registrations
without spending a publication handle on every untouched record.

Equal ordinary values do not prove unchanged authority. Forgetting a key does
not delete the valid record. Only a complete observation can establish deletion;
an omitted target in an incomplete capture or a type mismatch cannot retire it.
Apply does not read the key, test the account, or change an active Run.

| If apply reports… | Consequence |
| --- | --- |
| Failed preflight | The old registrations remain, but their credentials may be stale. A runtime-only retry does not redo the saved edit. |
| Failed replacement after retirement | The pair is unavailable. Old bindings do not revive; even an active Run waiting on approval cannot switch to a replacement. |
| Confirmed publication, cleanup pending | Admitted work may drain on the retired route with its capture leases. Retention preserves lifetime, not credential validity. Do not repeat the apply to clear the flag. |
| Capacity exhausted | No healthy revision is evicted. Draining work may free capacity; if active revisions own all available captures, restart to capture persisted records. |
| Publication outcome unknown | Even a candidate may have admitted work. Fence further configured refresh for this backend until restart; do not guess rollback or retry. Unrelated inference and catalog routes remain usable. |

See [publication and retirement](../../../../docs/architecture/contracts-and-capabilities/publication-and-routing.md#replacement-failures)
for host guarantees and the [refresh tests](test/openai_configured_refresh_test.dart)
for adoption, capture limits and failures at each boundary.

## Configured authentication controls

For **what to do in Settings**, use the [saved ChatGPT controls](../frontend/README.md#manage-a-saved-chatgpt-account).
For **what the backend may do**, start at the [control coordinator](lib/src/openai_authentication_controls.dart).
Its [record-scoped service](../contract/README.md) is neither a ModelProvider
Capability nor the host's record-apply handler. Status reads local evidence;
they do not create a host ID, renew, open a browser or test quota.

**Which identity?** The [installation host ID](lib/src/siwc_host_id.dart) is a
nonsecret local identifier, shared by configured records but separate from the
development command's identity. Keep its directory private; inspect invalid or
inaccessible state rather than silently rotating it. Initial [browser authorization](lib/src/siwc_authorization.dart)
can obtain a new workspace-bound client. Returning authorization uses the issued
client and must verify the same host and issuer/subject mapping. Neither the host
ID, account identity nor email hint alone identifies that registration. Another
account needs its own record. The [session verifier](lib/src/siwc_session.dart)
checks signed identity and returned grants: verified identity alone does not
authorize inference. Enabling plan permission is an [explicit consent request](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery),
not proof that the grant was returned or that a model is available.

**Which lifecycle?** [SiwcAuth](lib/src/siwc_auth.dart) binds the selected
configured instance to one sign-in. Its inference and catalog share on-demand
renewal; [verified rotation](https://openid.net/specs/openid-connect-core-1_0.html#RefreshTokenResponse)
within that lifecycle does not republish the pair. Restoring previously verified
protected state is not a new sign-in and does not reset token lifetimes.
A binding cannot follow a new sign-in, even to the same registration. Ordinary
demand never attaches a missing credential, opens the browser, switches account
or changes billing. Authorization is checked again after connection acquisition
before sending the bearer; catalog publication also rechecks the exact snapshot.
Cancelling one consumer does not retire their shared owner. Retiring the instance
releases its authority; it does not sign out.

**Who may change protected state?** The host owns storage and [managed mutation
authority](../../../../docs/architecture/profiles-and-configuration/managed-credentials.md#managed-mutation-reservations).
OpenAI owns the [protected payload](lib/src/siwc_protected_state.dart), not a
user-editable import format. The [store](lib/src/siwc_store.dart) binds it to
one slot through a [capture lease](lib/src/siwc_capture_scope.dart). Deliberate
initial connection can attach or establish unregistered contents before browser
registration; after attachment the control must recapture and verify that same
lifecycle. External credential-changing work (including browser authorization,
rotation and revocation) needs an **acknowledged reservation before it starts**.
Observing credentials or seeing a pending marker is not permission to proceed.

- Deliberate auth changes fence affected executable revisions, including cold
  and draining ones. Admitted rotation may settle; already-submitted HTTP cannot
  be recalled. Other records do not queue behind the browser. Durable settlement
  and runtime publication have separate outcomes: a routing failure after a
  successful sign-in calls for apply or, if publication is uncertain, restart;
  not another sign-in.
- Uncertain effects are not harmless cancellation. Do not retry an ambiguous
  token exchange, restore old tokens by assumption or use a possibly committed
  replacement from memory. Reconcile an unconfirmed **local** write. An interrupted
  external operation needs its own recovery reservation and fresh authorization
  or cleanup, not replay of the old refresh token.
- Confirmed local sign-out clears tokens but retains the verified registration.
  It does not prove remote revocation. Forget removes local data, not the remote
  registration. If revocation or earlier issuance is uncertain, review and
  disconnect ADELE in ChatGPT Settings. A lost local acknowledgement is not a
  confirmed sign-out.

The [browser launcher](lib/src/openai_browser_launcher.dart) is not a private
channel for ID-token hints in process arguments. Keep authorization URLs, callbacks,
credentials, protected contents, remote bodies and native exceptions out of logs
and reports. Use the fixed classifications from [SIWC HTTP](lib/src/siwc_http.dart),
not error prose. For faults across these boundaries see the [authorization](test/siwc_authorization_test.dart),
[renewal](test/siwc_renewal_test.dart), [durable settlement](test/siwc_durable_settlement_test.dart)
and [configured control](test/openai_authentication_controls_test.dart) cases.

## Configured model catalogs

The Model Browser resolves the catalog associated with the exact inference
registration. `listModels()` takes no account or credential argument: it reads
afresh on that revision, without polling, retry or fallback.

| Route | How to change discovery |
| --- | --- |
| [OpenAI API catalog](lib/src/openai_model_catalog.dart) | Derive a sibling `models` URL only from a query-free path ending in `/responses`, preserving authority and prefix. A trailing slash or even an empty query makes discovery unsupported **before** a key read: dropping or forwarding a query could change the route. Inference remains available on a valid endpoint. Read this revision's key afresh and preserve exact IDs from the [API list](https://developers.openai.com/api/reference/resources/models/methods/list). |
| [SIWC catalog](lib/src/siwc_model_catalog.dart) | Use current plan authorization at the fixed `https://api.openai.com/v1/models`. The [SIWC response](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) is not the API list envelope. The [projection](lib/src/siwc_catalog_projection.dart) returns visible slugs in service order. Rotation, expiry or sign-out can invalidate a result between sending and publication. |

An empty list is a successful observation. Invalid, oversized or secret-reflecting
data fails the observation rather than publishing a partial or rewritten list.
An exact ID on the list does not guarantee compatible Responses inference or
future access. Effort hints annotate **returned** IDs only. For the public
API-key route they come from exact model cards, not the list response; custom
endpoints and unrecognized IDs have unknown support, not a known-empty set.
The SIWC projection uses its own [documented choices](https://developers.openai.com/api/docs/guides/deployment-checklist#set-up-reasoningeffort).
Neither route probes choices or changes inference to match a hint.

<details>
<summary>Model-card sources for the public API catalog lookup</summary>

[6 Astra](https://developers.openai.com/api/docs/models/gpt-6-astra), [6 Sol](https://developers.openai.com/api/docs/models/gpt-6-sol), [6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna);
[6.1 Sol](https://developers.openai.com/api/docs/models/gpt-6.1-sol), [6.1 Terra](https://developers.openai.com/api/docs/models/gpt-6.1-terra);
[5.6 Sol](https://developers.openai.com/api/docs/models/gpt-5.6-sol), [5.6 Terra](https://developers.openai.com/api/docs/models/gpt-5.6-terra), [5.6 Luna](https://developers.openai.com/api/docs/models/gpt-5.6-luna);
[5.5](https://developers.openai.com/api/docs/models/gpt-5.5), [5.5 Pro](https://developers.openai.com/api/docs/models/gpt-5.5-pro);
[5.4](https://developers.openai.com/api/docs/models/gpt-5.4), [5.4 mini](https://developers.openai.com/api/docs/models/gpt-5.4-mini), [5.4 nano](https://developers.openai.com/api/docs/models/gpt-5.4-nano), [5.4 Pro](https://developers.openai.com/api/docs/models/gpt-5.4-pro);
[5](https://developers.openai.com/api/docs/models/gpt-5), [5 Pro](https://developers.openai.com/api/docs/models/gpt-5-pro).

</details>

Distinguish unsupported discovery, locally unavailable credentials, rejected
remote authentication, usage limits, transport failure and malformed data. SIWC
also reports missing plan permission under catalog authentication, not as an
empty catalog. Report fixed classifications, not bodies, identifiers from the
account or endpoints. See [API-key fixtures](test/openai_model_catalog_test.dart)
and [SIWC catalog lifecycle](test/siwc_catalog_lifecycle_test.dart).

## Responses requests

[OpenAiModelProvider](lib/openai_model_provider_backend.dart) lowers the
[common model request](../../../../packages/model_provider/README.md#streaming-inference).
Each invocation sends explicit ordered semantic input, including current-Run
native items and correlated tool outcomes where supplied. Both profiles stream
with `store: false`; neither substitutes a response ID, remote conversation,
Session affinity header or provider cache for that input. Reported cache counts
are usage evidence, not a cache or billing guarantee.

- **API key:** uses top-level instructions, ordinary function definitions and
  an optional explicit output-token cap.
- **SIWC:** prepends nonempty instructions as a developer message so they stay
  [before replayed history](https://developers.openai.com/api/docs/guides/keep-prefix-unchanged).
  Groups offered functions in the `adele` namespace. Rejects an explicit output-token
  cap; no account-routing headers or API-key fallback. See the [preview limitations](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations).

Both profiles pass function argument schemas unchanged with [`strict: false`](https://platform.openai.com/docs/guides/function-calling#strict-mode):
omitting the flag can make optional fields required. Absence is not `null`.
Parallel calls permit multiple proposals, not concurrent or authorized tool
execution. Correlate results by call ID and preserve the original namespace
and argument spelling when needed for replay. Neither profile accepts nonempty
provider options or invocation-level native continuation state.

An explicit reasoning effort must be sent exactly or fail. Null leaves the
provider default; `none` is a request. Unsupported options are not discarded;
SIWC rejects `none` for 6.2 Sol/Astra. Inference does not use a catalog hint as
an allowlist. The independent [summary request](https://developers.openai.com/api/docs/guides/reasoning#reasoning-summaries)
uses an exact-model policy, not a name prefix: e.g. SIWC requests a summary on
6.2 Astra, not Sol. Neither a summary request nor requested encrypted continuation
guarantees displayable text. See [request fixtures](test/openai_model_provider_backend_test.dart)
and [SIWC tool and continuation fixtures](test/siwc_tools_test.dart).

### Request continuity

For terminal Responses with `usage`, inspect the literal `providerDetails`
key `openai.requestContinuity.v1` in the [evaluation handoff](../../../session_evaluator/evidence-format.md#request-continuity-and-cache-usage).
It adds no HTTP fields. Missing usage means no observations, **not** zero reads
or writes. The ordinary usage counters remain the source of token counts.

- [`local`](lib/src/openai_request_continuity.dart) observes the final lowered
  JSON frozen for submission, including selected historical replay. It counts
  `inputItems`, UTF-8 `requestBytes`, HTTP attempts and transport retries and
  records explicit `reasoningEffort`. The interval is monotonic milliseconds
  between first body writes, not latency. A retry uses the same baseline.
- `initial` starts a chain (null Run-local state). A later start after a lost
  terminal is a coverage gap, not a new Run. `unavailable` includes missing
  affinity, unrecognized, consumed, evicted or expired references, a changed
  owner (`ownerCompatible: false`) or an unsupported endpoint. Neither status
  compares requests. A response without usage can still seed the next comparison.
- `match` requires an exact ordered `inputPrefix` **and** unchanged instructions,
  tools (including schemas and order) and remaining settings. `mismatch` can
  mean any of these changed. On a prefix, `appendedItems` and `appendedTypes`
  describe the suffix (empty for identical input). Otherwise `matchingItems`
  is the zero-based first difference; `previousType` and `currentType` classify
  it, including `end` for truncation. Compact JSON spelling and member order
  within each group matter. These are neither semantic nor token comparisons.
- Optional [`reported`](lib/src/openai_response_observations.dart) summarizes
  allowlisted response reasoning settings, service tier, cache-write TTL counts,
  reasoning removals and prompt-cache diagnostics. Absent or unsupported fields
  are unknown. Neither local stability nor these observations establish cache
  eligibility, residency or reasoning reuse. No comparison request is sent.

The provider consumes one private [Run affinity](../../../../docs/architecture/execution-model/inference.md#session-routing-affinity-and-run-local-state)
reference per comparison. Only the same live registration, route and submission
owner can match. Renewal retains ownership; a different sign-in or key does not.
At most 16 baselines per registration hold packed HMAC-SHA256 tags and item types
for up to 4,096 items each. Comparisons expire after 30 minutes. Neither tags,
handles nor request contents enter these diagnostics. See [lifecycle tests](test/openai_request_continuity_test.dart).

## Streaming and retry

The [Responses implementation](lib/openai_model_provider_backend.dart) owns HTTP
attempts; the [SSE decoder](lib/src/openai_sse.dart) frames events. Interpret
completed items as output and text deltas as observations. Only an explicit
semantic terminal settles the invocation: HTTP 200, partial text, `[DONE]` or
EOF is not completion. Refusal, incomplete output and failure are distinct.
Tool-only completion does not manufacture an assistant message.

- **Opening vs inactivity:** The opening deadline spans connection acquisition
  through response headers. The subsequent rolling inactivity deadline measures
  bytes, not semantic progress: comments and partial records count. Downstream
  pause pauses the response subscription and inactivity timer. There is no
  whole-inference deadline; OS prompts and credential renewal are separate waits.
- **Retry boundary:** At most one retry of the same encoded request on the same
  route, only for eligible socket/HTTP interruptions, timeouts or premature EOF
  at a complete SSE-record boundary **before any observation or completed output
  is published**. SIWC reacquires eligible authorization on the same binding.
  Invalid bytes/events, a truncated SSE record, TLS errors, explicit provider
  rejections (including 401) and unknown errors do not qualify. No model/effort
  downgrade, reauthorization, tool repetition or new Run. After publication,
  an interruption preserves the partial evidence and fails the invocation; it
  does not turn that evidence into a completed turn.
- **Compatibility:** A missing SIWC content type may still yield a valid stream;
  a declared non-SSE body or untyped non-stream response is not a retry signal.
  SIWC requires completed-item evidence for success. Its [output guard](lib/src/siwc_responses.dart)
  rejects reflected private session values rather than rewriting tool arguments or replay items.
  Known informational metadata and valid safety-buffering notifications are
  sideband, not output, moderation decisions or a request to switch models.
  The [first-party parser](https://github.com/openai/codex/blob/cfc11bfab31c6885ec8213ece435fc3347eda7a4/codex-rs/codex-api/src/sse/responses.rs)
  motivates this distinction; ADELE still rejects malformed active metadata and
  unsupported typed directives rather than interpreting them as authoritative.
- **Diagnostics and cleanup:** Inspect the fixed transport stage, cause, attempt
  count and publication flag to distinguish an opening timeout, idle stream and
  missing terminal. A failed attempt to read an HTTP error body does not make the
  known rejection retryable. For a structured SIWC usage rejection consult ChatGPT
  Settings > Usage, not a different billing route. Do not log exception text,
  native payloads or headers. Dart connection acquisition (including DNS) and
  platform cancellation may outlive bounded waits. Late requests are fenced
  before submission; cancellation cannot retract a request already sent, prove
  rollback or authorize another attempt.

Use the [reliability tests](test/openai_streaming_reliability_test.dart), [SIWC
diagnostics](test/siwc_stream_diagnostics_test.dart) and [Chat continuation over
loopback](../../../../app/plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart)
to separate parser, transport and orchestration behavior.

## Replay and presentation

The [Contract](../contract/lib/openai_contract.dart) declares distinct native-item
and safe-presentation identities. The backend preserves supported native reasoning
and compaction items, including encrypted contents, in their original order for
**current Run-local continuation**. Neither an activity view nor a terminal
response ID supplies [historical replay eligibility](../../../../docs/architecture/execution-model/inference.md#historical-item-replay).

Only the exact public API Responses URL and the fixed SIWC profile participate.
The [API-key owner](lib/src/openai_replay.dart) compares each newly delivered
key privately with a volatile, randomly keyed MAC. The comparison tag stays in
the backend; an unrelated random scope changes on a different key or lost proof.
SIWC uses the exact selected sign-in binding, which follows validated token
renewal but not a new sign-in. The body is fixed for that owner; retries do not
select a different account or drop replay items.

The [normalizer and lowering](lib/openai_model_provider_backend.dart) support
completed messages, function calls and opaque encrypted reasoning. Preserve
assistant phase, item IDs, namespace and original argument spelling. Decline an
exchange containing compaction, unsupported formats, reasoning without encrypted
content, refusal or a known model substitution (the selected alias's dated
snapshot is compatible). This is ordered [stateless conversation input](https://developers.openai.com/api/docs/guides/conversation-state),
not lossless storage of the wire response: text parts are joined and annotations
are not replayed. Changes before an item, including developer instructions,
tool definitions and earlier portable-only history, may prevent [reasoning reuse](https://developers.openai.com/api/docs/guides/reasoning).
The [installed request test](../../../../app/plugin_interactions_test/execution/durable_chat_openai_retry_interaction_test.dart)
checks serialized input, not a remote cache hit.

[Native projection](lib/src/openai_native_presentation.dart) can attach a bounded
display of provider-supplied reasoning-summary text without changing the raw
item. Invalid, unsupported or empty summaries yield no presentation. The
[frontend](../frontend/lib/openai_frontend.dart) validates and renders only
that safe payload; generic Chat and app hosting do not parse OpenAI schemas.
Never decode encrypted content or expose hidden reasoning. A missing renderer,
projection failure or unavailable summary does not alter replay, grant execution
authority or settle the Run. Compare the [projection tests](test/openai_native_presentation_test.dart)
with [request replay and restored activity in the workbench](../../../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart).

## Validation scope

From a bootstrapped checkout, `dart tools/adele.dart test --target openai_model_provider_backend`
runs the backend suite (leave live gates unset). Use the unit and loopback
destinations above for individual protocols. For a component boundary, choose
the smallest relevant fixture:

| Question | Test destination |
| --- | --- |
| Can anything besides valid records activate routes? | [Legacy activation is rejected](test/stock_openai_activation_test.dart), [record startup](test/openai_record_startup_test.dart), [exact AOT dispatch](test/openai_configuration_context_integration_test.dart) |
| Are credentials and publication bound to the correct revision? | [API-key instance](test/openai_configured_provider_test.dart), [SIWC instance](test/openai_configured_siwc_test.dart), [targeted refresh faults](test/openai_configured_refresh_test.dart) |
| Do saved-account controls and backend agree? | [Prepared Settings presentation](../frontend/test/desktop/prepared_chatgpt_settings_test.dart); [host-backed API-key records](../frontend/test/desktop/openai_record_provider_integration_test.dart); [prepared SIWC backend and managed host transport](../../../../app/test/core/prepared_siwc_integration_test.dart) |
| Does the selected account and model reach a Run? | [Cross-plugin Model Browser](../../../../app/plugin_interactions_test/configuration/openai_model_browser_interaction_test.dart) and [configured ChatGPT execution across approval](../../../../app/plugin_interactions_test/execution/configured_chatgpt_execution_interaction_test.dart) |

Synthetic credentials, controlled streams, loopback HTTP and actual prepared
components exercise different boundaries; none proves access to a real account.
Use the [testing guide](../../../../docs/development/testing.md) for maintained
targets. [Disposable Secret Service](../../../../docs/development/testing/native.md#disposable-secret-service)
checks native persistence separately. [Opt-in API-key live tests](../../../../docs/development/testing/live-providers.md)
and the [eligible user's interactive SIWC proof](siwc-development.md) are not
routine validation or stock activation mechanisms.
