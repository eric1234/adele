# OpenAI providers

In the desktop app, open **Global Settings > Providers**. You can do this before
opening a Project. Choose the type for the account you intend to use: **OpenAI
API** uses an API key at a Responses endpoint; **ChatGPT** uses a separately
authorized ChatGPT plan. Saving the record does not authenticate it. Neither
route falls back to the other. Use
separate provider records for Work and Personal. No environment variable,
command-line probe or separate installation per account is needed.

## Save an API provider

1. Choose **Add**, select **OpenAI API** and enter a **Name**. Leave **API
   endpoint** blank for `https://api.openai.com/v1/responses`. If using a custom
   service, enter its full Responses URL, not a base URL. Use only a destination
   you trust with the key and request contents. HTTPS is required except on
   loopback; embedded credentials and fragments are not accepted.
2. Choose **Create** and expand the **saved** provider. Under **API key**, select
   **Check credential status**. For **No credential configured**, choose **Set
   credential**, enter the key in the masked field, then **Store credential**.
   The record holds a reference, not the key. Protected storage currently
   requires Linux x64 Secret Service.
3. Look for **Credential stored locally** and the separate **Runtime application**
   result. **Applied** means the running provider configuration was updated,
   not that OpenAI accepted the key. If not applied, use **Retry application**
   when offered; if **Restart required**, restart ADELE. Neither case calls for
   storing the same key again.
4. [Create a Model Preset and check the Session's choice](../model_configuration/README.md#choosing-a-model-preset).
   Choose the model on the intended provider; one provider can serve several
   presets. A listed model is not a test of inference. If a custom endpoint does
   not support model discovery, the preset editor also accepts a manual model ID.

To rotate a key, check the saved slot and choose **Replace credential**. If the
reference exists but the key is confirmed missing locally, use **Set credential
on this machine**. Locked or unavailable storage is not proof of absence. For
an uncertain write, use **Reconcile** rather than repeating it. **Forget
credential** removes the local association, not the provider record or the key
at OpenAI; forget the credential first if you also want to delete the record.

## Save a ChatGPT account

Choose **Add**, select **ChatGPT**, enter a **Name**, then **Create**. Expand the saved
record; the draft has no sign-in control. Follow [Manage a saved ChatGPT
account](packages/frontend/README.md#manage-a-saved-chatgpt-account) to check
local status, connect in the browser, and distinguish identity-only sign-in
from permission to use your plan. Use that same panel to reconnect or sign out.

## Component map

| To change or understand | Start here |
| --- | --- |
| What appears under Providers | [Record types, fields and credential slots](records.schema.json). The desktop owns the ordinary editor and [manual key controls](../../app/lib/ui/settings/record_credential_controls.dart). |
| Saved ChatGPT controls or reasoning summaries in Chat and Inspection | [Frontend](packages/frontend/README.md): prepared views, their inputs and focused tests. |
| What crosses the plugin boundary | [Contract](packages/contract/README.md): typed authentication service and separate replay/display identities. |
| How one saved record supplies inference and model discovery | [Backend](packages/backend/README.md): Responses, credentials, runtime updates and the associated catalog. The [configured instance architecture](../../docs/architecture/profiles-and-configuration/configured-instances.md) distinguishes a record from its live provider. |
| Which provider/model a Session uses | [Model Configuration](../model_configuration/README.md#choosing-a-model-preset) owns preset definitions and Session selection, not credentials. |
