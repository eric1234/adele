# Local Sign in with ChatGPT developer proof

Use the [interactive command](bin/openai_siwc_development.dart) only to check
interoperability with OpenAI's [official open-source SIWC flow](https://developers.openai.com/siwc/token-sharing-open-source).
It keeps authentication in memory. It does **not** sign in a [saved ChatGPT
account](../frontend/README.md#manage-a-saved-chatgpt-account), publish a desktop provider, or use an API key.
For past results, see the [retained live proofs](../../../../docs/experiments/openai-siwc-live-proofs.md);
for routine work, use the [offline fixtures](test/siwc_development_test.dart).

## Before contacting OpenAI

- **Establish eligibility first.** A maintainer must establish ADELE's rights and
  compliance with the [SIWC Terms](https://openai.com/policies/sign-in-with-chatgpt-terms/):
  app identity and branding, applicable open-source and devkit licensing, privacy,
  security, and no charge for plan use. ADELE does not incorporate the OpenAI
  devkit. Public source is not a project license; local or unreleased status
  does not establish eligibility. For a paid or remotely hosted application,
  consult OpenAI rather than assuming the OSS preview applies.
- **Give a legally adequate privacy notice before processing account data.**
  Explain who processes what data, why, retention and contact; provide the
  required disclosures, consents and controls. Neither this page nor the CLI
  prompts supply that notice, establish a license, or accept terms for anyone.
  If these prerequisites are not met, stop. See also the [outstanding desktop
  privacy, Usage and release requirements](../frontend/README.md#privacy-and-live-use).
- Use only the eligible user's account and workspace, for **that user's own
  request**, in their local desktop runtime. No CI, remote agent, shared service,
  pooled accounts, limit bypass or background use. Use a private terminal with
  interactive stdin and stdout, a system browser, an available IPv4 loopback
  port and private local state outside the checkout. Do not record the session.

## Choose one proof

From the repository root, select the [pinned Flutter SDK and its Dart](../../../../docs/development/toolchain.md#select-the-integrated-sdk)
and run `dart tools/adele.dart bootstrap` on a fresh checkout. The text control is:

```sh
dart run plugins/openai/packages/backend/bin/openai_siwc_development.dart live
```

For a different proof append **one** option from the table to `live`. At the
first prompt, type `Continue with ChatGPT` only to authorize creating or reusing
the local host ID and starting browser sign-in. OpenAI receives the ADELE name
and opaque host ID. Check the app identity, workspace and requested permissions
in the browser: identity, renewable access and optional plan use, not chat
history. Never supply passwords, cookies, callback codes or tokens in the
terminal. A verified identity is not a plan grant. Without the returned
`chatgpt.tokens.use.direct` permission, no discovery or inference is sent.

**Sign-in does not authorize a model request.** Each `Run ...` prompt below
asks separately for permission to discover models and use the user's ChatGPT
plan or applicable credits. Anything other than the exact phrase skips that action.

| Append to `live` | Confirmation and expected result |
| --- | --- |
| Nothing | `Run one probe`: select the first `visibility: "list"` slug in server order. Send one fixed text prompt without tools; require completed, nonblank assistant output. Report the requested and service-reported model (or `not reported`), not the output. No inference retry. |
| `--cache-comparison` | `Run cache comparison`: discover the exact visible `gpt-6.3-astra` and send at most two independent requests with identical synthetic input and low effort. Only the repeat adds `prompt_cache_options.comparison_response_id` from the first completed response. No output replay, renewal or inference retry. |
| `--cache-comparison --session-id-header` | `Run cache comparison`: the same delayed pair with a fresh random `session_id` header on both Responses requests. OpenAI can link them. ADELE neither prints nor saves the identifier. No value argument is accepted. |
| `--returning` | `Sign in again with this registration` optionally tests a second browser sign-in to the **same issued client and host in this process**. `Run one probe` is still separate and optional. Returning sign-in isn't needed to diagnose a probe failure. |
| `--catalog` | `Run catalog proof`: requires renewable access. Report credential **byte counts** in memory, visible model IDs, labels and known/unknown effort hints. Use the same authentication owner for one fixed text invocation; require completed nonblank output and a service-reported model. |
| `--tool-continuation` | `Run tool continuation`: authorize up to two invocations. OpenAI receives a fixed prompt and two harmless function definitions. The proof accepts only validated echo proposals, then sends completed items and call-correlated local receipts in order. `outcome-confirmed` means the final answer returned the exact receipts. No shell or project tools run. |
| `--renewal` | `Run renewal proof`: requires renewable access. Leave the terminal open until near expiry (normally about 55 minutes; maximum wait 65 minutes). Require a published replacement, then discover models and complete one nonblank text response with a service-reported model using renewed authorization. |

Only catalog, tool and renewal proofs accept a trailing `--model`, for example
`live --catalog --model gpt-6.2-sol`. An explicit slug must be visible; if omitted,
the proof prefers `gpt-6.2-sol` if listed, otherwise the first visible slug. There is no
model substitution on rejection, account switch or API-key billing fallback.
Discovery uses `GET https://api.openai.com/v1/models`; inference uses
`POST https://api.openai.com/v1/responses`, explicit input, `store: false` and
streaming. No project data is sent. Unlike the text and cache controls, each provider
invocation may retry one transport interruption before publishing any output
or observation. See the [text control](lib/src/siwc_probe.dart), [catalog and
renewal proofs](bin/src/siwc_text_validation.dart), and [tool proof](bin/src/siwc_tool_continuation.dart).

The [cache check](bin/src/siwc_cache_comparison.dart) aims for 4,000-6,000 input
and under 1,000 output tokens including reasoning across both requests. These
are estimates, **not caps**. The first completion must report 2,000-3,000 input
and 1-499 output tokens, the expected model and a safe response reference.
After validation the proof waits 15 seconds, then rechecks the original grant.
Ctrl-C during the pause skips the repeat and starts cleanup. The repeat reports
`validated_baseline_to_repeat_start_ms` using a monotonic clock, from validation
through the pause and grant check, before opening the repeat connection. The
delay is experimental, not a guarantee that the comparison record is ready.
The [SIWC preview](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)
does not guarantee [comparison diagnostics](https://developers.openai.com/api/docs/guides/prompt-caching/diagnostics).
Only a structured rejection naming the comparison parameter attributes an HTTP
rejection to it. Completion without a recognized hit or classified miss is
inconclusive. Compare the classification with the reported counters; `unknown`
is not zero. One pair cannot measure hit rate or diagnose a tool loop.

Only `mode=siwc_session_id_header` reports the returned top-level cache key as
`matches_header`, `different`, `absent` or `invalid`. Header handling is not
guaranteed. Compare the repeat's `cached / input` with the no-header control
separately: a matching key does not establish reuse, and zero writes or an
unavailable comparison do not rule out a reported read.

## Stop, clean up and report

1. Skip the request, let it finish, or use Ctrl-C and wait for cleanup. The CLI
   signs out its in-memory owner, attempting revocation for the latest and any
   other known renewable sessions with their issued client. Only an empty HTTP
   200 from the discovered revocation endpoint confirms a token's revocation;
   temporary failure gets at most one retry. `No renewable credential remains
   locally` is not confirmation of remote revocation. Local references are
   dropped, not securely zeroized.
2. **Revocation is not registration deletion.** A new process remembers the
   host, not the client or account; initial sign-in can create another
   workspace-bound registration. Review unused connections in ChatGPT Settings.
   If revocation/cleanup is unconfirmed, the process died after consent, or an
   exchange or rotation had an unknown outcome, disconnect ADELE there. Never
   resubmit a possibly consumed code or refresh token. Cancellation cannot undo
   submitted requests. Check [ChatGPT Settings > Usage](https://chatgpt.com/settings/usage)
   for usage or limits; do not switch billing or retry a rejection.
3. The CLI's [development state](lib/src/siwc_host_id.dart) normally contains
   only `host-id` and the empty `host-id.lock` in `development/openai-siwc/`
   under ADELE's local-state root. On Linux that root is `$XDG_STATE_HOME/adele/state`
   if `XDG_STATE_HOME` is absolute, otherwise `$HOME/.local/state/adele/state`.
   Catalog and renewal check this directory, not OS or browser storage.
   If the check fails or state is malformed
   or inaccessible, inspect local files and permissions privately; don't delete
   the ID to recover. Deletion changes the host, not remote access.
4. Report only the fixed stage/condition or failure classification, relevant
   status/counts, validated model IDs and cleanup outcome. For the simple probe,
   `Probe:` distinguishes discovery, selection, HTTP and stream validation. An
   inference 200 without `Content-Type` (`validating_untyped_stream`) still needs
   valid SSE and explicit completion; a non-SSE media type, partial text or 200
   alone is not success. Do not retain credentials, account identifiers (including
   email), host/client IDs, browser or callback URLs, screenshots, network traces,
   raw payloads, model text, tool values or encrypted items as artifacts.
