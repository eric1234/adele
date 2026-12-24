# Official Sign in with ChatGPT: local live proofs

Role: Retained empirical evidence, not a specification or an eligibility
determination. Could a local ADELE process register, return to the same client,
and use the actual plan grant for text, tool continuation and renewed access?
Would one active credential bundle fit in the protected value available then?

The original maintainer-run browser and terminal observations were recorded
December 4-5, 2026. The change records identify the validation toolchain as Flutter
3.38.10 / Dart 3.10.9. They concern the official open-source SIWC preview and
public API endpoints, **not** the older Codex route in the [authentication
survey](../research/openai-chatgpt-auth-integration-survey.md) and [ADR
0028](../adr/0028-experimental-chatgpt-openai-configured-instance.md), API-key
billing, or a saved desktop account. The [current developer procedure](../../plugins/openai/packages/backend/siwc-development.md)
owns prerequisites, separate consent for sign-in and plan use, modes and cleanup.
Reproducing a live run is not necessary for routine validation.

## What was observed

- **Registration, returning authorization and text.** The maintainer verified
  initial registration, identity, plan permission and returning browser sign-in.
  An instrumented attempt rejected inference HTTP 200 **before reading the
  body** because `Content-Type` was missing. On the corrected implementation,
  discovery validated 12 entries, eight visible; requested and service-reported
  model were both `gpt-6.2-sol`. Despite the missing header, the bounded SSE
  validator observed `response.completed` and nonblank assistant output.
  Renewable-session revocation was confirmed; the registration remained. This
  result supports validating an untyped 200, not accepting explicit non-SSE
  bodies, partial text or status alone. [#319](https://github.com/eric1234/adele/pull/319),
  merged record `9d1e084`; diagnostics `966b079`, correction `35bc18c`.
- **Tool continuation.** After identity verification and a plan grant, discovery
  returned 12 entries, eight visible. Both invocations requested `gpt-6.2-sol` at `medium` effort
  and reported that model. Of two functions declared in `adele`, the first
  turn proposed one validated echo; the second returned the exact receipt
  for its correlated outcome. Revocation was confirmed; registration remained.
  The proposal turn emitted **zero native items**: no encrypted reasoning items
  were replayed. Multiple proposals per response and encrypted replay have
  [fixture coverage](../../plugins/openai/packages/backend/test/siwc_tool_continuation_test.dart),
  not live evidence here. [#320](https://github.com/eric1234/adele/pull/320),
  implementation `471c403`, evidence `85f0480`, merged record `1b9050e`.
- **Renewal.** With verified identity and plan grant, the command reported
  **3,288 seconds** until the renewal window, then validated and published
  replacement credentials. Discovery with the renewed bearer returned HTTP 200;
  the bound provider completed a text response, requested and service-reported
  `gpt-6.2-sol`. Revocation of the latest renewable session was confirmed;
  registration remained. The CLI checked its directory: only the original
  host ID and empty lock. [#321](https://github.com/eric1234/adele/pull/321),
  implementation `d751bad`, evidence `5b9dfb1`, merged record `a7a6047`.
- **Catalog and sibling inference.** With verified identity and plan grant,
  the catalog returned eight visible models. `gpt-6.2-sol` and `gpt-6.2-astra`
  had `low`, `medium`, `high`, `xhigh`, `max` hints; `gpt-6.1-terra` and
  `gpt-6-luna` also had `none`. Efforts were unknown for `gpt-6.1-sol`,
  `gpt-6-astra`, `gpt-6-sol` and `gpt-5.6-luna`. These were documentation-based
  hints, **not effort values exercised**. One text invocation on the same
  authentication owner completed; it requested and reported `gpt-6.2-sol`.
  Revocation was confirmed, registration remained, and only the host ID and
  empty lock remained in the CLI directory. This short proof did not repeat
  rotation. [#322](https://github.com/eric1234/adele/pull/322), implementation
  `1cb6717`, evidence `b1717e1`, merged record `39259dc`.

## Active-session size sample

The catalog proof reported UTF-8 byte counts, not token values. In memory it
estimated one compact JSON object with space-separated scopes, decimal
timestamps, nulls omitted, and overhead for keys, quotes, escaping and
delimiters. No credential bundle was serialized for the measurement.

| Component | Bytes |
| --- | ---: |
| Access token | 2,106 |
| Refresh token | 196 |
| ID token | 1,157 |
| Registration metadata | 174 |
| Verified identity-continuity metadata | 98 |
| Granted scopes and lifetimes | 129 |
| Estimated compact JSON overhead | 296 |
| **Estimated active bundle** | **4,156** |

The three tokens alone totaled **3,459 bytes**. The estimated bundle exceeded
the then-current 2,560-byte protected-value limit by **1,596 bytes**, before
the host record-binding envelope or any earlier or uncertain session-cleanup
state. This single sample is neither a maximum nor a durable format. The
[current store](../../packages/credential_store/README.md) distinguishes its
larger capacity from the separate manual-envelope limit.

The observations do not establish availability for another account, workspace,
model or date, production readiness, browser/OS erasure, or application
eligibility. The evidence consists of the cited summaries and counts, not
account identifiers, credentials, authorization URLs or raw traces.

## Cache routing, December 23-24, 2026

Two ordinary SIWC development Sessions reported 6.30% and 15.89% token-weighted
cache reads; the latter had 60/60 consecutive local prefix matches. Separately,
the maintainer ran independent synthetic pairs with **temporary probes** against
public Responses (`gpt-6.3-astra`). Each request reported 2,257 input, five output
and zero reasoning tokens. Each repeat added only its own baseline comparison ID
to the body, unlike [ordinary inference](../../plugins/openai/packages/backend/README.md#responses-requests).
First reads and repeat writes were all zero.

| Probe revision and profile | Wait | First writes | Repeat reads | Repeat comparison |
| --- | ---: | ---: | ---: | --- |
| `787ae8ec` SIWC, no hint | None intentional | 0 | 0 | unavailable |
| `6074ed08` SIWC, no hint | 15,001 ms | 0 | 0 | unavailable |
| `72d0108b` official API key | 15,001 ms | 2,254 | 2,254 | cache_hit |
| `98d26e33` SIWC, stable `session_id` | 15,001 ms | 0 | 2,254 | unavailable |

Both responses in the last pair returned a matching key; repeat write counts
by lifetime were unknown despite zero total writes. Only the API-key control
capped output and forced a direct connection. The delayed SIWC pairs are the
closest comparison (0% versus 99.87% reads). Timing, placement and natural
variation were uncontrolled. This suggests a routing hint, not guaranteed
support, savings or reuse across a tool loop. Related reports: [OpenClaw #197532](https://github.com/openclaw/openclaw/issues/197532)
and [OmniRoute #23635](https://github.com/cheaper-inference/OmniRoute/issues/23635).
