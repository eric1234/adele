# OpenAI frontend

`openai_frontend` supplies the saved ChatGPT account panel in Global Settings and
the compact and expanded views of OpenAI reasoning summaries. They share a
prepared frontend artifact, not access to each other's data. For the API-key
editor, use [Save an API provider](../../README.md#save-an-api-provider).

## Manage a saved ChatGPT account

Open **Global Settings > Providers** and expand the **ChatGPT** record you want
to manage. If you do not have one yet, [create the record](../../README.md#save-a-chatgpt-account).
Use one record per independently registered account. Authorization requires a
system browser, an IPv4 loopback callback, and local protected storage (currently
Linux x64 Secret Service). See [privacy and live-use prerequisites](#privacy-and-live-use).

1. Under **ChatGPT authentication**, read **Your account and privacy**, then
   choose **Check status**. Opening Settings or expanding the row does not read
   protected credentials. The check reads only this saved association on this
   device; it does not open a browser, renew a token, contact OpenAI or test a
   model. A connected account may show an email hint from its validated ID
   token. It is a display hint, not a selector or proof of email ownership.
2. For a new account choose **Connect account**. Review the explanation, then
   **Continue with ChatGPT**. In the system browser, check the account,
   workspace, ADELE identity and permissions offered by OpenAI. Enter login
   credentials only at OpenAI, never in ADELE. Keep the provider row open until
   the result arrives. The local association can be saved *before* sign-in
   finishes. If Settings asks for **Reload**, wait for the result first; Reload
   may ask you to discard unsaved drafts.
3. Read both the **account result** and the **runtime update**. If signed in
   without plan permission, identity is connected but this provider cannot list
   models or run requests. To ask for plan use, choose **Enable plan access**,
   then **Continue with ChatGPT** and review that permission at OpenAI. It can
   still be declined. **Reconnect account** instead reuses the registration for
   the same account; it does not force plan consent or switch billing routes.
4. With local plan permission and **Runtime provider configuration updated**,
   [create or select a Model Preset for this provider](../../../model_configuration/README.md#choosing-a-model-preset).
   No second Save, apply, sign-in or restart is needed. Publication makes the
   configured provider and its model list service available to new selections;
   it does not check remote eligibility, quota, model compatibility or response
   completion. Even unexpired local access is not a successful model request.

### Status and recovery

| What the panel reports | What to do |
| --- | --- |
| Signed out, sign-in required again, or expired without renewable access | Use **Reconnect account** for the same registration. If the panel says renewal *may* be possible, the check has not performed it or established that it will succeed. |
| Credentials missing on this device | **Connect account** can establish the local credentials. If the panel itself is unavailable, there is no manual token field or API-key fallback. |
| Authorization cancelled, timed out, denied, or no final result | **Check status** before acting again. **Cancel authorization**, collapsing the row, leaving the panel, Reload, or closing Settings withdraws the attempt, not a completed local write or remote exchange. If busy, wait and check again. |
| Local write uncertain | Use **Reconcile local state** and confirm. This reads what was actually saved; it does not repeat sign-in or revocation. A stale record instead needs **Reload**. Unavailable storage or a failed check is not proof that credentials are missing. |
| Authentication interrupted | **Recover authentication** starts a *new* browser authorization. To clean up instead, use **Recover sign-out** for known renewable sessions. Earlier remote access may remain. |
| Account change confirmed, runtime update unavailable | The local change stands. Use **Retry application** only if the account panel reports a retryable runtime failure; Reload first if required. If the runtime update is **unconfirmed**, restart ADELE before relying on this provider. Do not repeat sign-in to repair publication. |

**Sign out** asks OpenAI to revoke known renewable sessions and, on confirmed
local clearing, retains the registration, provider and presets. Read the outcome:
confirmed revocation covers the retained renewable access; no renewable token
is not proof of disconnection. If revocation is unconfirmed, disconnect ADELE in
ChatGPT Settings. If the *local* change was not confirmed, do not assume you
signed out on this device either.

**Forget association** removes the association and retained registration *on this
device*. It does not disconnect the app at OpenAI, delete the provider record
or delete its Model Presets. Sign out first when requested. Exceptional **Forget
locally** requires separate confirmation and does not bypass an invalid host
binding or establish remote cleanup; disconnect ADELE in ChatGPT Settings. A
later sign-in can require a new registration. To delete the record as well,
Reload after removal and use the record's ordinary deletion control.

### Privacy and live use

ADELE processes account and registration information and keeps authentication
credentials in protected storage on this device. With plan access, using this
provider sends eligible requests **and their supplied context** to OpenAI and
may consume plan allowance or credits. A [temporary routing hint](../backend/README.md#responses-requests)
lets OpenAI link requests for the same model and sign-in across Runs in one
live Session. It is not the saved Session ID. Connection is not blanket consent for
background inference, shared plan use, or unrelated requests. Review limits in
[ChatGPT Settings > Usage](https://chatgpt.com/settings/usage).

Before release or live use, maintainers must establish eligibility and licensing,
meet the [Sign in with ChatGPT Terms](https://openai.com/policies/sign-in-with-chatgpt-terms/)
and [branding requirements](https://developers.openai.com/siwc/ui-ux-guidelines),
and provide an adequate project privacy notice *before* processing account data
(who processes what, purposes, retention and contact). The inline notice is not
that legal determination; public source or local use does not establish eligibility.
The initial dismissible plan-use welcome, ongoing plan/credit disclosure near
execution, Manage usage control and limit-specific guidance remain outstanding
release work. The [branded button](lib/chatgpt_button.dart)
embeds the white mark; ADELE remains the app identity.

## Safe presentation boundary

If OpenAI returns a supported visible reasoning summary, Chat can show the
first part as compact activity; open Inspection for the ordered text and any
truncation notice. A summary is provider-supplied text, not hidden reasoning.
An opaque item or an absent summary need not produce any activity. Neither
summary view can continue a Run, approve a tool, or disclose encrypted content.

The [backend projector](../backend/lib/src/openai_native_presentation.dart)
validates and bounds the reasoning item before emitting the [safe payload](../contract/README.md#native-activity-identities).
`buildOpenAiReasoningCompact` and `buildOpenAiReasoningInspection` in
[`openai_frontend.dart`](lib/openai_frontend.dart) receive only `summaryParts`
and `truncated`. They validate the whole payload before displaying text and
escape unsafe display characters. Neither the raw item nor its IDs cross this
bridge. Raw native metadata, not a rendered summary, is the source for replay.

The host resolves compact and rich [activity presentations](../../../../docs/architecture/plugin-system/presentation.md#activity-inspection)
independently by exact safe kind. If the compact view is missing, ambiguous or
fails, the host can still show the provider's safe compact text. If the rich
view is unavailable, the activity remains, without a raw-item viewer. Neither
failure changes the Run. Reopened activity uses [presentation history](../../../../docs/architecture/execution-model/evidence.md#presentation-history),
not a summary inserted into the canonical Chat transcript.

## Entrypoints and validation

| Task | Owner and evidence |
| --- | --- |
| Change the saved account panel | [`buildAuthenticationStatus(String recordId)`](lib/authentication_status.dart) and [status/result text](lib/authentication_feedback.dart). The saved `session` slot mounts with only its record ID. The [descriptor](../../../../tools/stock_frontend_descriptors.dart) allowlists `readStatus`, `change` and `authorize` on its [owning backend service](../contract/README.md#configured-chatgpt-authentication), not browser, keyring or record-edit access. |
| Check account actions and recovery | [Widget tests](test/authentication_status_eval_test.dart) exercise the compiled panel; [prepared Settings integration](test/desktop/prepared_chatgpt_settings_test.dart) crosses the actual EVC/AOT boundary with synthetic OAuth and storage. These are not live-account evidence. |
| Check native display | [Compact and Inspection tests](test/openai_activity_frontend_eval_test.dart) cover safe data, escaping, truncation, fallback and retirement. [Workbench interaction](../../../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart) covers restored activity separately from native continuation. |
| Build or test the frontend | The app loads the stock `frontend.evc`; it does not link OpenAI widgets or compile plugin source at startup. For checkout builds use the [OpenAI compiler harness](../../../../app/tool/compile_openai_activity_frontend.dart) and [desktop preparation guide](../../../../docs/development/toolchain/desktop-artifacts.md#reproduce-a-frontend-compile). The focused root command is `dart tools/adele.dart test --target openai_frontend`. |
