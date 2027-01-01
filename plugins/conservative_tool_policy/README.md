# Conservative Tool Policy

[`conservative_tool_policy_backend`](packages/backend/) supplies one stock
authorization opinion about a proposed tool invocation. It is a pure-Dart
backend that implements the public
[`RemoteToolAuthorizationPolicyService`](../../packages/orchestration/lib/remote_tool_authorization.dart)
contract; it neither executes tools nor asks the user for approval.

## Identity and installation

| Identity | Value |
| --- | --- |
| Plugin | `dev.adele.plugin.conservative-tool-policy` |
| Extension | `dev.adele.plugin.conservative-tool-policy.authorization` |
| Extension point | `toolAuthorizationPolicies` (`dev.adele.extension.tool-authorization-policies`) |
| Service | `remoteToolAuthorizationPolicyServiceId` (`toolAuthorizationPolicy`) |
| Route | `conservative` |

[`publishStockPluginInstallation`](../../tools/backend_artifacts.dart) publishes
the setting schema and an `authorizationPolicies` declaration linking the
Extension ID to its `enabledSettingId`. The host can therefore determine
[expected participation](../../docs/architecture/plugin-layout.md#expected-authorization-participation)
without starting the backend. When enabled, the [AOT entrypoint](packages/backend/bin/conservative_tool_policy_backend.dart)
advertises the `conservative` route in the default configuration context.

## Global setting

In **Global Settings / Agents / Tool Authorization**, **Enable Conservative Tool
Authorization** ([`dev.adele.plugin.conservative-tool-policy.enabled`](settings.schema.json))
defaults to `true`. Save the change and restart ADELE to apply it. Until then,
even new Runs use the existing startup snapshot.

With `false`, the host does not expect this policy. The backend starts normally
but neither advertises nor serves the route. Omitting the optional installation
also contributes no policy or expectation. Other policies still apply. **If no
policies remain, tools may execute without approval.**

An enabled policy that fails to start or loses its registration is still
expected. New authorization requests fail without executing the tool; this is
not a Deny vote. A missing or invalid resolved startup value is not an opt-out.

## Decisions

[`ConservativeToolPolicyBackend`](packages/backend/lib/conservative_tool_policy_backend.dart)
decides from the complete effect set, the uncertainty of the tool's prediction,
and the declared scope of each read target. It never infers scope from a URI,
tool name, arguments, IDs, or descriptive text.

| Effect set | Uncertainty | Decision |
| --- | --- | --- |
| Exactly `fileRead`, all targets `workspace` | `none` | Allow |
| Exactly `fileRead`, any target `external` | `none` | Ask |
| Exactly `resourceInspection` | `none` | Allow |
| Exactly `fileMutation`, regardless of scope | `none` | Ask |
| Exactly `processExecution` | `none` or `uncertain` | Ask |
| Exactly `externalServiceInvocation` | `none` or `uncertain` | Ask |
| Exactly one of `fileRead`, `resourceInspection`, `fileMutation` | `uncertain` | Deny |
| Any other valid effect set, including empty or mixed sets | `none` or `uncertain` | Deny |

The table applies only to valid requests. File-only effects require at least
one target and a scope on every target, even when URIs repeat. With no file
effects, every target's scope must be explicitly `null`. Mixed file and non-file
effects can have both scoped and unscoped targets.

The policy never returns Abstain. A malformed request (including an invalid
scope), unknown route, or evaluator error is a failure, not a decision.

## Authority

The evaluator receives immutable data, not an executable tool or Environment
access. An Allow opinion does not grant filesystem or process access, make a
stale binding live, or waive a tool's preconditions. The host owns
[authorization composition](../../docs/architecture/execution-model/tools-and-authorization.md#authorization-composition),
approval, and execution; it has no fallback Conservative policy.

## Validation

After bootstrap, run `dart tools/adele.dart test --target conservative_tool_policy_backend`
from the repository root. The [backend tests](packages/backend/test/conservative_tool_policy_backend_test.dart)
check the decision table directly and through generated dispatch, plus enabled
and disabled routing. The [prepared integration test](packages/backend/test/prepared_conservative_tool_policy_integration_test.dart)
checks the same opinions and service failures against the compiled backend.

For a participation problem, use the [publication test](../../test/tools/stock_installation_publication_test.dart)
for the installed declaration, the [host integration test](../../app/test/core/conservative_tool_policy_integration_test.dart)
for missing expected registrations and independent policies, and the
[Chat/Policy interaction test](../../app/plugin_interactions_test/execution/conservative_tool_policy_chat_interaction_test.dart)
for approval and the effect of a settings change across restart.
