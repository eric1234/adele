# Live provider tests

Role: Developer procedure for deliberately testing against OpenAI. **These calls
can incur API charges**, including when a test fails. For routine validation use
the [backend fixtures](../../../plugins/openai/packages/backend/README.md#validation-scope)
or the [stock Chat/OpenAI interaction against loopback](../../../app/plugin_interactions_test/agent/openai_provider_integration_test.dart).
Neither needs a real account, key, or keyring.

## Before enabling a test

- Leave all live gates unset for normal runs. Each API-key test requires its own
  gate to equal **exactly `1`**. A key alone enables nothing; an enabled test
  with a missing key or model fails rather than skipping.
- **`--ci` does not disable live calls.** The [test runner](../../../tools/adele.dart)
  inherits the caller's environment. A target or shard that discovers the file
  can run it if its gate is set. [Repository CI](../../../.github/workflows/ci.yaml)
  supplies none of the gates, so the cases skip, including their live AOT setup.
- Use a trusted checkout and a disposable local environment with no unrelated
  credentials. Bootstrap **before** supplying a key: put the [pinned Flutter
  SDK](../toolchain.md#select-the-integrated-sdk) `bin/` on `PATH`, export
  `FLUTTER_ROOT` to that SDK, and run `dart tools/adele.dart bootstrap` at the
  repository root. Then supply only the key and model for the chosen test via a
  short-lived process environment. Set the gate on that command, not in a shell
  profile or CI configuration. Never put secret values in command lines, TOML,
  fixture files, logs or bug reports; review and redact output before sharing it.

## Backend API-key smoke

Use this for a single streamed Responses completion with a fixed prompt and no
tools. [`openai_live_test.dart`](../../../plugins/openai/packages/backend/test/openai_live_test.dart)
is discovered by `openai_model_provider_backend`. It passes **`OPENAI_API_KEY`**
and **`ADELE_OPENAI_TEST_MODEL`** directly to the inference service; it does not
start a stock backend or read a saved provider. No desktop native build is needed.
With both inputs set, run **from `plugins/openai/packages/backend/`**:

```sh
ADELE_OPENAI_LIVE_TEST=1 dart test test/openai_live_test.dart
```

## Full-stack API-key tests

These `adele_plugin_interactions` tests use stock Chat, OpenAI and tool backends.
Supply nonblank **`ADELE_OPENAI_TEST_API_KEY`** (not `OPENAI_API_KEY`) and
**`ADELE_OPENAI_TEST_MODEL`** for a Responses model with tool support. The
[harness](../../../app/plugin_interactions_test/agent/support/source_coding_live_test_support.dart)
saves a disposable provider record for `https://api.openai.com/v1/responses` and
attaches the key via the [host association with test storage](../../../app/test/support/openai_provider_fixture.dart).
The backend reads the record's credential slot, not the environment. These are
test inputs, not [desktop provider or Session Model Preset settings](../../../app/README.md#model-selection-for-a-session).

| Case (choose one) | Gate | What the Run must demonstrate |
| --- | --- | --- |
| [`openai_source_coding_live_test.dart`](../../../app/plugin_interactions_test/agent/live/openai_source_coding_live_test.dart) | `ADELE_OPENAI_SOURCE_CODING_LIVE_TEST` | Search, read the discovered source, then answer from it. |
| [`openai_source_mutation_live_test.dart`](../../../app/plugin_interactions_test/agent/live/openai_source_mutation_live_test.dart) | `ADELE_OPENAI_SOURCE_MUTATION_LIVE_TEST` | Read, patch at that revision in the Task worktree, then report the change. |
| [`openai_source_validation_live_test.dart`](../../../app/plugin_interactions_test/agent/live/openai_source_validation_live_test.dart) | `ADELE_OPENAI_SOURCE_VALIDATION_LIVE_TEST` | Read, patch, run `git diff --check` with direct argv, then report the result. |

Review the copied inputs first: the harness seeds a temporary Git Project from
the checkout's `README.md` and [Source Editor settings schema](../../../plugins/source_editor/settings.schema.json).
Source and tool results can reach OpenAI over multiple model invocations. Tests
operate in a separate Task worktree; **the table lists expected calls, not an
enforced tool allowlist**. The test policy allows proposals. In particular the
validation case enables command tools. The [Git provider's child-environment
allowlist](../../../plugins/git/processes.md#child-environment) omits
`ADELE_*` and `OPENAI_API_KEY` for foreground commands; this is not an OS sandbox
or a restriction to the `git` executable.

On Linux x64, install Git and the [native TOML](../toolchain/native-dependencies.md#native-toml-documents)
and [credential build prerequisites](../toolchain/native-dependencies.md#native-credential-storage),
including Rust 1.93.0. The files compile their own AOT artifacts; none needs a
native CodeForge library, loader override or desktop bundle. The search case
also builds the [Git helper](../toolchain/native-dependencies.md#git-pty-preparation)
and requires [compatible stock search](../../../plugins/git/processes.md#search-discovery)
before the first paid request.
Validation also needs executable `/usr/bin/setsid` or `/bin/setsid` (util-linux)
for foreground pipes. Its gate does not skip unsupported platforms.

Run **from `app/`**, choosing the matching gate and file above. For example, for
validation only:

```sh
ADELE_OPENAI_SOURCE_VALIDATION_LIVE_TEST=1 flutter test --no-pub --concurrency 1 \
  plugin_interactions_test/agent/live/openai_source_validation_live_test.dart
```

Close the credential-bearing environment when finished. For an ordinary [CI
reproduction](ci.md#reproduce-a-matrix-job), start without the key or gates.

## Sign in with ChatGPT

The [official SIWC development command](../../../plugins/openai/packages/backend/siwc-development.md)
is a separate interactive protocol proof, not an API-key test or a way to sign
in a saved desktop record. Follow that guide for eligibility, licensing, privacy
notice, explicit sign-in and plan-use consent, usage and revocation. Run only
for the eligible user's own request in their local terminal with a browser and
available IPv4 loopback port; never in CI, a remote agent or a shared service.
Do not retain tokens, browser or callback URLs, account identifiers or network
traces as evidence. To test configured authentication without a real account,
use the [synthetic Settings flow](../../../plugins/openai/packages/frontend/test/desktop/prepared_chatgpt_settings_test.dart).
