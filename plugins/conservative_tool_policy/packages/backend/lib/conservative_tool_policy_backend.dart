/// Stock Conservative tool authorization over the public data-only request.
library;

import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_tool_authorization.dart';

const conservativeToolPolicyRouteId = 'conservative';
const conservativeToolPolicyEnabledSettingId =
    'dev.adele.plugin.conservative-tool-policy.enabled';

final class ConservativeToolPolicyBackend
    implements RemoteToolAuthorizationPolicyService {
  const ConservativeToolPolicyBackend();

  @override
  Future<RemoteToolAuthorizationDecision> evaluate(
    String routeId,
    RemoteToolAuthorizationRequest request,
  ) async {
    if (routeId != conservativeToolPolicyRouteId) {
      throw ArgumentError.value(routeId, 'routeId', 'Unknown policy route.');
    }
    final description = request.toLocal().effects;
    if (description.effects.length != 1) {
      return RemoteToolAuthorizationDecision.deny;
    }
    final effect = description.effects.single;
    if (effect == ToolEffect.processExecution ||
        effect == ToolEffect.externalServiceInvocation) {
      return RemoteToolAuthorizationDecision.ask;
    }
    if (description.uncertainty != EffectUncertainty.none) {
      return RemoteToolAuthorizationDecision.deny;
    }
    return switch (effect) {
      ToolEffect.fileRead =>
        description.targets.every(
              (target) => target.scope == FileSystemScope.workspace,
            )
            ? RemoteToolAuthorizationDecision.allow
            : RemoteToolAuthorizationDecision.ask,
      ToolEffect.resourceInspection => RemoteToolAuthorizationDecision.allow,
      ToolEffect.fileMutation => RemoteToolAuthorizationDecision.ask,
      _ => RemoteToolAuthorizationDecision.deny,
    };
  }
}
