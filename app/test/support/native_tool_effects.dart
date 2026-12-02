import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import 'fixed_tool_policy.dart';
import 'orchestration_test_lifecycle.dart';

typedef NativeToolActivation =
    ExtensionRegistration Function(ExtensionRegistry);

final class NativeToolEffectsFixture {
  NativeToolEffectsFixture._(this.session, this.context, this.catalog);

  final Session session;
  final ToolExecutionContext context;
  final ToolCatalog catalog;

  static Future<NativeToolEffectsFixture> create(
    NativeToolActivation activate,
  ) async {
    final ExtensionRegistry extensions = ExtensionRegistry();
    final ChatStrategyPlugin chat = ChatStrategyPlugin(maxModelInvocations: 8);
    addTearDown(chat.activate(extensions).close);
    addTearDown(activate(extensions).close);
    final OrchestrationTestLifecycle topology =
        await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('approval-gated-session'),
        );
    addTearDown(topology.lifecycle.close);
    final session = topology.createSession(chatStrategyId);
    final context = ToolExecutionContext(
      runId: RunId('approval-gated-run'),
      sessionId: session.id,
      toolInvocationId: 'policy-invocation',
    );
    final catalog = await buildModelToolCatalogForSession(
      sessionId: session.id,
      environmentRuntime: topology.lifecycle.environmentRuntime,
      extensions: extensions,
    );
    return NativeToolEffectsFixture._(session, context, catalog);
  }

  Future<ToolInvocation> resolve(
    String alias,
    Map<String, Object?> arguments,
  ) async {
    final ToolProposalResolution resolution =
        await const ToolInvocationResolver().resolve(
          invocationId: ToolInvocationId('invocation-$alias'),
          proposal: ProviderToolProposal(
            providerCallId: 'call-$alias',
            alias: alias,
            arguments: arguments,
          ),
          tools: catalog.materialize(),
          runId: context.runId,
          sessionId: context.sessionId,
        );
    expect(resolution, isA<ResolvedToolProposal>());
    return (resolution as ResolvedToolProposal).invocation;
  }
}

void registerNativeToolEffects(
  NativeToolActivation activate,
  Map<String, (ToolEffect, Map<String, Object?>)> cases,
) {
  for (final entry in cases.entries) {
    final alias = entry.key;
    final (effect, arguments) = entry.value;
    test('gate retains stock $alias described effects', () async {
      final fixture = await NativeToolEffectsFixture.create(activate);
      final ToolInvocation invocation = await fixture.resolve(alias, arguments);
      final ToolPolicyGateResult result = await const ToolPolicyGate().evaluate(
        invocation: invocation,
        policy: const FixedToolPolicy(ToolPolicyDecision.ask),
        interruptionId: RunInterruptionId('approval-$alias'),
      );

      expect(result.effects.effects, <ToolEffect>{effect});
      expect(
        result.effects.uncertainty,
        effect == ToolEffect.processExecution
            ? EffectUncertainty.uncertain
            : EffectUncertainty.none,
      );
      expect(result.effects.targets, hasLength(1));
      expect(
        result.effects.targets.single.uri.pathSegments,
        contains('environment-${fixture.session.id.value}'),
      );
      expect(result, isA<ToolApprovalRequired>());
      final interruption = (result as ToolApprovalRequired).interruption;
      expect(interruption.id, RunInterruptionId('approval-$alias'));
      expect(interruption.invocation, same(invocation));
      expect(interruption.effects, same(result.effects));
    });
  }
}
