# OpenAI Frontend

`openai_frontend` owns the read-only Settings presentation for a saved ChatGPT
provider and the compact and rich Inspection views for provider-supplied OpenAI
reasoning summaries. All three use the same prepared EVC. The plugin depends on
Flutter, public `adele_ui`, and its own `openai_contract`, not the backend, app,
kernel, or Chat implementation. The app hosts the EVC rather than linking a
native OpenAI widget.

## Saved ChatGPT Status

In **Global Settings > Providers**, save a **ChatGPT** provider, expand its
details, and choose **Check status** under **ChatGPT authentication**. Opening
Settings or expanding a record does not check credentials. The presentation is
not an ordinary field editor; an unsaved provider has no status action.

The managed `session` slot in [`records.schema.json`](../../records.schema.json)
selects `dev.adele.openai.authentication`. Its stock descriptor invokes
[`buildAuthenticationStatus(String recordId)`](lib/authentication_status.dart).
The compiler generates `ChatGptAuthenticationServiceClient` from the
[shared contract](../contract/README.md#configured-chatgpt-authentication).
The mount receives only the saved record ID. Its owning-backend bridge permits
only unary `readStatus` on that record, with no streaming methods. Other methods
on the generated client are not grants. This view does not receive any
Inspection data, Settings handles, credential references or protected values.

Each check makes one local observation. While it is pending, this view does not
issue another check; siblings remain independent. A new mount does not inherit
the old result. The panel distinguishes no account, signed out, identity-only
sign-in, plan permission, expiration, interruption, storage or configuration
problems, and uncertainty about earlier remote access. Even an unexpired local
grant does not establish remote eligibility, limits or successful inference.
Failed checks show fixed text rather than exception details. Checking cannot
sign in, renew, reconcile, sign out, or publish an inference route.

Graphical authentication and live account validation are not provided. Before
adding authorization, follow the [SIWC Terms](https://openai.com/policies/sign-in-with-chatgpt-terms/)
on privacy notice before processing personal data, consent and user control.
The [registration guide](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)
and [account guidance](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions)
distinguish adding a registration, returning to a verified account, and granting
plan use. Email alone does not identify a registration. The
[UI guidelines](https://developers.openai.com/siwc/ui-ux-guidelines) call for an
approved **Continue with ChatGPT** button, a dismissible welcome only on first
plan-enabled sign-in, and plan-use disclosure with a **Manage usage** link when
requests use that plan. This status compiler supplies neither branded assets nor
a link-opening API; preparation for a future interactive view must not grant
arbitrary URL, browser, or filesystem access.

## Safe Presentation Boundary

OpenAI follows the canonical Contract/Backend/Frontend split. Pure-Dart
[`openai_contract`](../contract/README.md) owns the activity identities and
payload schema, not presentation algorithms. Raw identity remains `openai.responses.item.v1`, version 1;
this frontend is registered for safe presentation kind
`openai.responses.reasoning-summary.v1`, version 1. The backend owns raw Responses
classification and projection of supported nonblank `summary_text` parts.
Unsupported kinds/versions, compaction or other item types, malformed summaries,
and empty summaries produce no safe presentation, without affecting raw replay.

The projection's compact heading is capped at 160 Unicode code points, including
an ellipsis when truncated. Full display text retains at most 32,768 code points
across 128 trimmed, nonblank parts; `truncated` reports loss from that full display
bound, not merely shortening the compact heading. Before trimming or Unicode
iteration, the backend declines input above 1,024 parts or 262,144 aggregate
UTF-16 code units. Within that input budget it validates even discarded suffix
parts, so truncation cannot hide malformed summary structure. These limits apply
only to presentation, never native replay.

Backend emits generated `ModelProviderNativePresentation(kind, compactText, data)`
through required nullable `ModelProviderOutput.nativePresentation`. Null denotes
semantic absence, but generated keys remain required. The generic app adapter maps
the same fields to immutable orchestration `ModelNativePresentation` on optional
`ModelNativeOutput.presentation`. No UI projection DTO or projector callback is
involved. Generic Chat applies display-control escaping to compact text and
reapplies its 160-code-point cap after escaping, independently of OpenAI activation.
The full safe payload is escaped separately by this interpreted Inspection view.
Only this map crosses the native-activity EVC bridge:

```text
{
  'summaryParts': List<String>,
  'truncated': bool,
}
```

The EVC does not receive the raw native envelope, compatibility metadata,
encrypted content, native item IDs, Run/kernel/controller objects, or execution
and approval authority. Raw `nativeMetadata` remains exact and the only native
replay source; safe presentation is never replayed. The summary is provider-supplied
visible text, not hidden chain-of-thought disclosure or an attempt to decode
encrypted reasoning.

`buildOpenAiReasoningInspection` reads the map through
`readModelNativeActivityData`, validates its shape before showing any parts, and
renders a `Reasoning summary` heading, ordered plain-text parts, and an explicit
truncation indicator when needed. Its defensive UTF-16 ceiling accommodates the
backend's Unicode code-point bound. `inspectionDisplayText` escapes unsafe
display characters without changing replay data. The card has no tool controls,
approval buttons, model calls, or continuation actions.

`buildOpenAiReasoningCompact` uses the same safe data, displaying a bounded first
summary part. Common
hosting owns inspect interaction and card controls; the compact EVC receives no
navigation callback. If custom compact presentation is unavailable, common code
retains the provider-approved `compactText` rather than hiding the activity.

## Composition And Lifetime

Generic `app/lib/frontend/application_frontend_bootstrap.dart` registers
`ModelNativeActivityPresentationContribution(presentationKind, createInspection)`
at public `modelNativeActivityPresentationContributions`. The factory has type
`Widget Function(ModelNativePresentation)` and hosts this EVC through existing
`PreparedFrontend`. The installation's data-only `modelNativeActivity` descriptor
supplies the exact kind, extension IDs, and the `buildOpenAiReasoningCompact`
and `buildOpenAiReasoningInspection` entrypoints in
[`openai_frontend.dart`](lib/openai_frontend.dart). Activation owns
loading and exact registration/resources, without OpenAI identity imports,
projection, raw interpretation, or display-safety algorithms. Generic Chat and
Inspection never parse OpenAI fields.

The activation also registers
`ModelNativeActivityCompactPresentationContribution` at
`modelNativeActivityCompactPresentationContributions`. Both roles resolve exact
safe kind with zero/one/many semantics and independent exact-binding liveness.
Compact unavailability, ambiguity, or failure preserves factual safe-text fallback;
rich unavailability preserves the card with bounded unavailable framing.

`ModelNativeActivityPresentationResolver` matches exact safe presentation kind.
Zero matches make rich Inspection unavailable while safe activity still exists,
one supplies a retained binding, and many are explicitly ambiguous without priority.
The OpenAI activity views activate independently of model backend readiness,
credentials, Chat, and tool frontend support. Missing/corrupt EVC, malformed data,
and bounded factory/interpreted failures do not fail the Run or trigger
source compilation or a native card fallback. Exact-generation retirement removes
the old view and invalidates its resources; replacement requires fresh resolution,
never stale-resource retargeting.

Chat counts tool proposals and native `output.presentation != null` occurrences
per successfully completed invocation, independently of frontend activation.
One appears directly through compact presentation; two or more use one group.
Narration and opaque native outputs do not count. Group headings prefer tool-batch
narration when tools are present, then safe compact text, then operation count.
Reasoning-only activity appears before canonical final assistant text. Group
Inspection interleaves compact tool/native rows by exact `output.sequence`;
common row interaction prepends individual cards whose expanded bodies use rich
presentation. Existing cards retain independent collapse/dismiss state. Terminal
activity survives through host-owned
[execution history](../../../../docs/architecture/execution-model.md#terminal-execution-history),
not canonical Chat history or persisted cards. Restored activity uses the same safe
presentation boundary; stored native envelopes are historical evidence, never
future continuation input.

## Prepared Artifact

The Linux launcher prepares the OpenAI EVC alongside other stock frontends.
It installs `frontend.evc` and `backend.aot` in the one `dev.adele.openai`
installation, with descriptors from
`tools/stock_frontend_descriptors.dart`. Runtime discovers both components from
`ADELE_PLUGIN_INSTALLATION_ROOT`; there is no separate frontend artifact define.
The build-time entrypoint is `app/tool/compile_openai_activity_frontend.dart`.
From `app/`, with an existing output parent directory:

```sh
ADELE_REPOSITORY_ROOT="$(git rev-parse --show-toplevel)" \
ADELE_OPENAI_ACTIVITY_FRONTEND_OUTPUT="/absolute/path/to/openai.evc" \
flutter test --no-pub --concurrency 1 tool/compile_openai_activity_frontend.dart
```

The two environment variables are compiler inputs, not runtime configuration or
model options. The `app/tool` compile harness is checkout tooling standing in for
future installation/update preparation, not runtime activation. See
[app frontend preparation](../../../../app/README.md#prepared-chat-frontend)
for the stock artifacts, the selected Flutter/eval pin, independent activation,
and source-checkout path limitations. Descriptors describe prepared execution and
presentation roles, not profile participation. Profiles, installation management,
and portable packaging remain deferred.

## Validation Scope

Run `dart tools/adele.dart test --target openai_frontend` from the repository
root. Focused coverage includes:

- The [activity presentation suite](test/openai_activity_frontend_eval_test.dart)
  compiles the OpenAI EVC and mounts the compact and rich views. It checks safe
  data and escaping, fallbacks, and retirement of one role without losing the other.
- The [status widget suite](test/authentication_status_eval_test.dart) mounts the
  compiled Settings widget with deterministic replies to the generated request.
  It covers pending and late results, local plan/expiry distinctions, and safe
  failures, without a keyring or live account.
- The [prepared Settings integration](test/desktop/prepared_chatgpt_settings_test.dart)
  exercises the saved slot using the actual stock EVC and AOT backend with
  synthetic local authentication.
- The [host-backed provider suite](test/desktop/openai_record_provider_integration_test.dart)
  tests the stock **backend**, not the activity widgets. It uses the existing
  development-only desktop host to check account-specific inference, catalogs,
  refresh and Settings-driven route changes against loopback HTTP. See
  [configured-provider checks](../../../../docs/development/testing.md#configured-openai-provider-checks)
  for focused commands, prerequisites and the cases retained by desktop.

Pure-Dart classification, projection, bounds and native preservation belong to
[Backend](../backend/README.md#validation-scope). The
[normal product workbench interaction](../../../../docs/development/testing.md#focused-normal-product-workbench-checks)
exercises safe reasoning/tool Inspection after reopening a Chat Session; the raw
native items are checked separately in the actual continuation request.
The [Model Browser interaction](../../../../docs/development/testing.md#model-browser-interaction)
checks Model Configuration using OpenAI, not OpenAI activity presentation.
None of these deterministic suites establishes live-provider summary support.

Hidden chain-of-thought and encrypted reasoning are never user-presented.
Reasoning deltas, compaction/configuration UI, arbitrary plugin
drill-down, Source/Diff/Console navigation, terminal/PTY/full-output views, and
workbench restoration remain deferred. Summary request support is provider-local
and narrowly guarded, as documented in the [backend README](../backend/README.md).
