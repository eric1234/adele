import 'package:agent_kernel/agent_kernel.dart';

import 'approval_display.dart';

/// Immutable host presentation and identity token, not execution authority.
final class PendingToolApproval {
  PendingToolApproval(ToolApprovalInterruption interruption)
    : toolAlias = approvalDisplayText(
        interruption.invocation.tool.modelDefinition.alias,
      ),
      toolId = approvalDisplayText(interruption.toolId.value),
      effects = interruption.effects.effects,
      summary = approvalDisplayText(interruption.effects.summary),
      uncertainty = interruption.effects.uncertainty,
      targets = interruption.effects.targets,
      canonicalArgumentsJson = approvalDisplayJson(
        interruption.canonicalArguments,
      ),
      hasUnsafeAuthorityText =
          <String>[
            interruption.invocation.tool.modelDefinition.alias,
            interruption.toolId.value,
            interruption.effects.summary,
          ].any(hasUnsafeApprovalControls) ||
          interruption.effects.targets.any(
            (target) => hasUnsafeApprovalTarget(target.uri),
          );

  final String toolAlias;
  final String toolId;
  final Set<ToolEffect> effects;
  final String summary;
  final EffectUncertainty uncertainty;
  final List<EffectTarget> targets;
  final String canonicalArgumentsJson;

  /// Only raw identity/summary and decoded URI targets block approval. Canonical
  /// payloads may contain arbitrary source text: escape them, do not reject them.
  final bool hasUnsafeAuthorityText;

  bool get isUncertain => uncertainty != EffectUncertainty.none;
  bool get hasExternalTargets =>
      targets.any((target) => target.scope == FileSystemScope.external);
  Iterable<String> get targetLabels => targets.map((target) {
    final scope = target.scope;
    final label = scope == null ? 'Target' : 'Target (${scope.name})';
    return '$label: ${approvalDisplayText(target.uri.toString())}';
  });
  Iterable<String> get effectNames => effects.map((effect) => effect.name);
  String get effectLabel => switch (effects.toList()) {
    [ToolEffect.fileRead] => 'Read files',
    [ToolEffect.fileMutation] => 'Modify files',
    [ToolEffect.processExecution] => 'Run command',
    [ToolEffect.externalServiceInvocation] => 'Call external service',
    _ => 'Tool effects',
  };
}
